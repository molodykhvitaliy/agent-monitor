import AgentBarCore
import Foundation

/// One subscription usage window, as it leaves this module.
///
/// Structured, not formatted. Every value here is something the App Server
/// actually said; deciding what a 10 080-minute window is *called* is a
/// presentation question, and presentation lives in `AgentBarUI` where the
/// strings can be localised beside every other string in the panel.
///
public struct QuotaWindow: Sendable, Hashable {
    public enum Role: Sendable, Hashable {
        case primary
        case secondary
    }

    public enum Bucket: Sendable, Hashable {
        case mapped(String)
        case legacy(String)
    }

    public struct Identity: Sendable, Hashable {
        public let bucket: Bucket
        public let role: Role
    }

    /// The bucket's own name, verbatim, when the server gave one. It was `null`
    /// in every live reading taken so far, which is exactly why nothing renders
    /// it raw.
    public let limitName: String?
    /// The nested metered bucket ID as supplied, including any whitespace.
    /// Identity validation compares this with the original dictionary key.
    public let limitId: String?
    /// The original dictionary key and the slot within that bucket.
    public let bucketKey: String?
    public let role: Role?
    /// How long the window is. `nil` when the server did not say.
    public let windowDuration: Duration?
    /// 0…1. `nil` is impossible today — `usedPercent` is a required field — but
    /// the type keeps the option so a future schema that drops it degrades to a
    /// row without a bar instead of to a bar at zero.
    public let fractionUsed: Double?
    public let resetsAt: Date?
    /// Original integer for alert evaluation. Display can clamp malformed provider values.
    public internal(set) var measuredPercent: Int?
    var plan: PlanType?

    /// Window identity survives display reordering and ordinary resets. A
    /// non-empty map key identifies its bucket even when the nested ID is absent.
    public var identity: Identity? {
        guard let role else { return nil }
        if let bucketKey {
            guard !bucketKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                limitId == nil || limitId == bucketKey
            else { return nil }
            return Identity(bucket: .mapped(bucketKey), role: role)
        }
        guard let limitId, !limitId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return Identity(bucket: .legacy(limitId), role: role)
    }

    public init(
        limitName: String? = nil,
        limitId: String? = nil,
        bucketKey: String? = nil,
        role: Role? = nil,
        windowDuration: Duration? = nil,
        fractionUsed: Double? = nil,
        resetsAt: Date? = nil
    ) {
        self.limitName = limitName
        self.limitId = limitId
        self.bucketKey = bucketKey
        self.role = role
        self.windowDuration = windowDuration
        self.fractionUsed = fractionUsed
        self.resetsAt = resetsAt
    }

    /// Whether this window says anything at all.
    ///
    /// A **name is not information here**, deliberately. A row carrying only a
    /// title has no bar and no meta line, so it occupies a row's worth of space
    /// to say that a limit exists — which the section's presence already says.
    /// A percentage or a reset time is the least this row can be worth drawing
    /// for.
    var isInformative: Bool {
        fractionUsed != nil || resetsAt != nil
    }
}

/// One successful response with both its display time and its monotonic time.
public struct QuotaReading: Sendable, Hashable {
    /// Bucket order, then primary before secondary.
    public let windows: [QuotaWindow]
    public let takenAt: Date
    public let observedAt: MonotonicInstant
    /// Explicit backend permission for ordinary included usage, if reported.
    public let ordinaryUsageAllowed: Bool?

    /// Plans can identify a discontinuity without identifying the account.
    var plans: Set<PlanType> { Set(windows.compactMap(\.plan)) }

    func comparableWindows(to previous: QuotaReading) -> Set<QuotaWindow.Identity> {
        guard plans == previous.plans else { return [] }
        let current = uniqueWindows
        let earlier = previous.uniqueWindows
        return Set(
            current.compactMap { identity, window in
                guard let duration = window.windowDuration,
                    let old = earlier[identity],
                    old.windowDuration == duration, old.plan == window.plan
                else { return nil }
                return identity
            })
    }

    private var uniqueWindows: [QuotaWindow.Identity: QuotaWindow] {
        let known = windows.compactMap { window in window.identity.map { ($0, window) } }
        let byIdentity = Dictionary(grouping: known, by: \.0)
        return byIdentity.compactMapValues { matches in
            matches.count == 1 ? matches.first?.1 : nil
        }
    }
}

public struct QuotaSnapshot: Sendable, Hashable {
    public enum Status: Sendable, Hashable {
        case unavailable
        case fresh
        case stale
        case failed
    }

    public let status: Status
    /// Includes successful responses that contain no windows.
    public let lastResponse: QuotaReading?
    /// Retained for display across empty or failed reads.
    public let lastAvailable: QuotaReading?
}

/// Delivered once per usable response, outside the panel's presentation path.
/// An empty set of comparable windows establishes a new baseline.
public struct QuotaObservation: Sendable, Hashable {
    public let reading: QuotaReading
    public let comparableWindows: Set<QuotaWindow.Identity>
    /// Binds the continuity decision to the exact predecessor evaluated by the service.
    public let previousInstant: MonotonicInstant?
    public let freshUntil: MonotonicInstant
}
