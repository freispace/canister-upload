import CryptoKit
import Foundation

struct InventoryTests {
    func testExampleExport() throws {
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures/sample-export.txt")
        let inventory = try Inventory.parse(String(contentsOf: fixture, encoding: .utf8))
        precondition(inventory.name == "SAMPLE-001")
        precondition(inventory.size == "6.4 TB")
        precondition(inventory.count == 4)
    }

    func testNestedTreeAndHash() throws {
        let inventory = try Inventory.parse("""
            Canister - v25
            Tape Name: Tape 1
            Tape Size: 6.4 TB
            254.5 MB  /Média Files/clip.mov
            0 Bytes   /empty
            57 Bytes  /precise
            """)
        precondition(inventory.contents.first?.children?.first?.size == 254_500_000)
        precondition(inventory.contents[1].size == 0)
        precondition(inventory.contents[2].size == 57)
        let body = String(decoding: try inventory.transferBody(), as: UTF8.self)
        let separator = try require(body.range(of: ",\"contents\":"))
        let data = Data(body[separator.upperBound...].dropLast().utf8)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        precondition(body.hasPrefix("{\"hash\":\"\(hash)\""))
        precondition(body.contains("Média Files"))
    }

    func testRejectsIncompleteInventory() {
        let header = "Canister - v25\nTape Name: Tape 1\nTape Size: 1 TB\n"
        expectProblem { try Inventory.parse(header) }
        expectProblem { try Inventory.parse(header + "1 MB /good\ntruncated row") }
        expectProblem { try Inventory.parse(header + "1 MB /good\n2 MB /good") }
    }
}
