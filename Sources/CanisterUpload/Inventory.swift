import Foundation
import CryptoKit

struct Problem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Node: Codable {
    let name: String
    let type: String
    var size: Int64? = nil
    var children: [Node]? = nil
}

struct Inventory: Codable {
    let name: String
    let size: String
    let count: Int
    let contents: [Node]

    static func parse(_ text: String) throws -> Inventory {
        let lines = text.components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        }
        let header = lines.first?.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
        guard header?.hasPrefix("Canister - ") == true else { throw Problem("Line 1: expected a Canister export.") }
        guard let nameLine = lines.firstIndex(where: { $0.hasPrefix("Tape Name:") }),
              let sizeLine = lines.firstIndex(where: { $0.hasPrefix("Tape Size:") }), nameLine < sizeLine else {
            throw Problem("Missing Tape Name or Tape Size header.")
        }
        let name = lines[nameLine].dropFirst("Tape Name:".count).trimmingCharacters(in: .whitespaces)
        let size = lines[sizeLine].dropFirst("Tape Size:".count).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, (try? bytes(size)) != nil else { throw Problem("Line \(sizeLine + 1): invalid tape name or size.") }
        let root = Branch()
        let row = try NSRegularExpression(pattern: #"^\s*([0-9]+(?:\.[0-9]+)?\s+[A-Za-z]+)\s+(/.*)$"#)
        var count = 0
        for index in lines.indices.dropFirst(sizeLine + 1) {
            let line = lines[index]
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            do {
                guard let match = row.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                      let sizeRange = Range(match.range(at: 1), in: line),
                      let pathRange = Range(match.range(at: 2), in: line) else {
                    throw Problem("expected a size followed by an absolute file path.")
                }
                let parts = line[pathRange].dropFirst().split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count <= 256, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.count <= 4096 }) else {
                    throw Problem("invalid file path.")
                }
                var parent = root
                for folder in parts.dropLast() {
                    let child = parent.child(String(folder))
                    guard child.size == nil else { throw Problem("a file is also listed as a folder.") }
                    parent = child
                }
                let file = parent.child(String(parts.last!))
                guard file.size == nil, file.children.isEmpty else { throw Problem("duplicate or conflicting file path.") }
                file.size = try bytes(String(line[sizeRange]))
                count += 1
            } catch {
                throw Problem("Line \(index + 1): \(error.localizedDescription)")
            }
        }
        guard count > 0 else { throw Problem("The export contains no files.") }
        return Inventory(name: name, size: size, count: count, contents: root.nodes())
    }

    static func bytes(_ value: String) throws -> Int64 {
        let parts = value.split(whereSeparator: \.isWhitespace)
        let units: [String: Int64] = ["B": 1, "BYTE": 1, "BYTES": 1, "KB": 1_000, "MB": 1_000_000,
                                      "GB": 1_000_000_000, "TB": 1_000_000_000_000, "PB": 1_000_000_000_000_000]
        guard parts.count == 2, let factor = units[parts[1].uppercased()],
              let quantity = Decimal(string: String(parts[0]), locale: Locale(identifier: "en_US_POSIX")) else {
            throw Problem("unknown size format.")
        }
        var product = quantity * Decimal(factor)
        var whole = Decimal()
        NSDecimalRound(&whole, &product, 0, .plain)
        guard product >= 0, whole <= Decimal(Int64.max) else { throw Problem("file size is out of range.") }
        return NSDecimalNumber(decimal: whole).int64Value
    }

    func spaceUpdateBody() throws -> Data {
        var occupied: Int64 = 0
        var pending = contents
        while let node = pending.popLast() {
            if let children = node.children {
                pending.append(contentsOf: children)
            } else if let size = node.size {
                let (total, overflow) = occupied.addingReportingOverflow(size)
                guard !overflow else { throw Problem("Occupied space exceeds the supported byte count.") }
                occupied = total
            }
        }
        return try JSONEncoder().encode([
            "capacity_bytes": Self.bytes(size),
            "occupied_bytes": occupied
        ])
    }

    func transferBody() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(contents)
        let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        var body = Data("{\"hash\":\"\(hash)\",\"contents\":".utf8)
        body.append(payload)
        body.append(0x7d)
        return body
    }

    private final class Branch {
        var size: Int64?
        var children: [String: Branch] = [:]
        func child(_ name: String) -> Branch {
            if let existing = children[name] { return existing }
            let branch = Branch()
            children[name] = branch
            return branch
        }
        func nodes() -> [Node] {
            children.keys.sorted().map { name in
                let child = children[name]!
                if let size = child.size { return Node(name: name, type: "file", size: size) }
                return Node(name: name, type: "folder", children: child.nodes())
            }
        }
    }
}
