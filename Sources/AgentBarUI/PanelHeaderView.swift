import AgentBarCore
import SwiftUI

struct PanelHeaderView: View {
    private let state: SessionStateKind?
    private let summary: PanelHeaderSummary?
    private let sessionCount: Int
    private let workingCount: Int

    @Environment(\.accessibilityPreferences) private var accessibility
    @Environment(\.surfaceIsOnScreen) private var isOnScreen

    init(snapshot: StoreSnapshot) {
        state = snapshot.mostUrgentState
        summary = PanelHeaderSummary.summarise(snapshot)
        sessionCount = snapshot.sessions.count
        workingCount = snapshot.sessions.count { $0.state.kind == .working }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: DesignTokens.Header.glyphGap) {
                PanelStatusGlyph(state: state ?? .idle, size: DesignTokens.Header.glyphSize)
                    .foregroundStyle(ColorToken.panelInk.color)
                Text(verbatim: "AgentBar")
                    .font(.system(size: 18, weight: .semibold))
                Spacer()
                if sessionCount > 0 {
                    Text(sessionCount == 1 ? "1 session" : "\(sessionCount) sessions")
                        .font(DesignTokens.Text.caption)
                        .foregroundStyle(accessibility.panelSecondary.color)
                }
            }
            .frame(minHeight: 22)
            if let state {
                HStack(spacing: 12) {
                    if state != .working {
                        let ink = state.panelAccent
                        HStack(spacing: 6) {
                            StateShapeView(
                                kind: state, size: StateShapeView.rowSize(for: state),
                                color: ink.color)
                            Text(
                                summary?.text
                                    ?? (state == .unknown ? "Stopped reporting" : state.label))
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ink.color)
                    }
                    if workingCount > 0 {
                        HStack(spacing: 6) {
                            WorkingIndicator(running: isOnScreen && !accessibility.reduceMotion)
                                .frame(width: 10, height: 10)
                                .accessibilityHidden(true)
                            Text(state == .working ? "Working" : "\(workingCount) working")
                                .font(.system(size: 12))
                        }
                        .foregroundStyle(accessibility.panelSecondary.color)
                    }
                }
                .frame(minHeight: 17)
            }
        }
        .foregroundStyle(ColorToken.panelInk.color)
        .padding(.horizontal, DesignTokens.Header.sidePadding)
        .padding(.top, DesignTokens.Header.topPadding)
        .padding(.bottom, DesignTokens.Header.bottomPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(accessibility.panelLine.color).frame(
                height: accessibility.hairlineWidth)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The panel and status item share a single cached monochrome state mark.
struct PanelStatusGlyph: View {
    let state: SessionStateKind
    let size: CGFloat

    var body: some View {
        Image(nsImage: StatusItemGlyph.image(for: state))
            .renderingMode(.template)
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
