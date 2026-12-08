import Foundation

struct FreispaceTests {
    func testConnectionPaginationCreationAndTransfer() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockFreispace.self]
        let api = Freispace(environment: .demo, key: "test-key", session: URLSession(configuration: config))
        try await api.test()
        let assets = try await api.assets()
        let asset = try require(assets.first?.id)
        let media = try await api.media(asset: asset)
        precondition(media.count == 2)
        precondition(media[0].matches("tape 1"))
        let created = try await api.create(name: "Tape 3", asset: asset)
        let inventory = try Inventory.parse("Canister - v25\nTape Name: Tape 3\nTape Size: 1 TB\n1 Bytes /clip.mov")
        try await api.transfer(inventory, to: created.id)
    }
}

private final class MockFreispace: URLProtocol {
    static let asset = "11111111-1111-1111-1111-111111111111"
    static let first = "22222222-2222-2222-2222-222222222222"
    static let second = "33333333-3333-3333-3333-333333333333"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        precondition(url.host == "api-external.demo.freispace.com")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        let json: String
        switch (request.httpMethod, url.path) {
        case ("GET", "/v1/connection-test"):
            json = "{}"
        case ("GET", "/v1/physical-media-asset-types"):
            json = """
                {"data":[{"id":"\(Self.asset)","name":"LTO","is_active":true}]}
                """
        case ("GET", "/v1/physical-medias"):
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            precondition(items?.first(where: { $0.name == "asset_type_id" })?.value == Self.asset)
            let firstPage = items?.first(where: { $0.name == "page" })?.value == "1"
            let id = firstPage ? Self.first : Self.second
            let next = firstPage ? "\"https://api-external.demo.freispace.com/v1/physical-medias?page=2\"" : "null"
            json = """
                {"data":[{"id":"\(id)","name":"Drive","number":"Tape 1"}],"pagination_links":{"next":\(next)}}
                """
        case ("POST", "/v1/physical-medias"):
            json = """
                {"id":"\(Self.second)","name":"Tape 3","number":"Tape 3"}
                """
        case ("POST", "/v1/physical-medias/\(Self.second)/contents"):
            json = """
                {"physical_media_id":"\(Self.second)","has_content":true}
                """
        case ("PUT", "/v1/physical-medias/\(Self.second)"):
            let body = request.httpBody ?? readBodyStream()
            let fields = try? JSONDecoder().decode([String: Int64].self, from: body)
            precondition(fields == ["capacity_bytes": 1_000_000_000_000, "occupied_bytes": 1])
            json = "{}"
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let status = request.httpMethod == "POST" ? 201 : 200
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func readBodyStream() -> Data {
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return body }
            body.append(contentsOf: buffer.prefix(count))
        }
    }
}
