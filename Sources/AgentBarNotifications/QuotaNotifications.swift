import AgentBarCore
import Foundation
import os

public struct QuotaAlertPreference: Hashable, Codable, Sendable {
    public var isEnabled = true
    public var sound: SoundSelection = .named(BundledSound.quota.fileName)

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = (try? values.decode(Bool.self, forKey: .isEnabled)) ?? true
        sound =
            (try? values.decode(SoundSelection.self, forKey: .sound))
            ?? .named(BundledSound.quota.fileName)
    }
}

public struct QuotaNotificationSettings: Hashable, Codable, Sendable {
    public var rules = QuotaAlertRules()
    public var preferences: [QuotaAlertKind: QuotaAlertPreference] = [:]

    public init() {}

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        rules = (try? values.decode(QuotaAlertRules.self, forKey: .rules)) ?? QuotaAlertRules()
        // Codable represents an enum-keyed dictionary as alternating key/value pairs.
        // Consume both slots even for an unknown future kind or a malformed row.
        guard var rows = try? values.nestedUnkeyedContainer(forKey: .preferences) else { return }
        while !rows.isAtEnd {
            let key = try rows.superDecoder()
            guard !rows.isAtEnd else { break }
            let value = try rows.superDecoder()
            if let raw = try? String(from: key), let kind = QuotaAlertKind(rawValue: raw),
                let item = try? QuotaAlertPreference(from: value)
            {
                preferences[kind] = item
            }
        }
    }

    public subscript(_ kind: QuotaAlertKind) -> QuotaAlertPreference {
        get { preferences[kind] ?? QuotaAlertPreference() }
        set { preferences[kind] = newValue }
    }
}

public struct QuotaNoticeLine: Sendable {
    public let kind: QuotaAlertKind
    public let text: String

    public init(kind: QuotaAlertKind, text: String) {
        self.kind = kind
        self.text = text
    }
}

extension NotificationRouter {
    public static let quotaCategory = "com.molodykhvitalii.AgentBar.quota"

    public func deliverQuota(_ lines: [QuotaNoticeLine], provider: Provider) async {
        guard settings.isEnabled, authorization.allowsDelivery, !lines.isEmpty,
            !settings.quietHours.contains(clock.wallTime, calendar: calendar),
            settings.focusSuppression.suppresses(
                bundleIdentifier: frontmost.frontmostBundleIdentifier()) == nil
        else { return }
        if case .failed(let reason) = await postQuota(lines, provider: provider) {
            Self.logger.error("quota notice not delivered: \(reason, privacy: .public)")
        }
    }

    public func testQuota(_ kind: QuotaAlertKind, provider: Provider) async -> TestOutcome {
        guard settings.isEnabled else { return .notificationsOff }
        guard authorization.allowsDelivery else { return .notAuthorised }
        let text = String(localized: "Test notification from AgentBar")
        return await postQuota([QuotaNoticeLine(kind: kind, text: text)], provider: provider)
    }

    private func postQuota(_ lines: [QuotaNoticeLine], provider: Provider) async -> TestOutcome {
        let eligible = lines.filter { settings.quota[$0.kind].isEnabled }
        guard
            let kind = QuotaAlertKind.allCases.first(where: { kind in
                eligible.contains { $0.kind == kind }
            })
        else { return .everyEventDisabled }
        let title = String(localized: "\(provider.displayName) quota")
        let thread = "\(Self.quotaCategory).\(provider.rawValue)"
        let notice = PreparedNotification(
            // Reusing a delivered request ID can silently replace its history entry on macOS.
            identifier: UUID().uuidString, threadIdentifier: thread,
            categoryIdentifier: Self.quotaCategory,
            title: title, titleWithoutBadge: title, subtitle: "",
            body: eligible.map(\.text).joined(separator: "\n"),
            sound: resolvedSound(settings.quota[kind].sound), isTimeSensitive: false,
            attachment: nil)
        if let reason = await presenter.post(notice) { return .failed(reason: reason) }
        return .sent(count: 1)
    }
}
