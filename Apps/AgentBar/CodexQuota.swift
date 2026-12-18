import AgentBarCore
import AgentBarNotifications
import AgentBarUI
import CodexAppServer
import Foundation

/// Codex's limits, as the panel needs to see them.
///
/// The counterpart of `CodexIntegration`, and it lives here for the same
/// reason: `CodexAppServer` carries numbers and durations, `AgentBarUI` carries
/// the strings, and neither may import the other. The app target is where both
/// are already linked, so the joining happens here — the same shape as
/// `IntegrationStatus`.
///
/// It stays a joining and nothing more. Naming a window is a decision with rules
/// worth testing, so those rules are `UsageWindow.label` in `AgentBarUI`, where
/// `swift test` reaches them; `Apps/` has no test target.
enum CodexQuota {
    static func usageReport(from snapshot: QuotaSnapshot) -> UsageReport {
        let status: UsageReport.Status =
            switch snapshot.status {
            case .unavailable: .unavailable
            case .fresh: .fresh
            case .stale: .stale
            case .failed: .failed
            }
        let windows: [UsageWindow] =
            snapshot.lastAvailable?.windows.map { window in
                let identifier = window.limitId?.trimmingCharacters(in: .whitespacesAndNewlines)
                return UsageWindow(
                    provider: .codex,
                    name: UsageWindow.label(
                        name: window.limitName,
                        windowDuration: window.windowDuration,
                        identifier: identifier),
                    fractionUsed: window.fractionUsed,
                    resetsAt: window.resetsAt)
            } ?? []
        return UsageReport(
            provider: .codex, status: status, takenAt: snapshot.lastAvailable?.takenAt,
            windows: windows)
    }
}

extension CodexQuota {
    private static func baseName(_ window: QuotaWindow) -> String {
        UsageWindow.label(
            name: window.limitName ?? window.bucketKey ?? window.limitId,
            windowDuration: window.windowDuration, identifier: nil) ?? String(localized: "Usage")
    }

    /// A quiet sibling can have the same visible label as the window that alerted.
    static func lines(for alerts: [QuotaAlert], in reading: QuotaReading) -> [QuotaNoticeLine] {
        let counts = reading.windows.reduce(into: [String: Int]()) { counts, window in
            counts[baseName(window), default: 0] += 1
        }
        return alerts.map { alert in
            let window = alert.window
            let base = baseName(window)
            var label = base
            if counts[base, default: 0] > 1, let role = window.role,
                let bucket = window.bucketKey ?? window.limitId
            {
                let slot =
                    role == .primary ? String(localized: "primary") : String(localized: "secondary")
                label = String(localized: "\(base) (\(bucket), \(slot))")
            }
            switch alert.change {
            case .threshold(let level, let used):
                return QuotaNoticeLine(
                    kind: .threshold,
                    text: String(localized: "\(label): \(used)% used (\(level)% warning)."))
            case .reset:
                return QuotaNoticeLine(
                    kind: .reset, text: String(localized: "\(label): quota window renewed."))
            case .jump(let points, let elapsed):
                let interval = DurationText.spoken(elapsed)
                return QuotaNoticeLine(
                    kind: .jump,
                    text: String(
                        localized: "\(label): up \(points) percentage points in \(interval)."))
            }
        }
    }
}

extension AppDelegate {
    func observeQuota(_ observation: QuotaObservation) async {
        guard let notifications else { return }
        let alerts = quotaPolicy.evaluate(
            observation, rules: notifications.settings.quota.rules, now: SystemTimeSource().now)
        guard !alerts.isEmpty else { return }
        let lines = CodexQuota.lines(for: alerts, in: observation.reading)
        await notifications.deliverQuota(lines, provider: .codex)
    }
}
