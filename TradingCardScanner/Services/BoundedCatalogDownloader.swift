import CryptoKit
import Foundation

struct DownloadedCatalogFile: Equatable, Sendable {
    let url: URL
    let byteCount: Int
    let sha256: String
    let response: HTTPURLResponse
}

enum BoundedCatalogDownloaderError: Error, Equatable, Sendable {
    case digestMismatch(expected: String, actual: String)
    case byteCountMismatch(expected: Int, actual: Int)
    case fileWriteFailed
}

/// Bounds received bytes while streaming, including responses without Content-Length.
/// Supports both in-memory reads (pointers/small manifests) and streaming-to-file
/// downloads with incremental SHA-256 verification (immutable manifests/shards).
enum BoundedCatalogDownloader {
    static func read(
        _ request: URLRequest,
        configuration: URLSessionConfiguration,
        maximumBytes: Int
    ) async throws -> (Data, URLResponse) {
        let transfer = BoundedMemoryTransfer(maximumBytes: maximumBytes)
        return try await withTaskCancellationHandler {
            try await transfer.read(request, configuration: configuration)
        } onCancel: {
            transfer.cancel()
        }
    }

    static func downloadToFile(
        _ request: URLRequest,
        destination: URL,
        configuration: URLSessionConfiguration,
        maximumBytes: Int,
        expectedSHA256: String? = nil,
        expectedBytes: Int? = nil
    ) async throws -> DownloadedCatalogFile {
        guard let expectedURL = request.url,
              expectedURL.scheme?.lowercased() == "https",
              expectedURL.host != nil,
              expectedURL.port == nil,
              expectedURL.user == nil,
              expectedURL.password == nil,
              expectedURL.query == nil,
              expectedURL.fragment == nil else {
            throw SignedCatalogUpdateError.invalidURL
        }
        let effectiveMax = expectedBytes.map { min($0, maximumBytes) } ?? maximumBytes
        guard effectiveMax > 0 else {
            throw SignedCatalogUpdateError.payloadTooLarge
        }

        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporaryURL = directory.appendingPathComponent(".download-\(UUID().uuidString).tmp")
        let transfer = BoundedFileTransfer(
            expectedURL: expectedURL,
            temporaryURL: temporaryURL,
            maximumBytes: effectiveMax
        )
        let result: (byteCount: Int, sha256: String, response: URLResponse)
        do {
            result = try await withTaskCancellationHandler {
                try await transfer.read(request, configuration: configuration)
            } onCancel: {
                transfer.cancel()
            }
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }

        do {
            guard let http = result.response as? HTTPURLResponse,
                  http.url == expectedURL else {
                throw SignedCatalogUpdateError.invalidResponse
            }
            guard (200..<300).contains(http.statusCode) else {
                throw SignedCatalogUpdateError.badResponse(http.statusCode)
            }
            if let expectedBytes, result.byteCount != expectedBytes {
                throw BoundedCatalogDownloaderError.byteCountMismatch(expected: expectedBytes, actual: result.byteCount)
            }
            if let expectedSHA256, result.sha256 != expectedSHA256 {
                throw BoundedCatalogDownloaderError.digestMismatch(expected: expectedSHA256, actual: result.sha256)
            }

            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: temporaryURL, to: destination)
            return DownloadedCatalogFile(
                url: destination,
                byteCount: result.byteCount,
                sha256: result.sha256,
                response: http
            )
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
    }
}

private final class BoundedMemoryTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maximumBytes: Int
    private var bytes = Data()
    private var response: URLResponse?
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var finished = false

    init(maximumBytes: Int) { self.maximumBytes = maximumBytes }

    func read(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            guard !finished else {
                lock.unlock(); continuation.resume(throwing: CancellationError()); return
            }
            self.continuation = continuation
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session = session
            let task = session.dataTask(with: request)
            self.task = task
            lock.unlock()
            task.resume()
        }
    }

    func cancel() { finish(.failure(CancellationError())) }

    private func finish(_ result: Result<(Data, URLResponse), Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = continuation, session = session
        self.continuation = nil; self.session = nil; self.task = nil; bytes = Data()
        lock.unlock()
        session?.invalidateAndCancel()
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard response.expectedContentLength <= maximumBytes else {
            completionHandler(.cancel); finish(.failure(SignedCatalogUpdateError.payloadTooLarge)); return
        }
        lock.lock(); self.response = response; let finished = finished; lock.unlock()
        completionHandler(finished ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        guard data.count <= maximumBytes - bytes.count else {
            lock.unlock(); finish(.failure(SignedCatalogUpdateError.payloadTooLarge)); return
        }
        bytes.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)); return }
        lock.lock()
        let data = bytes, response = response
        lock.unlock()
        if let response { finish(.success((data, response))) }
        else { finish(.failure(SignedCatalogUpdateError.invalidResponse)) }
    }
}

private final class BoundedFileTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let expectedURL: URL
    private let temporaryURL: URL
    private let maximumBytes: Int
    private var fileHandle: FileHandle?
    private var hasher = SHA256()
    private var byteCount = 0
    private var response: URLResponse?
    private var continuation: CheckedContinuation<(Int, String, URLResponse), Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var finished = false

    init(expectedURL: URL, temporaryURL: URL, maximumBytes: Int) {
        self.expectedURL = expectedURL
        self.temporaryURL = temporaryURL
        self.maximumBytes = maximumBytes
    }

    func read(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> (Int, String, URLResponse) {
        guard FileManager.default.createFile(atPath: temporaryURL.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: temporaryURL) else {
            throw BoundedCatalogDownloaderError.fileWriteFailed
        }
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            guard !finished else {
                lock.unlock()
                try? handle.close()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.fileHandle = handle
            self.continuation = continuation
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session = session
            let task = session.dataTask(with: request)
            self.task = task
            lock.unlock()
            task.resume()
        }
    }

    func cancel() { finish(.failure(CancellationError())) }

    private func finish(_ result: Result<(Int, String, URLResponse), Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let continuation = continuation
        let session = session
        let handle = fileHandle
        self.continuation = nil
        self.session = nil
        self.task = nil
        self.fileHandle = nil
        lock.unlock()
        try? handle?.close()
        session?.invalidateAndCancel()
        continuation?.resume(with: result)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.url == expectedURL else {
            completionHandler(.cancel)
            finish(.failure(SignedCatalogUpdateError.invalidResponse))
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            completionHandler(.cancel)
            finish(.failure(SignedCatalogUpdateError.badResponse(http.statusCode)))
            return
        }
        guard response.expectedContentLength <= maximumBytes else {
            completionHandler(.cancel)
            finish(.failure(SignedCatalogUpdateError.payloadTooLarge))
            return
        }
        lock.lock()
        self.response = response
        let alreadyFinished = finished
        lock.unlock()
        completionHandler(alreadyFinished ? .cancel : .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        guard data.count <= maximumBytes - byteCount else {
            lock.unlock()
            finish(.failure(SignedCatalogUpdateError.payloadTooLarge))
            return
        }
        guard let handle = fileHandle else {
            lock.unlock()
            finish(.failure(BoundedCatalogDownloaderError.fileWriteFailed))
            return
        }
        do {
            try handle.write(contentsOf: data)
        } catch {
            lock.unlock()
            finish(.failure(BoundedCatalogDownloaderError.fileWriteFailed))
            return
        }
        hasher.update(data: data)
        byteCount += data.count
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)); return }
        lock.lock()
        let count = byteCount
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let response = response
        lock.unlock()
        if let response {
            finish(.success((count, digest, response)))
        } else {
            finish(.failure(SignedCatalogUpdateError.invalidResponse))
        }
    }
}
