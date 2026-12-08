import Foundation
import Security

enum APIEnvironment: String, CaseIterable, Codable {
    case demo = "Demo", production = "Production"
    var host: String { self == .demo ? "api-external.demo.freispace.com" : "api.freispace.com" }

    func key() throws -> String {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw Problem("Could not read the API key from Keychain (\(status)).")
        }
        return key
    }

    func saveKey(_ key: String) throws {
        let data = Data(key.utf8)
        var status = SecItemUpdate(keychainQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var query = keychainQuery
            query[kSecValueData as String] = data
            status = SecItemAdd(query as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Problem("Could not save the API key in Keychain (\(status)).") }
    }

    private var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.canisterupload.freispace",
         kSecAttrAccount as String: host]
    }
}

struct Asset: Decodable, Identifiable {
    let id: UUID
    let name: String
    let is_active: Bool
}

struct Media: Decodable, Identifiable {
    let id: UUID
    let name: String
    let number: String?
    let external_number: String?
    let has_content: Bool?

    var label: String {
        let identifiers = Set([number, external_number].compactMap { $0 }.filter { $0 != name && !$0.isEmpty })
        return ([name] + identifiers.sorted()).joined(separator: " · ")
    }

    func matches(_ tape: String) -> Bool {
        [name, number, external_number].compactMap { $0 }.contains {
            $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(tape) == .orderedSame
        }
    }
}

struct Freispace {
    let environment: APIEnvironment
    let key: String
    var session: URLSession = .shared

    private struct ListResponse<Item: Decodable>: Decodable {
        struct Links: Decodable { let next: String? }
        let data: [Item]
        let pagination_links: Links?
    }

    private struct TransferResult: Decodable {
        let physical_media_id: UUID
        let has_content: Bool
    }

    func test() async throws {
        _ = try await request("/v1/connection-test")
    }

    func assets() async throws -> [Asset] {
        try JSONDecoder().decode(ListResponse<Asset>.self, from: await request("/v1/physical-media-asset-types")).data
    }

    func media(asset: UUID?) async throws -> [Media] {
        var items: [Media] = []
        var seen = Set<UUID>()
        var page = 1
        while true {
            var query = [URLQueryItem(name: "limit", value: "25"), URLQueryItem(name: "page", value: String(page))]
            if let asset { query.append(.init(name: "asset_type_id", value: asset.uuidString.lowercased())) }
            let data = try await request("/v1/physical-medias", query: query)
            let result = try JSONDecoder().decode(ListResponse<Media>.self, from: data)
            let newItems = result.data.filter { seen.insert($0.id).inserted }
            items.append(contentsOf: newItems)
            guard let next = result.pagination_links?.next, !next.isEmpty else { return items }
            guard !newItems.isEmpty else { throw Problem("freispace returned a repeated or empty page.") }
            page += 1
        }
    }

    func create(name: String, asset: UUID) async throws -> Media {
        let body = try JSONEncoder().encode(["name": name, "number": name, "asset_type_id": asset.uuidString.lowercased()])
        return try JSONDecoder().decode(Media.self, from: await request("/v1/physical-medias", body: body))
    }

    func transfer(_ inventory: Inventory, to id: UUID) async throws {
        let space = try inventory.spaceUpdateBody()
        let path = "/v1/physical-medias/\(id.uuidString.lowercased())"
        let data = try await request(path + "/contents", body: inventory.transferBody())
        let result = try JSONDecoder().decode(TransferResult.self, from: data)
        guard result.physical_media_id == id, result.has_content else { throw Problem("freispace did not confirm the uploaded inventory.") }
        do {
            _ = try await request(path, method: "PUT", body: space)
        } catch {
            throw Problem("Inventory uploaded, but capacity and occupied space could not be saved. \(error.localizedDescription)")
        }
    }

    private func request(_ path: String, query: [URLQueryItem] = [], method: String? = nil, body: Data? = nil) async throws -> Data {
        var url = URLComponents()
        url.scheme = "https"
        url.host = environment.host
        url.path = path
        if !query.isEmpty { url.queryItems = query }
        var request = URLRequest(url: url.url!)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = method ?? "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Problem("Invalid response from freispace.") }
        guard (200..<300).contains(http.statusCode) else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let message = json?["message"] as? String
            throw HTTPFailure(status: http.statusCode, message: message)
        }
        return data
    }
}

struct HTTPFailure: LocalizedError {
    let status: Int
    let message: String?
    var errorDescription: String? {
        "freispace returned HTTP \(status)." + (message.map { " \($0)" } ?? "")
    }
}
