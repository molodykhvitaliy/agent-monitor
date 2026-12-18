import AgentBarCore
import Foundation

/// All quota triggers converge on the same monotonic attempt schedule.
struct QuotaSchedule {
    enum Trigger: String {
        case launch
        case interval
        case turnEnded
        case panelOpened
        case resetDue
        case systemWake
    }

    let interval: Duration

    private(set) var lastAttempt: MonotonicInstant?
    private var nextBackground: MonotonicInstant?
    private var retryNotBefore: MonotonicInstant?
    private var backoff: Duration?
    private var pending: Trigger?
    private var resetAt: Date?
    private var lastRequestedReset: Date?

    init(interval: Duration) {
        self.interval = interval
    }

    mutating func request(_ trigger: Trigger) {
        if pending == nil { pending = trigger }
    }

    mutating func clearRequests() {
        pending = nil
        resetAt = nil
    }

    func next(
        now: MonotonicInstant, wallTime: Date
    ) -> (time: MonotonicInstant, trigger: Trigger) {
        let floor = lastAttempt?.advanced(by: QuotaSettings.minimumSpacing) ?? now
        let earliest = max(floor, retryNotBefore ?? now)
        if let pending { return (earliest, pending) }

        let background = max(nextBackground ?? now, earliest)
        if let resetAt {
            let untilReset = max(0, resetAt.timeIntervalSince(wallTime))
            // Only turn a wall date into a delay if it can beat the next
            // background reading. Distant or invalid stamps need no conversion.
            if untilReset.isFinite, untilReset < (background - now).secondsAsDouble {
                return (max(now.advanced(by: .seconds(untilReset)), earliest), .resetDue)
            }
            if resetAt <= wallTime { return (earliest, .resetDue) }
        }
        return (background, .interval)
    }

    mutating func begin(at now: MonotonicInstant, wallTime: Date) {
        pending = nil
        lastAttempt = now
        // Poll against the start time, with room in the nominal ten minutes
        // for the healthy exchange and ordinary scheduler lateness.
        let lead: Duration = interval == QuotaSettings.defaultInterval ? .seconds(5) : .zero
        nextBackground = now.advanced(by: interval - lead)
        if let resetAt, resetAt <= wallTime {
            lastRequestedReset = resetAt
            self.resetAt = nil
        }
    }

    mutating func succeeded(_ reading: QuotaReading) {
        backoff = nil
        retryNotBefore = nil
        resetAt = reading.windows.lazy.compactMap(\.resetsAt).filter { [lastRequestedReset] in
            $0 > reading.takenAt && $0 != lastRequestedReset
        }.min()
    }

    mutating func failed() {
        guard let lastAttempt else { return }
        let limit = max(.seconds(3600), interval)
        let delay = backoff.map { min($0 * 2, limit) } ?? interval
        backoff = delay
        retryNotBefore = lastAttempt.advanced(by: delay)
        resetAt = nil
    }
}

extension Duration {
    fileprivate var secondsAsDouble: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
