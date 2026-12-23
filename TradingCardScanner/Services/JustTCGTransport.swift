import Foundation

/// The API key belongs only to the requested endpoint. Reject a redirect
/// before URLSession can forward custom authentication headers elsewhere.
final class PricingRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = PricingRedirectGuard()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum HTTPDateParser {
    static func rfc1123Date(from value: String?) -> Date? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: trimmed)
    }
}

/// Tracks the difference between the device clock and JustTCG's response clock.
/// Delta request cutoffs are shifted into server time and widened by a safety
/// margin; local freshness and synchronization bookkeeping stay in device time.
final class JustTCGServerClock: @unchecked Sendable {
    static let shared = JustTCGServerClock()
    /// Through the pricing proxy an answer may come from its shared cache, so
    /// the margin also covers the oldest cached quote it will serve as fresh.
    static var deltaSafetyMargin: TimeInterval {
        15 * 60 + (PricingProxy.isEnabled ? PricingProxy.maximumCachedQuoteAge : 0)
    }

    private let lock = NSLock()
    private var offsetFromDevice: TimeInterval?
    private let now: @Sendable () -> Date

    init(now: @escaping @Sendable () -> Date = { .now }) {
        self.now = now
    }

    var serverClockOffset: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return offsetFromDevice
    }

    func observe(serverDateHeader: String?, deviceNow: Date? = nil) {
        let deviceNow = deviceNow ?? now()
        guard let serverDate = HTTPDateParser.rfc1123Date(from: serverDateHeader) else {
            return
        }
        lock.lock()
        offsetFromDevice = serverDate.timeIntervalSince(deviceNow)
        lock.unlock()
    }

    func deltaRequestCutoff(for localCutoff: Date) -> Date {
        Self.deltaRequestCutoff(for: localCutoff, serverClockOffset: serverClockOffset)
    }

    static func deltaRequestCutoff(
        for localCutoff: Date,
        serverClockOffset: TimeInterval?
    ) -> Date {
        localCutoff.addingTimeInterval(
            (serverClockOffset ?? 0) - deltaSafetyMargin
        )
    }
}

/// Serializes request start times across every JustTCG API client.
///
/// Waiters are held until their slot is actually available instead of reserving
/// timestamps in advance. That makes cancellation cheap: a cancelled waiter is
/// removed without consuming a request slot. Interactive work is selected ahead
/// of queued background work, while requests within each lane remain FIFO.
actor JustTCGPacer {
    static let shared = JustTCGPacer()

    private struct Waiter {
        let id: UUID
        let lane: JustTCGRequestLane
        let minimumInterval: TimeInterval
        let enqueuedAt: Date
        let continuation: CheckedContinuation<Void, Error>
    }

    private var waiters: [Waiter] = []
    private var lastGrantedAt: Date?
    private var lastGrantedInterval: TimeInterval = 0
    private var timer: Task<Void, Never>?
    private var timerGeneration: UInt = 0

    func wait(
        lane: JustTCGRequestLane,
        minimumInterval: TimeInterval
    ) async throws {
        let id = UUID()
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                enqueue(
                    Waiter(
                        id: id,
                        lane: lane,
                        minimumInterval: minimumInterval,
                        enqueuedAt: .now,
                        continuation: continuation
                    )
                )
            }
        }, onCancel: {
            Task { await self.cancel(id: id) }
        })
    }

    private func enqueue(_ waiter: Waiter) {
        guard !Task.isCancelled else {
            waiter.continuation.resume(throwing: CancellationError())
            return
        }
        waiters.append(waiter)
        restartTimer()
    }

    private func cancel(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
        restartTimer()
    }

    private func restartTimer() {
        timerGeneration &+= 1
        timer?.cancel()
        timer = nil
        scheduleNext()
    }

    private func scheduleNext() {
        guard timer == nil else { return }

        while !waiters.isEmpty {
            let index = nextWaiterIndex()
            let waiter = waiters[index]
            let now = Date.now
            let requiredGap = max(waiter.minimumInterval, lastGrantedInterval)
            let earliest = lastGrantedAt?.addingTimeInterval(requiredGap) ?? now
            let delay = earliest.timeIntervalSince(now)

            if delay > 0 {
                let generation = timerGeneration
                timer = Task { [weak self] in
                    do {
                        try await Task.sleep(for: .seconds(delay))
                    } catch {
                        return
                    }
                    guard !Task.isCancelled else { return }
                    await self?.fireTimer(generation: generation)
                }
                return
            }

            let granted = waiters.remove(at: index)
            lastGrantedAt = now
            lastGrantedInterval = waiter.minimumInterval
            PerformanceSignpost.emitEvent(
                "justTCGRequestSlotGranted",
                "lane=\(waiter.lane == .interactive ? "interactive" : "background") waitMs=\(max(0, Int(now.timeIntervalSince(waiter.enqueuedAt) * 1_000)))"
            )
            granted.continuation.resume()
        }
    }

    private func fireTimer(generation: UInt) {
        guard generation == timerGeneration else { return }
        timer = nil
        scheduleNext()
    }

    private func nextWaiterIndex() -> Int {
        waiters.firstIndex(where: { $0.lane == .interactive }) ?? 0
    }
}

/// Which lane a request is spending from.
///
/// Background refreshes stop short of the daily ceiling so that an explicit user
/// action — opening a sealed set, choosing a grade — still works at 5pm. Without
/// this, an overnight refresh would routinely leave the app unable to answer the
/// one question the user actually asked.
enum JustTCGRequestLane: Sendable, Equatable {
    /// Automatic refreshes. Stops at the background ceiling.
    case background
    /// Something the user is waiting on. May spend into the reserve.
    case interactive

    var ceiling: Int {
        switch self {
        case .background: return JustTCGQuota.backgroundDailyCeiling
        case .interactive: return JustTCGQuota.dailyHardLimit
        }
    }
}

/// The tier's published allowances, held below the documented limits so that a
/// vendor-side accounting difference cannot turn into a hard failure.
enum JustTCGQuota {
    /// Documented free tier is 100/day; keep five requests of headroom for
    /// provider-side accounting differences and out-of-app usage.
    static var dailyHardLimit: Int { PricingProxy.isEnabled ? 600 : 95 }
    /// Documented free tier is 1,000/month; 900 keeps the same headroom.
    static var monthlyHardLimit: Int { PricingProxy.isEnabled ? 18_000 : 900 }
    /// Background work stops here, leaving 20 for interactive work such as
    /// resolving sealed products and opening marketplace catalog screens.
    static var backgroundDailyCeiling: Int { PricingProxy.isEnabled ? 450 : 75 }
    /// Free tier batch size. One request carries this many variants. Through
    /// the pricing proxy (`pricing-proxy/`, which mirrors these per-install
    /// limits) a batch carries up to 100 and the proxy splits it to the plan.
    static var batchSize: Int { PricingProxy.isEnabled ? 100 : 20 }
    /// The largest `limit` a list request may ask for. The free plan rejects
    /// anything above this outright — `{"error": "Limit must be between 1 and
    /// 20 for your plan."}` — which failed the whole request rather than
    /// returning a short page, so sealed discovery came back empty and its
    /// products were left with neither a price nor a picture.
    static let maximumPageSize = 20

    /// One POST of `batchSize` items costs exactly one request. This is the
    /// whole reason batching matters: 2,000 variants is 100 requests, not 2,000.
    static func requestsNeeded(forVariants count: Int) -> Int {
        guard count > 0 else { return 0 }
        return Int((Double(count) / Double(batchSize)).rounded(.up))
    }
}

/// Authentication, pacing, quota accounting and rate-limit backoff for every
/// JustTCG call.
///
/// One actor so that its ledger cannot be raced and its pacing cannot be
/// defeated by concurrency. The legacy product fallback has a direct request
/// path, but it shares this type's pacer and persisted ledger.
actor JustTCGTransport {
    /// Collection refreshes and interactive Price Check requests share one
    /// pacer. The persisted ledger already shares quota; sharing the actor also
    /// keeps concurrent requests from bypassing the vendor's rate limit.
    static let shared = JustTCGTransport()

    struct Configuration: Sendable {
        var baseURL = URL(string: "https://api.justtcg.com")!
        /// When set, requests go to the operator's pricing proxy instead of
        /// `baseURL` and no customer key is used.
        var proxy: PricingProxy.Endpoint? = PricingProxy.configured
        /// Free tier allows 10 requests/minute; the proxy allows 30 per install.
        var minimumRequestInterval: TimeInterval = PricingProxy.isEnabled ? 2.1 : 6.5
        var timeout: TimeInterval = 25
    }

    enum TransportError: LocalizedError {
        case missingCredentials
        case invalidURL
        case badResponse(status: Int)
        case budgetReached(resetAt: Date)
        case monthlyBudgetReached(resetAt: Date)
        case rateLimited(retryAt: Date)

        var errorDescription: String? {
            switch self {
            case .missingCredentials: return "No pricing API key is saved. Add your JustTCG key in Settings."
            case .invalidURL: return "The pricing request could not be built."
            case let .badResponse(status): return "The pricing service returned \(status)."
            case .budgetReached: return "Today's pricing request budget is used up."
            case .monthlyBudgetReached: return "This month's pricing request budget is used up."
            case .rateLimited: return "The pricing service asked us to wait."
            }
        }
    }

    private let configuration: Configuration
    private let session: URLSession
    private let ledger: JustTCGRequestLedger
    private let waitForPacing: @Sendable (JustTCGRequestLane, TimeInterval) async throws -> Void
    private let apiKeyOverride: String?
    private let serverClock: JustTCGServerClock

    init(
        configuration: Configuration = Configuration(),
        session: URLSession = .shared,
        ledger: JustTCGRequestLedger = JustTCGRequestLedger(),
        pacer: JustTCGPacer = .shared,
        apiKeyOverride: String? = nil,
        serverClock: JustTCGServerClock = .shared,
        pacingWait: (@Sendable (JustTCGRequestLane, TimeInterval) async throws -> Void)? = nil
    ) {
        self.configuration = configuration
        self.session = session
        self.ledger = ledger
        // The default still uses the shared production pacer. A controlled
        // wait lets contract tests exercise the final reservation without a timer race.
        self.waitForPacing = pacingWait ?? { lane, interval in
            try await pacer.wait(lane: lane, minimumInterval: interval)
        }
        self.apiKeyOverride = apiKeyOverride
        self.serverClock = serverClock
    }

    func snapshot(now: Date = .now) -> JustTCGRequestLedger.Snapshot {
        ledger.snapshot(now: now)
    }

    // MARK: - Requests

    func get<Response: Decodable>(
        _ path: String,
        query: [(String, String)] = [],
        lane: JustTCGRequestLane,
        as type: Response.Type = Response.self
    ) async throws -> Response {
        let request = try buildRequest(path: path, query: query, method: "GET", body: nil, lane: lane)
        return try await perform(request, lane: lane)
    }

    /// Header metadata travels with its own response, avoiding shared mutable
    /// pagination state when several lookups use the transport concurrently.
    func getPage<Response: Decodable>(
        _ path: String, query: [(String, String)], lane: JustTCGRequestLane,
        as type: Response.Type = Response.self
    ) async throws -> (value: Response, link: String?) {
        let request = try buildRequest(path: path, query: query, method: "GET", body: nil, lane: lane)
        return try await performPage(request, lane: lane)
    }

    func post<Body: Encodable, Response: Decodable>(
        _ path: String,
        query: [(String, String)] = [],
        body: Body,
        lane: JustTCGRequestLane,
        as type: Response.Type = Response.self
    ) async throws -> Response {
        let encoded = try JSONEncoder().encode(body)
        let request = try buildRequest(path: path, query: query, method: "POST", body: encoded, lane: lane)
        return try await perform(request, lane: lane)
    }

    private func checkAllowance(_ reservation: JustTCGRequestLedger.Reservation) throws {
        switch reservation {
        case .allowed: break
        case let .dailyReached(resetAt): throw TransportError.budgetReached(resetAt: resetAt)
        case let .monthlyReached(resetAt): throw TransportError.monthlyBudgetReached(resetAt: resetAt)
        case let .rateLimited(retryAt): throw TransportError.rateLimited(retryAt: retryAt)
        }
    }

    private func perform<Response: Decodable>(
        _ request: URLRequest,
        lane: JustTCGRequestLane
    ) async throws -> Response {
        let page: (value: Response, link: String?) = try await performPage(request, lane: lane)
        return page.value
    }

    private func performPage<Response: Decodable>(
        _ request: URLRequest,
        lane: JustTCGRequestLane
    ) async throws -> (value: Response, link: String?) {
        try Task.checkCancellation()
        try checkAllowance(ledger.availability(lane: lane))
        // Pace before reserving. If a queued request is cancelled while waiting,
        // it never consumes the day's allowance.
        try await pace(lane: lane)
        guard !Task.isCancelled else { throw CancellationError() }

        // Reserve immediately before the call, never optimistically in advance,
        // so an abandoned plan does not silently consume the day's allowance.
        try checkAllowance(ledger.reserve(lane: lane))

        let requestID = PerformanceSignpost.makeID()
        let requestPath = request.url?.path ?? "unknown"
        let requestState = PerformanceSignpost.beginInterval(
            "justTCGNetworkRequest",
            id: requestID,
            "path=\(requestPath) lane=\(lane == .interactive ? "interactive" : "background")"
        )
        var requestOutcome = "error"
        defer {
            PerformanceSignpost.endInterval(
                "justTCGNetworkRequest",
                requestState,
                "path=\(requestPath) result=\(requestOutcome)"
            )
        }
        var request = request
        if let proxy = configuration.proxy {
            await PricingProxy.authorize(&request, endpoint: proxy, lane: lane)
        }
        let (data, response) = try await session.data(for: request, delegate: PricingRedirectGuard.shared)
        guard let http = response as? HTTPURLResponse else {
            throw TransportError.badResponse(status: -1)
        }

        if http.statusCode == 429 {
            let now = Date.now
            let retryAt = Self.rateLimitRetryDate(
                from: http.value(forHTTPHeaderField: "Retry-After"),
                responseData: data,
                now: now,
                quotaRecheckAt: ledger.snapshot(now: now).dailyResetAt
            )
            // Persisted, so a 429 near the end of a session still holds after a
            // relaunch rather than being retried immediately.
            if configuration.proxy != nil {
                ledger.recordProxyRefusal(until: retryAt, lane: lane, now: now)
            } else {
                ledger.recordRateLimit(until: retryAt)
            }
            throw TransportError.rateLimited(retryAt: retryAt)
        }

        guard (200..<300).contains(http.statusCode) else {
            requestOutcome = "http-\(http.statusCode)"
            if configuration.proxy != nil { await PricingProxy.noteRejection(http) }
            throw TransportError.badResponse(status: http.statusCode)
        }
        requestOutcome = "http-\(http.statusCode)"

        // An automatic refresh must not record a past-TTL proxy answer as a
        // successful check; it keeps the prices it already holds instead.
        if configuration.proxy != nil, lane == .background, PricingProxy.isStale(http) {
            requestOutcome = "proxy-stale"
            throw TransportError.badResponse(status: 503)
        }

        serverClock.observe(
            serverDateHeader: http.value(forHTTPHeaderField: "Date")
        )

        // Every response carries the vendor's own view of the allowance. A
        // second cheap decode over bytes already in hand — no extra request —
        // keeps the local ledger honest against an account that may have been
        // spent from elsewhere.
        if let envelope = try? JSONDecoder().decode(QuotaEnvelope.self, from: data),
           let metadata = envelope.metadata {
            ledger.syncFromServer(metadata)
        }

        let decoder = configuration.proxy == nil ? JSONDecoder() : try PricingProxy.decoder(for: http)
        return (try decoder.decode(Response.self, from: data), http.value(forHTTPHeaderField: "Link"))
    }

    private func buildRequest(
        path: String,
        query: [(String, String)],
        method: String,
        body: Data?,
        lane: JustTCGRequestLane
    ) throws -> URLRequest {
        // Through the proxy the operator holds the credential; the request
        // carries install/lane headers (added in `performPage`) instead.
        let key: String?
        if configuration.proxy != nil {
            key = nil
        } else {
            guard let saved = (apiKeyOverride ?? PriceVendorCredentials.key)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !saved.isEmpty else {
                throw TransportError.missingCredentials
            }
            key = saved
        }
        let base = configuration.proxy?.baseURL ?? configuration.baseURL
        guard var components = URLComponents(
            url: base.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        ) else {
            throw TransportError.invalidURL
        }
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        guard let url = components.url else { throw TransportError.invalidURL }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = configuration.timeout
        request.httpBody = body
        if let key { request.setValue(key, forHTTPHeaderField: "x-api-key") }
        // Cloudflare fronts this API and rejects a default client User-Agent
        // with error 1010 — a 403 that reads exactly like an auth failure.
        request.setValue(ScanStashUserAgent.value, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func pace(lane: JustTCGRequestLane) async throws {
        try await waitForPacing(lane, configuration.minimumRequestInterval)
    }

    /// Just the quota block, for reading it out of any response regardless of
    /// what the caller asked to decode.
    private struct QuotaEnvelope: Decodable {
        let metadata: JustTCGQuotaMetadata?

        enum CodingKeys: String, CodingKey {
            case metadata = "_metadata"
        }
    }

    private struct RateLimitError: Decodable {
        let code: String?
    }

    /// Missing retry headers do not prove the daily allowance is exhausted.
    /// Explicit quota errors retain a next-day recheck; for monthly exhaustion
    /// this is a bounded recheck, not a claim about the account's billing date.
    nonisolated static func rateLimitRetryDate(
        from retryAfter: String?,
        responseData: Data,
        now: Date,
        quotaRecheckAt: Date
    ) -> Date {
        if let retryAt = retryDate(from: retryAfter, now: now) { return retryAt }
        let code = (try? JSONDecoder().decode(RateLimitError.self, from: responseData))?.code
        if code == "DAILY_LIMIT_EXCEEDED" || code == "REQUEST_LIMIT_EXCEEDED" {
            return quotaRecheckAt
        }
        return now.addingTimeInterval(60 * 15)
    }

    /// `Retry-After` is either delta-seconds or an HTTP date. Both are accepted
    /// because servers use both, and guessing wrong means either hammering a
    /// rate-limited endpoint or sleeping for hours.
    nonisolated static func retryDate(from value: String?, now: Date) -> Date? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 {
            return now.addingTimeInterval(seconds)
        }
        return HTTPDateParser.rfc1123Date(from: value)
    }
}
