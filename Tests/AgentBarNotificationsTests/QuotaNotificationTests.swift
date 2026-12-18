import AgentBarCore
import Foundation
import Testing

@testable import AgentBarNotifications

@MainActor
@Suite("Account-wide quota notifications")
struct QuotaNotificationTests {
    private let lines = [
        QuotaNoticeLine(kind: .jump, text: "Up 12 percentage points in 10 minutes"),
        QuotaNoticeLine(kind: .threshold, text: "91% used"),
        QuotaNoticeLine(kind: .reset, text: "Weekly window renewed"),
    ]

    @Test func mergedNoticeUsesHighestPriorityEligibleSound() async throws {
        var settings = NotificationSettings()
        settings.quota[.threshold].isEnabled = false
        settings.quota[.reset].sound = .silent
        let presenter = RecordingPresenter()
        let router = await RouterHarness.started(presenter: presenter, settings: settings)
        await router.deliverQuota(lines, provider: .codex)
        let notice = try #require(presenter.posted.first)
        #expect(presenter.posted.count == 1)
        #expect(notice.sound == .silent)
        #expect(notice.body == "Up 12 percentage points in 10 minutes\nWeekly window renewed")
        #expect(notice.categoryIdentifier == NotificationRouter.quotaCategory)
        #expect(!notice.isTimeSensitive)
        #expect(!notice.identifier.contains("session"))
        router.record([Fixture.change("session", to: .waitingInput(question: "Which file?"))])
        await router.flush()
        #expect(presenter.posted.last?.isTimeSensitive == true)
        #expect(presenter.posted.last?.identifier != notice.identifier)
    }

    @Test func successiveQuotaNoticesHaveDistinctRequestsInOneThread() async throws {
        let presenter = RecordingPresenter()
        let router = await RouterHarness.started(presenter: presenter)
        await router.deliverQuota(lines, provider: .codex)
        await router.deliverQuota(lines, provider: .codex)
        #expect(await router.testQuota(.reset, provider: .codex) == .sent(count: 1))
        #expect(Set(presenter.posted.map(\.identifier)).count == 3)
        #expect(Set(presenter.posted.map(\.threadIdentifier)).count == 1)
        #expect(
            presenter.posted.allSatisfy {
                $0.categoryIdentifier == NotificationRouter.quotaCategory
            })
    }

    @Test func authorizationAndSuppression() async {
        let presenter = RecordingPresenter(status: .denied)
        let focused = StubFrontmostApplication()
        let router = await RouterHarness.started(presenter: presenter, frontmost: focused)
        await router.deliverQuota(lines, provider: .codex)
        #expect(await router.testQuota(.jump, provider: .codex) == .notAuthorised)
        presenter.status = .provisional
        await router.refreshAuthorization()
        var settings = router.settings
        settings.focusSuppression = FocusSuppression(
            isEnabled: true,
            applications: [SuppressingApplication(bundleIdentifier: "focus.test", name: "Focus")])
        focused.bundleIdentifier = "focus.test"
        router.update(settings)
        await router.deliverQuota(lines, provider: .codex)
        #expect(presenter.posted.isEmpty)
        settings.isEnabled = false
        router.update(settings)
        #expect(await router.testQuota(.jump, provider: .codex) == .notificationsOff)
        settings.isEnabled = true
        settings.quota[.jump].isEnabled = false
        router.update(settings)
        #expect(await router.testQuota(.jump, provider: .codex) == .everyEventDisabled)
        #expect(await router.testQuota(.reset, provider: .codex) == .sent(count: 1))
        presenter.failure = "Centre refused"
        #expect(
            await router.testQuota(.reset, provider: .codex) == .failed(reason: "Centre refused"))
    }

    @Test func urgentSessionCanPostWhileQuotaSubmissionIsSuspended() async {
        let presenter = RecordingPresenter()
        let router = await RouterHarness.started(presenter: presenter)
        var released = false
        var waiting: CheckedContinuation<Void, Never>?
        presenter.beforePost = { notice in
            if notice.categoryIdentifier == NotificationRouter.quotaCategory {
                await withCheckedContinuation { continuation in
                    if released {
                        continuation.resume()
                    } else {
                        waiting = continuation
                    }
                }
            }
        }
        let quota = Task { await router.deliverQuota(lines, provider: .codex) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while waiting == nil && ContinuousClock.now < deadline { await Task.yield() }
        #expect(waiting != nil)
        router.record([Fixture.change("urgent", to: .waitingInput(question: "Which file?"))])
        while presenter.posted.isEmpty && ContinuousClock.now < deadline { await Task.yield() }
        #expect(presenter.posted.first?.identifier == "urgent")
        released = true
        waiting?.resume()
        await quota.value
        #expect(presenter.posted.count == 2)
    }

    @Test func damagedQuotaRulesPreserveIndependentPreferences() throws {
        var settings = NotificationSettings()
        settings.quota.rules.lower = 70
        settings.quota[.reset].isEnabled = false
        settings.quota[.jump].sound = .silent
        let data = try JSONEncoder().encode(settings)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var quota = try #require(object["quota"] as? [String: Any])
        var rules = try #require(quota["rules"] as? [String: Any])
        rules.removeValue(forKey: "minutes")
        quota["rules"] = rules
        var rows = try #require(quota["preferences"] as? [Any])
        rows.insert(contentsOf: ["future", ["isEnabled": false]], at: 0)
        quota["preferences"] = rows
        object["quota"] = quota
        let modified = try JSONSerialization.data(withJSONObject: object)
        let recovered = try JSONDecoder().decode(NotificationSettings.self, from: modified)
        #expect(recovered.quota.rules.minutes == 15)
        #expect(recovered.quota.rules.lower == 70)
        #expect(!recovered.quota[.reset].isEnabled)
        #expect(recovered.quota[.jump].sound == .silent)
    }

    @Test func additivePreferenceDecoding() throws {
        var settings = NotificationSettings()
        settings.isEnabled = false
        settings.quota.rules.lower = 60
        settings.quota[.reset].sound = .silent
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(NotificationSettings.self, from: data) == settings)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for bad in [nil, "invalid"] as [String?] {
            object["quota"] = bad
            let bytes = try JSONSerialization.data(withJSONObject: object)
            let recovered = try JSONDecoder().decode(NotificationSettings.self, from: bytes)
            #expect(!recovered.isEnabled)
            #expect(recovered.preferences == settings.preferences)
            #expect(recovered.quota.rules == QuotaAlertRules())
        }
        settings.quota.rules.upper = 200
        let invalid = try JSONEncoder().encode(settings)
        let recovered = try JSONDecoder().decode(NotificationSettings.self, from: invalid)
        #expect(recovered.quota.rules.isValid)
        #expect(recovered.quota[.reset].sound == .silent)
    }
}
