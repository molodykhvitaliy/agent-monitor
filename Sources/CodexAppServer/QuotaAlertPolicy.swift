import AgentBarCore
import Foundation

/// A fact about one metered window. Rendering and sound selection belong to the caller.
public struct QuotaAlert: Sendable {
    public enum Change: Sendable, Equatable {
        case threshold(level: Int, used: Int)
        case jump(points: Int, elapsed: Duration)
        case reset
    }

    public let window: QuotaWindow
    public let change: Change
}

public struct QuotaAlertPolicy: Sendable {
    static let maximumWindows = 64
    // At the five-minute floor a thirty-minute lookback spans at most seven samples.
    static let maximumSamples = 8

    enum Continuity { case initial, adjacent, unknown }

    struct Sample: Sendable {
        let instant: MonotonicInstant
        let date: Date
        let percent: Int
        let reset: Date?
    }

    struct Cycle: Sendable {
        var covered: Set<Int> = []
        var samples: [Sample] = []
        var lastJump: MonotonicInstant?
    }

    private(set) var cycles: [QuotaWindow.Identity: Cycle] = [:]
    private var hasEligibleReading = false
    private var lastReading: MonotonicInstant?
    private var previousRules = QuotaAlertRules()
    private var evictedLevels: Set<Int> = []

    public init() {}

    public mutating func evaluate(
        _ observation: QuotaObservation, rules: QuotaAlertRules, now: MonotonicInstant
    ) -> [QuotaAlert] {
        let reading = observation.reading
        guard rules.isValid, now <= observation.freshUntil,
            lastReading.map({ $0 < reading.observedAt }) ?? true
        else { return [] }
        let first = !hasEligibleReading
        let adjacent = observation.previousInstant == lastReading
        lastReading = reading.observedAt
        let jumpEdited =
            rules.minutes != previousRules.minutes || rules.jumpPoints != previousRules.jumpPoints
        previousRules = rules
        guard reading.windows.count <= Self.maximumWindows else {
            // Skip the ambiguous batch. Retain the levels already reported so the next
            // comparable pair can still warn about a previously unused threshold.
            for key in Array(cycles.keys) {
                cycles[key]?.samples.removeAll(keepingCapacity: true)
            }
            return []
        }
        let windows = Self.uniqueWindows(reading.windows)
        let active = Set(windows.compactMap(\.identity))
        var alerts: [QuotaAlert] = []
        for window in windows {
            guard let identity = window.identity, let percent = window.measuredPercent,
                let duration = window.windowDuration, duration > .zero
            else { continue }
            hasEligibleReading = true
            makeRoom(for: identity, active: active)
            var cycle = cycles.removeValue(forKey: identity) ?? Cycle(covered: evictedLevels)
            let sample = Sample(
                instant: reading.observedAt, date: reading.takenAt, percent: percent,
                reset: window.resetsAt)
            let comparable = adjacent && observation.comparableWindows.contains(identity)
            for change in cycle.advance(
                sample, duration: duration,
                continuity: first ? .initial : (comparable ? .adjacent : .unknown),
                rules: rules, jumpEdited: jumpEdited)
            {
                alerts.append(QuotaAlert(window: window, change: change))
            }
            cycles[identity] = cycle
        }
        // Any omitted or invalid sample breaks even a chain whose provider identity survived.
        for key in Array(cycles.keys) where cycles[key]?.samples.last?.instant != reading.observedAt
        {
            cycles[key]?.samples.removeAll(keepingCapacity: true)
        }
        return alerts
    }

    private static func uniqueWindows(_ windows: [QuotaWindow]) -> [QuotaWindow] {
        var seen = Set<QuotaWindow.Identity>()
        var duplicates = Set<QuotaWindow.Identity>()
        for window in windows {
            if let id = window.identity, !seen.insert(id).inserted { duplicates.insert(id) }
        }
        return windows.filter { window in window.identity.map { !duplicates.contains($0) } ?? false
        }
    }

    private mutating func makeRoom(for id: QuotaWindow.Identity, active: Set<QuotaWindow.Identity>)
    {
        guard cycles[id] == nil, cycles.count == Self.maximumWindows,
            let dormant = cycles.keys.first(where: { !active.contains($0) }),
            let old = cycles.removeValue(forKey: dormant)
        else { return }
        evictedLevels.formUnion(old.covered)
    }
}

extension QuotaAlertPolicy.Cycle {
    fileprivate mutating func advance(
        _ sample: QuotaAlertPolicy.Sample, duration: Duration,
        continuity: QuotaAlertPolicy.Continuity,
        rules: QuotaAlertRules, jumpEdited: Bool
    ) -> [QuotaAlert.Change] {
        let previous = samples.last
        let continuous =
            continuity == .adjacent && previous.map { Self.clockAgrees($0, sample) } == true
        let renewed =
            continuous && previous.map { Self.renewed($0, sample, duration: duration) } == true
        let stable = continuous && previous.map { Self.sameCycle($0, sample) } == true
        if !stable || jumpEdited || sample.percent < (previous?.percent ?? 0) {
            samples.removeAll(keepingCapacity: true)
            if renewed || jumpEdited { lastJump = nil }
        }
        var changes: [QuotaAlert.Change] = []
        if renewed {
            covered.removeAll(keepingCapacity: true)
            changes.append(.reset)
        }
        let reached = [rules.lower, rules.upper].filter { sample.percent >= $0 }
        if continuity == .initial || stable || renewed,
            let level = reached.last(where: { !covered.contains($0) })
        {
            changes.append(.threshold(level: level, used: sample.percent))
        }
        covered.formUnion(reached)
        let lookback = Duration.seconds(rules.minutes * 60)
        samples.removeAll { sample.instant - $0.instant > lookback }
        if let base = samples.first(where: { sample.percent - $0.percent >= rules.jumpPoints }),
            lastJump.map({ sample.instant - $0 >= lookback }) ?? true
        {
            changes.append(
                .jump(points: sample.percent - base.percent, elapsed: sample.instant - base.instant)
            )
            lastJump = sample.instant
        }
        if samples.count == QuotaAlertPolicy.maximumSamples { samples.removeFirst() }
        samples.append(sample)
        return changes
    }

    private static func sameCycle(
        _ old: QuotaAlertPolicy.Sample, _ new: QuotaAlertPolicy.Sample
    ) -> Bool {
        guard let before = old.reset, let after = new.reset else {
            return old.reset == nil && new.reset == nil
        }
        // The CLI can shift a future deadline by one wire second between adjacent reads.
        // Once either deadline has arrived, only a confirmed renewal can rearm alerts.
        return new.date < before && new.date < after && abs(after.timeIntervalSince(before)) <= 1
    }

    private static func clockAgrees(
        _ old: QuotaAlertPolicy.Sample, _ new: QuotaAlertPolicy.Sample
    ) -> Bool {
        let wall = new.date.timeIntervalSince(old.date)
        let difference = Duration.seconds(wall) - (new.instant - old.instant)
        return wall > 0 && difference >= .seconds(-1) && difference <= .seconds(1)
    }

    private static func renewed(
        _ old: QuotaAlertPolicy.Sample, _ new: QuotaAlertPolicy.Sample, duration: Duration
    ) -> Bool {
        guard let before = old.reset, let after = new.reset,
            old.date < before, before <= new.date, new.date < after, new.percent < old.percent
        else { return false }
        // A rolling window may begin with the first post-boundary activity. Its new start
        // must fall between the old boundary and this observation (wire precision is seconds).
        let start = after.addingTimeInterval(-Double(duration.components.seconds))
        return start >= before.addingTimeInterval(-1) && start <= new.date.addingTimeInterval(1)
    }
}
