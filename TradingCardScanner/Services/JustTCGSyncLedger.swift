import Foundation

/// The persisted daily allowance and the app's UTC calendar-month spending budget.
///
/// Not an actor: its small UserDefaults transactions are protected by a lock
/// because both the shared transport and the direct product fallback use it.
/// Keeping it a plain type makes it directly testable against an injected
/// `UserDefaults` suite without awaiting anything.
struct JustTCGRequestLedger: @unchecked Sendable {
    /// Transport and identity lookup are separate actors, but they spend from
    /// the same persisted allowance. The lock makes each read/modify/write
    /// reservation atomic across those actors as well as across app tasks.
    private static let accessLock = NSLock()

    struct Snapshot: Equatable, Sendable {
        let usedToday: Int
        let remainingToday: Int
        let usedThisMonth: Int
        let remainingThisMonth: Int
        let dailyResetAt: Date
        let monthlyResetAt: Date
        let retryAt: Date?

        /// What the collection status line reports.
        var dailyDescription: String {
            "\(remainingToday)/\(JustTCGQuota.dailyHardLimit) requests available today"
        }

        var monthlyDescription: String {
            "\(remainingThisMonth)/\(JustTCGQuota.monthlyHardLimit) requests left in this app's monthly budget"
        }
    }

    enum Reservation: Equatable, Sendable {
        case allowed
        case dailyReached(resetAt: Date)
        case monthlyReached(resetAt: Date)
        case rateLimited(retryAt: Date)
    }

    private let defaults: UserDefaults
    private let dayKey = "justTCGBudgetDay"
    private let monthKey = "justTCGBudgetMonth"
    private let usedTodayKey = "justTCGRequestsUsedToday"
    private let usedMonthKey = "justTCGRequestsUsedThisMonth"
    private let blockedUntilKey = "justTCGBlockedUntil"
    private static func proxyHoldKey(_ lane: JustTCGRequestLane) -> String {
        lane == .background ? "justTCGProxyBackgroundHoldUntil" : "justTCGProxyInteractiveHoldUntil"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// A non-spending preflight. Availability can change while a request waits
    /// for the pacer, so the transport must still reserve immediately before HTTP.
    func availability(lane: JustTCGRequestLane, now: Date = .now) -> Reservation {
        Self.withLock {
            rolloverIfNeeded(now: now)
            return reservationStatus(lane: lane, now: now)
        }
    }

    /// Take one request from the allowance, or explain why it cannot.
    ///
    /// The lane decides the ceiling: background work stops at 75 so the last 20
    /// stay available for whatever the user asks for directly.
    func reserve(lane: JustTCGRequestLane, now: Date = .now) -> Reservation {
        Self.withLock {
            rolloverIfNeeded(now: now)
            let status = reservationStatus(lane: lane, now: now)
            guard case .allowed = status else { return status }
            defaults.set(defaults.integer(forKey: usedTodayKey) + 1, forKey: usedTodayKey)
            defaults.set(defaults.integer(forKey: usedMonthKey) + 1, forKey: usedMonthKey)
            return .allowed
        }
    }

    /// Called only while holding the ledger lock.
    private func reservationStatus(lane: JustTCGRequestLane, now: Date) -> Reservation {
        if let retryAt = activeHold(for: lane, now: now) { return .rateLimited(retryAt: retryAt) }
        guard defaults.integer(forKey: usedMonthKey) < JustTCGQuota.monthlyHardLimit else {
            return .monthlyReached(resetAt: nextMonthStart(after: now))
        }
        guard defaults.integer(forKey: usedTodayKey) < lane.ceiling else {
            return .dailyReached(resetAt: nextDayStart(after: now))
        }
        return .allowed
    }

    private func activeHold(for lane: JustTCGRequestLane, now: Date) -> Date? {
        [blockedUntilKey, Self.proxyHoldKey(lane)]
            .compactMap { defaults.object(forKey: $0) as? Date }
            .filter { $0 > now }
            .max()
    }

    /// The pricing proxy refuses background work first, to keep an allowance
    /// for people waiting on an answer, and it can still answer either lane
    /// from its cache. So its refusal holds only the refused lane, and only
    /// briefly: its own reset can be a month away.
    func recordProxyRefusal(until date: Date, lane: JustTCGRequestLane, now: Date = .now) {
        Self.withLock {
            defaults.set(min(date, now.addingTimeInterval(PricingProxy.maximumRefusalHold)),
                         forKey: Self.proxyHoldKey(lane))
        }
    }

    /// A vendor 429 blocks every lane until the server's own retry moment. Recorded
    /// without consuming an allowance — being told to wait is not a request the
    /// user got any value from.
    func recordRateLimit(until date: Date) {
        Self.withLock {
            let existing = defaults.object(forKey: blockedUntilKey) as? Date
            if let existing, existing >= date { return }
            defaults.set(date, forKey: blockedUntilKey)
        }
    }

    /// Daily counts share the provider's UTC reset and can be reconciled upward.
    /// Monthly metadata describes a billing period with no documented period ID
    /// or reset timestamp. It cannot be merged into our calendar-month budget.
    /// The provider enforces its own monthly allowance; explicit exhaustion is
    /// handled by the persisted 429 cooldown, independently of this local cap.
    func syncFromServer(_ metadata: JustTCGQuotaMetadata, now: Date = .now) {
        Self.withLock {
            rolloverIfNeeded(now: now)
            if let used = metadata.apiDailyRequestsUsed {
                defaults.set(max(used, defaults.integer(forKey: usedTodayKey)), forKey: usedTodayKey)
            }
        }
    }

    func snapshot(now: Date = .now) -> Snapshot {
        Self.withLock {
            rolloverIfNeeded(now: now)
            let usedToday = defaults.integer(forKey: usedTodayKey)
            let usedMonth = defaults.integer(forKey: usedMonthKey)
            return Snapshot(
                usedToday: usedToday,
                remainingToday: max(JustTCGQuota.dailyHardLimit - usedToday, 0),
                usedThisMonth: usedMonth,
                remainingThisMonth: max(JustTCGQuota.monthlyHardLimit - usedMonth, 0),
                dailyResetAt: nextDayStart(after: now),
                monthlyResetAt: nextMonthStart(after: now),
                // The snapshot backs the refresh status line, which is background work.
                retryAt: activeHold(for: .background, now: now)
            )
        }
    }

    private static func withLock<Result>(_ body: () -> Result) -> Result {
        accessLock.lock()
        defer { accessLock.unlock() }
        return body()
    }

    // MARK: - Rollover

    private func rolloverIfNeeded(now: Date) {
        let calendar = Self.utcCalendar
        let today = calendar.startOfDay(for: now)
        if defaults.object(forKey: dayKey) as? Date != today {
            defaults.set(today, forKey: dayKey)
            defaults.set(0, forKey: usedTodayKey)
        }

        let month = calendar.dateInterval(of: .month, for: now)?.start ?? today
        if defaults.object(forKey: monthKey) as? Date != month {
            defaults.set(month, forKey: monthKey)
            defaults.set(0, forKey: usedMonthKey)
        }
    }

    private func nextDayStart(after date: Date) -> Date {
        let calendar = Self.utcCalendar
        return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: date))
            ?? date.addingTimeInterval(24 * 60 * 60)
    }

    private func nextMonthStart(after date: Date) -> Date {
        let calendar = Self.utcCalendar
        let start = calendar.dateInterval(of: .month, for: date)?.start ?? date
        return calendar.date(byAdding: .month, value: 1, to: start)
            ?? date.addingTimeInterval(30 * 24 * 60 * 60)
    }

    /// UTC so the reset moment does not move when the user travels, and so two
    /// devices in different zones agree about which day it is.
    private static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }
}

/// Where synchronisation stands per game and API version, persisted.
///
/// The rule this exists to enforce: `updated_after` is only safe once a complete
/// pass has succeeded. Before that, a variant missing from a delta response is
/// indistinguishable from one that was never fetched.
struct JustTCGSyncLedger: @unchecked Sendable {
    /// A sync checkpoint is a read/modify/write transaction. UserDefaults is
    /// thread-safe for individual operations, but that guarantee does not make
    /// the checkpoint transaction atomic across the shared transport actors.
    private static let accessLock = NSLock()
    private let defaults: UserDefaults
    private let key = "justTCGSyncCheckpoints"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func checkpoint(game: CardGame, apiVersion: String) -> JustTCGSyncCheckpoint {
        Self.withLock {
            checkpointUnlocked(game: game, apiVersion: apiVersion)
        }
    }

    /// The moment to pass as `updated_after`, or nil when a full pass is still
    /// required.
    func deltaCutoff(game: CardGame, apiVersion: String) -> Date? {
        Self.withLock {
            let checkpoint = checkpointUnlocked(game: game, apiVersion: apiVersion)
            guard checkpoint.supportsDeltaSync else { return nil }
            return checkpoint.lastCompleteSyncAt
        }
    }

    func recordProviderClock(game: CardGame, apiVersion: String, updatedAt: Date?) {
        Self.withLock {
            var checkpoint = checkpointUnlocked(game: game, apiVersion: apiVersion)
            checkpoint.providerLastUpdated = updatedAt
            writeUnlocked(checkpoint)
        }
    }

    /// Only called when *every* batch in a pass succeeded. A partial pass must
    /// not advance the checkpoint, or the next delta would skip whatever the
    /// failed batch contained.
    func recordCompleteSync(game: CardGame, apiVersion: String, at date: Date = .now) {
        Self.withLock {
            var checkpoint = checkpointUnlocked(game: game, apiVersion: apiVersion)
            checkpoint.lastCompleteSyncAt = date
            writeUnlocked(checkpoint)
        }
    }

    private func checkpointUnlocked(game: CardGame, apiVersion: String) -> JustTCGSyncCheckpoint {
        allUnlocked()[Self.identifier(game: game, apiVersion: apiVersion)]
            ?? JustTCGSyncCheckpoint(game: game.rawValue, apiVersion: apiVersion)
    }

    private func allUnlocked() -> [String: JustTCGSyncCheckpoint] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(
                [String: JustTCGSyncCheckpoint].self, from: data
              ) else {
            return [:]
        }
        return decoded
    }

    private func writeUnlocked(_ checkpoint: JustTCGSyncCheckpoint) {
        var checkpoints = allUnlocked()
        checkpoints[Self.identifier(game: checkpoint.game, apiVersion: checkpoint.apiVersion)] = checkpoint
        guard let data = try? JSONEncoder().encode(checkpoints) else { return }
        defaults.set(data, forKey: key)
    }

    private static func withLock<Result>(_ body: () -> Result) -> Result {
        accessLock.lock()
        defer { accessLock.unlock() }
        return body()
    }

    private static func identifier(game: CardGame, apiVersion: String) -> String {
        identifier(game: game.rawValue, apiVersion: apiVersion)
    }

    private static func identifier(game: String, apiVersion: String) -> String {
        "\(game)|\(apiVersion)"
    }
}
