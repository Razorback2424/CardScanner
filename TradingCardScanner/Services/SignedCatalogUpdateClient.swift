import Foundation

enum SignedCatalogUpdateError: Error, Sendable {
    case invalidURL, unexpectedNotModified, invalidResponse
    case badResponse(Int), payloadTooLarge
}

enum SignedCatalogFetchResult<Envelope: Sendable>: Sendable {
    case fetched(Envelope), notModified
}

/// A conditional request is useful after launch only if the same signed
/// pointer is still active locally. A missing or damaged receipt is a cache miss.
struct VerifiedCatalogETag: Codable {
    let endpoint: URL
    let keyID: String
    let signature: String
    let etag: String

    static func load(from file: URL, endpoint: URL, keyID: String, signature: String) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 8_193), bytes.count <= 8_192,
              let receipt = try? JSONDecoder().decode(Self.self, from: bytes), receipt.endpoint == endpoint,
              receipt.keyID == keyID, receipt.signature == signature, isValid(receipt.etag) else { return nil }
        return receipt.etag
    }

    func save(to file: URL) {
        guard Self.isValid(etag), let bytes = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? bytes.write(to: file, options: .atomic)
    }

    private static func isValid(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 1_024 && value.rangeOfCharacter(from: .controlCharacters) == nil
    }
}

/// Transport only. Signature, revision and registry validation remain with the
/// game contract. Validators are cleared when that contract rejects a response.
actor SignedCatalogUpdateClient<Envelope: Decodable & Sendable> {
    private let endpoint: URL
    private let configuration: URLSessionConfiguration
    private let maximumBytes: Int
    private var etag: String?
    private var modified: String?

    init(endpoint: URL, configuration: URLSessionConfiguration = .ephemeral,
         maximumBytes: Int = 48 * 1_024 * 1_024) throws {
        guard endpoint.scheme?.lowercased() == "https", endpoint.host != nil,
              endpoint.port == nil, endpoint.user == nil, endpoint.password == nil,
              endpoint.query == nil, endpoint.fragment == nil else { throw SignedCatalogUpdateError.invalidURL }
        precondition(maximumBytes > 0 && maximumBytes <= 65 * 1_024 * 1_024)
        self.endpoint = endpoint
        self.configuration = configuration.copy() as! URLSessionConfiguration
        self.maximumBytes = maximumBytes
    }

    func fetch() async throws -> SignedCatalogFetchResult<Envelope> {
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let modified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        for attempt in 0...2 {
            try Task.checkCancellation()
            if attempt > 0 { try await Task.sleep(for: .seconds(Double(attempt))) }
            do {
                let (data, response) = try await BoundedCatalogDownloader.read(
                    request,
                    configuration: configuration,
                    maximumBytes: maximumBytes
                )
                guard let http = response as? HTTPURLResponse, http.url == endpoint else {
                    throw SignedCatalogUpdateError.invalidResponse
                }
                if http.statusCode == 304 {
                    guard etag != nil || modified != nil else { throw SignedCatalogUpdateError.unexpectedNotModified }
                    return .notModified
                }
                guard (200..<300).contains(http.statusCode) else {
                    if http.statusCode >= 500 && attempt < 2 { continue }
                    throw SignedCatalogUpdateError.badResponse(http.statusCode)
                }
                let envelope = try JSONDecoder().decode(Envelope.self, from: data)
                etag = http.value(forHTTPHeaderField: "ETag")
                modified = http.value(forHTTPHeaderField: "Last-Modified")
                return .fetched(envelope)
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if error is URLError, attempt < 2 { continue }
                throw error
            }
        }
        throw SignedCatalogUpdateError.invalidResponse
    }

    func resetConditionalState() { etag = nil; modified = nil }

    func conditionalHeaders() -> (etag: String?, modified: String?) { (etag, modified) }

    func useConditionalHeaders(etag: String?, modified: String?) {
        self.etag = etag
        self.modified = modified
    }
}
