import AgentBarCore
import AgentBarNotifications
import AgentBarUI
import Foundation

extension NotificationSettingsBridge {
    /// The one surface whose purpose is proving that notifications arrive, so
    /// every path that sends nothing says so. Reporting success here when the
    /// app is not authorised would leave a user in the documented recovery flow
    /// of `platform-integration.md` §6.3 being told the thing they cannot see
    /// is working.
    func sendTestNotifications(for provider: Provider) async -> TestNotificationResult {
        Self.testResult(await router.sendTestNotifications(for: provider))
    }

    func testQuota(_ kind: QuotaAlertKind) async -> TestNotificationResult {
        let outcome = await router.testQuota(kind, provider: .codex)
        if outcome == .everyEventDisabled {
            return TestNotificationResult(
                text: String(localized: "This quota alert is turned off"), isFault: true)
        }
        return Self.testResult(outcome)
    }

    private static func testResult(
        _ outcome: NotificationRouter.TestOutcome
    ) -> TestNotificationResult {
        switch outcome {
        case .sent(let count):
            TestNotificationResult(
                text: String(
                    localized: "Sent \(count) test notifications",
                    comment: "Result of the settings window's test button"),
                isFault: false)
        case .notificationsOff:
            TestNotificationResult(
                text: String(
                    localized: "Nothing sent — notifications are turned off",
                    comment: "Result of the settings window's test button"),
                isFault: true)
        case .notAuthorised:
            TestNotificationResult(
                text: String(
                    localized: "Nothing sent — macOS has not authorised AgentBar",
                    comment: "Result of the settings window's test button"),
                isFault: true)
        case .everyEventDisabled:
            TestNotificationResult(
                text: String(
                    localized: "Nothing sent — every event is turned off for this provider",
                    comment: "Result of the settings window's test button"),
                isFault: true)
        case .failed(let reason):
            TestNotificationResult(text: reason, isFault: true)
        }
    }
}
