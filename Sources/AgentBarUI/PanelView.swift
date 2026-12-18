import AgentBarCore
import AppKit
import SwiftUI

/// The panel: project groups, then Limits, then the footer.
///
/// The onboarding card **replaces** the project groups; it does not sit above
/// them. The Limits section and the footer are always present, because the
/// Claude Code caveat row is permanent and the footer is how a degraded install
/// is reported at all.
public struct PanelView: View {
    @Bindable private var model: PanelModel
    private let onQuit: () -> Void
    private let onSettings: () -> Void
    private let onContentHeightChange: (CGFloat) -> Void

    @Environment(\.accessibilityPreferences) private var accessibility
    @FocusState private var focused: SessionID?
    public init(
        model: PanelModel,
        onSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void,
        onContentHeightChange: @escaping (CGFloat) -> Void = { _ in }
    ) {
        self.model = model
        self.onSettings = onSettings
        self.onQuit = onQuit
        self.onContentHeightChange = onContentHeightChange
    }

    public var body: some View {
        VStack(spacing: 0) {
            PanelHeaderView(snapshot: model.snapshot)
            content
            Rectangle()
                .fill(accessibility.panelLine.color)
                .frame(height: accessibility.hairlineWidth)
            LimitsSectionView(report: model.usage, now: model.usageDisplayTime)
                .padding(.top, DesignTokens.Limits.labelMargin)
            FooterView(
                status: model.footer,
                caffeine: model.caffeine,
                showsCard: model.showsIntegrationCard,
                canToggleCard: model.canToggleIntegrationCard,
                onStatus: { model.showsIntegrationCard.toggle() },
                onCaffeine: model.toggleCaffeine,
                onSettings: onSettings,
                onQuit: onQuit)
        }
        .frame(width: DesignTokens.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) {
            // Filter sub-point layout noise before the native frame is ceiled.
            ($0.size.height * 64).rounded() / 64
        } action: { height in
            onContentHeightChange(height)
        }
        .background(ColorToken.panelSurface.color)
        .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 17, style: .continuous)
                .strokeBorder(accessibility.panelLine.color, lineWidth: accessibility.hairlineWidth)
        }
        // Keyed on which sessions exist, not on the whole snapshot: the
        // snapshot changes every second because the durations do, and animating
        // a ticking number is noise. Rows appearing and leaving is the only
        // change worth a transition.
        .animation(
            model.isOnScreen ? accessibility.rowAnimation : nil,
            value: model.snapshot.sessions.map(\.id)
        )
        // Other hosted surfaces share the same visibility boundary.
        .environment(\.surfaceIsOnScreen, model.isOnScreen)
    }

    @ViewBuilder private var content: some View {
        switch model.content {
        case .sessions:
            sessionList
        case .onboarding:
            IntegrationCardView(
                integrations: model.integrations,
                busy: model.busy,
                resultLine: model.resultLine(for:),
                action: { action, provider in
                    Task { await model.perform(action, for: provider) }
                })
        case .allQuiet:
            EmptyStateView()
        }
    }

    /// Keep row navigation in the scrollable region. Footer controls remain outside it.
    private var sessionList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let groups = Array(model.snapshot.projects.enumerated())
                    ForEach(groups, id: \.element.id) { index, group in
                        if index > 0 {
                            Rectangle()
                                .fill(accessibility.panelLine.color)
                                .frame(height: accessibility.hairlineWidth)
                        }
                        ProjectGroupView(
                            group: group, labels: model.labels, focus: $focused, action: open,
                            move: moveFocus)
                    }
                }
            }
            .onChange(of: focused) { _, selected in
                if let selected { proxy.scrollTo(selected) }
            }
        }
        .frame(maxHeight: DesignTokens.listMaximumHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Arrow keys move between rows. They only arrive at all when the panel was
    /// opened as key window — see `PanelController`.
    private func moveFocus(_ direction: MoveCommandDirection) {
        let ordered = model.snapshot.sessions.map(\.id)
        guard !ordered.isEmpty else { return }
        guard let current = focused, let index = ordered.firstIndex(of: current) else {
            focused = direction == .up ? ordered.last : ordered.first
            return
        }
        switch direction {
        case .up: focused = ordered[max(0, index - 1)]
        case .down: focused = ordered[min(ordered.count - 1, index + 1)]
        default: break
        }
    }

    /// `NSWorkspace.open` on a directory opens whatever application is
    /// registered for it — Finder, unless the user has changed that. The copy
    /// says exactly this rather than promising an editor AgentBar cannot
    /// identify without a setting that does not exist yet.
    private func open(_ session: Session) {
        NSWorkspace.shared.open(session.project.root)
    }
}

/// The resting state, and it must feel calm rather than broken.
public struct EmptyStateView: View {
    @Environment(\.accessibilityPreferences) private var accessibility
    public init() {}

    public var body: some View {
        VStack(spacing: 4) {
            PanelStatusGlyph(state: .idle, size: 25)
                .foregroundStyle(accessibility.panelSecondary.color)
            Text("All quiet")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ColorToken.panelInk.color)
            Text("No sessions are running")
                .font(.system(size: 12))
                .foregroundStyle(accessibility.panelSecondary.color)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .accessibilityElement(children: .combine)
    }
}
