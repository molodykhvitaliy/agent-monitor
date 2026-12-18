import AgentBarCore
import SwiftUI

/// Subscription limits, **grouped under the service each one belongs to**:
/// whatever windows a provider reported, then the permanent Claude Code note.
///
/// > **Why the provider is named.** The section used to render a bare `Weekly`
/// > with a bar under it and nothing saying whose week it was. With two
/// > providers installed that is a question the panel refused to answer, and
/// > the answer matters most in the case the section exists for — a bar close
/// > to full tells you nothing if you do not know which subscription is nearly
/// > spent. Every group is headed by its provider's badge and name, and the
/// > Claude Code group says plainly that no limits are available there.
///
/// The Claude Code group never disappears, so the section is never absent —
/// which is why *All quiet* still has one.
public struct LimitsSectionView: View {
    private let report: UsageReport?
    private let now: Date

    @Environment(\.accessibilityPreferences) private var accessibility
    @State private var showsExplanation = false

    /// Codex first, because it is the half with numbers in it; the Claude Code
    /// group is a note about the section rather than its headline, and a note
    /// belongs at the bottom. A presentation order, deliberately not
    /// `Provider.allCases` — that one is declaration order, which puts Claude
    /// Code first for reasons that have nothing to do with this section.
    static let providerOrder: [Provider] = [.codex, .claudeCode]

    public init(report: UsageReport?, now: Date = Date()) {
        self.report = report
        self.now = now
    }

    /// One entry per provider with windows or status to show. The Claude Code
    /// caveat is always present.
    static func groups(from windows: [UsageWindow], reporting: Provider? = nil) -> [LimitsGroup] {
        providerOrder.compactMap { provider in
            let reported = windows.filter { $0.provider == provider }
            guard !reported.isEmpty || provider == reporting || provider == .claudeCode
            else { return nil }
            return LimitsGroup(provider: provider, windows: reported)
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("Limits").font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if let status = report?.statusText {
                    Text(status)
                        .font(DesignTokens.Text.caption)
                        .foregroundStyle(accessibility.panelSecondary.color)
                        .multilineTextAlignment(.trailing)
                }
            }

            ForEach(
                Self.groups(from: report?.windows ?? [], reporting: report?.provider),
                id: \.provider
            ) { group in
                if group.provider != .claudeCode || !group.windows.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(group.provider.displayName)
                            .font(.system(size: 12, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        ForEach(Array(group.windows.enumerated()), id: \.offset) { _, window in
                            UsageWindowRow(window: window, now: now)
                        }
                    }
                }
                if group.provider == .claudeCode { claudeCodeCaveat }
            }
        }
        .foregroundStyle(ColorToken.panelInk.color)
        .padding(.horizontal, DesignTokens.Limits.sidePadding)
        .padding(.bottom, DesignTokens.Limits.bottomPadding)
    }

    private var claudeCodeCaveat: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                showsExplanation.toggle()
            } label: {
                HStack(spacing: 5) {
                    Text("Claude Code · Limits not supported")
                    Image(systemName: "info.circle")
                }
                .frame(minHeight: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Claude Code limits not supported")
            .accessibilityValue(showsExplanation ? "Expanded" : "Collapsed")
            if showsExplanation {
                Text("Claude Code provides no supported way to read remaining usage.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(DesignTokens.Text.caption)
        .foregroundStyle(accessibility.panelSecondary.color)
    }
}

struct LimitsGroup: Equatable {
    let provider: Provider
    let windows: [UsageWindow]
}

/// One usage window. Every field degrades by omission, never by a placeholder.
struct UsageWindowRow: View {
    let window: UsageWindow
    let now: Date

    @Environment(\.accessibilityPreferences) private var accessibility

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Limits.barSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(window.displayName).fontWeight(.semibold)
                if let reset = window.resetPhrase(now: now) {
                    Text(reset.capitalisedFirst).foregroundStyle(accessibility.panelSecondary.color)
                }
                Spacer(minLength: 0)
                if let percent = window.usedPercent {
                    Text("\(percent)% used").monospacedDigit()
                }
            }
            .font(DesignTokens.Text.caption)
            .frame(minHeight: 16)
            if let fraction = window.fractionUsed, fraction.isFinite {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(ColorToken.panelTrack.color)
                        Capsule()
                            .fill(
                                (accessibility.increaseContrast ? ColorToken.panelInk : .panelMeter)
                                    .color
                            )
                            .frame(width: proxy.size.width * max(0, min(1, fraction)))
                    }
                }
                .frame(height: DesignTokens.Limits.barHeight)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
