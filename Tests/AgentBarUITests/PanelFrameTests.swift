import AppKit
import SwiftUI
import Testing

@testable import AgentBarUI

@MainActor
@Suite("Stable native panel frames")
struct PanelFrameTests {
    private final class HeightReading {
        var value: CGFloat = 0
    }

    @Test("Changed quota cardinality reports intrinsic height without a clock remeasure")
    func contentHeightIgnoresAllocatedWindowHeight() async throws {
        let services = StubServices()
        services.storedStatuses = [UIFixture.status(.codex, .connected)]
        let model = PanelModel(services: services)
        await model.refreshIntegrations()
        let measured = HeightReading()
        let hosting = NSHostingView(
            rootView: PanelView(
                model: model, onSettings: {}, onQuit: {},
                onContentHeightChange: { measured.value = $0 }))
        hosting.sizingOptions = [.intrinsicContentSize]
        let original = hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: original)
        hosting.layoutSubtreeIfNeeded()

        services.storedWindows = [
            UsageWindow(provider: .codex, name: "Weekly", fractionUsed: 0.4, resetsAt: nil),
            UsageWindow(provider: .codex, name: "Hourly", fractionUsed: 0.2, resetsAt: nil),
        ]
        await model.refreshUsage()
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(25))
            hosting.layoutSubtreeIfNeeded()
            if measured.value > original.height { break }
        }
        let reported = measured.value
        let intrinsic = hosting.fittingSize.height
        #expect(reported > original.height)
        #expect(intrinsic > original.height)
        #expect(abs(reported - intrinsic) < 1)
        #expect(hosting.frame.height == original.height)
    }

    @Test("A fractional fitting size reaches a native fixed point")
    func nativeFrameDoesNotDrift() {
        let panel = AgentBarPanel(
            contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: false)
        defer { panel.close() }
        let target = PanelController.stableFrame(
            origin: NSPoint(x: 809, y: 513), size: NSSize(width: 380, height: 435.5))
        panel.setFrame(target, display: false)
        #expect(panel.frame == target)
        #expect(target.height >= 435.5)
        #expect(PanelController.stableFrame(origin: target.origin, size: target.size) == target)
    }

    @Test("Sub-point origin changes do not cause redundant native frame writes")
    func nearbyMeasurementsHaveOneFrame() {
        let first = PanelController.stableFrame(
            origin: NSPoint(x: 809.01, y: 513.01), size: NSSize(width: 380, height: 435.5))
        let next = PanelController.stableFrame(
            origin: NSPoint(x: 809.02, y: 513.02), size: NSSize(width: 380, height: 435.5))
        #expect(first == next)
    }
}
