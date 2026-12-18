import AgentBarCore
import SwiftUI
import Testing

@testable import AgentBarUI

@MainActor
extension RenderProof {
    @Test("The panel with local accessibility overrides")
    func renderAccessibilityPanel() async throws {
        let services = StubServices()
        services.storedStatuses = [
            UIFixture.status(.codex, .connected), UIFixture.status(.claudeCode, .connected),
        ]
        services.storedSnapshot = UIFixture.snapshot([
            UIFixture.session(
                "waiting", provider: .codex, project: "/examples/AgentBar",
                state: .waitingInput(question: "Which option should we use?")),
            UIFixture.session(
                "working", project: "/examples/AgentBar", state: .working,
                tool: ToolRef(name: "Edit", invocation: "Editing PanelView.swift"),
                subagents: 2, timeInState: .seconds(134)),
        ])
        let now = Date(timeIntervalSince1970: 1_796_888_400)
        services.storedUsageTime = now
        services.storedWindows = [
            UsageWindow(
                provider: .codex, name: "5 hours", fractionUsed: 0.28,
                resetsAt: now.addingTimeInterval(7800)),
            UsageWindow(
                provider: .codex, name: "Weekly", fractionUsed: 0.42,
                resetsAt: now.addingTimeInterval(201_600)),
        ]
        services.caffeineIndicator = CaffeineIndicator(
            setting: .whileWorking, isHolding: true, workingSessionCount: 1)
        let model = PanelModel(services: services)
        await model.refreshIntegrations()
        await model.refreshSnapshot()
        await model.refreshUsage(at: now)
        for (name, reduceTransparency, increaseContrast, reduceMotion) in [
            ("ordinary", false, false, false), ("opaque", true, false, false),
            ("contrast", false, true, false), ("still", false, false, true),
            ("accessible", true, true, true),
        ] {
            let preferences = AccessibilityPreferences(
                reduceTransparency: reduceTransparency, increaseContrast: increaseContrast,
                reduceMotion: reduceMotion)
            for dark in [false, true] {
                let image = try #require(
                    RenderOutput.snapshot(
                        PanelView(model: model, onSettings: {}, onQuit: {})
                            .environment(\.accessibilityPreferences, preferences),
                        dark: dark))
                try RenderOutput.write(
                    image,
                    to: "panel-\(name)-\(dark ? "dark" : "light")")
            }
        }
    }
}
