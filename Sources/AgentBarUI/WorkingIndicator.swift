import AppKit
import QuartzCore
import SwiftUI

/// The compositor advances the arc independently of SwiftUI layout and the panel clock.
struct WorkingIndicator: NSViewRepresentable {
    let running: Bool

    @Environment(\.accessibilityPreferences) private var accessibility
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> RingView { RingView(frame: .zero) }

    func updateNSView(_ view: RingView, context: Context) {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        appearance?.performAsCurrentDrawingAppearance {
            view.setColors(
                track: accessibility.panelLine.nsColor.cgColor,
                arc: ColorToken.panelWorking.nsColor.cgColor)
        }
        view.setRunning(running)
    }

    static func dismantleNSView(_ view: RingView, coordinator: Void) {
        view.setRunning(false)
    }

    final class RingView: NSView {
        private let track = CAShapeLayer()
        private let arc = CAShapeLayer()
        private static let animationKey = "workingRotation"

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            let circle = CGPath(
                ellipseIn: CGRect(x: 0.75, y: 0.75, width: 8.5, height: 8.5), transform: nil)
            for stroke in [track, arc] {
                stroke.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
                stroke.fillColor = nil
                stroke.path = circle
                stroke.lineWidth = 1.5
                layer?.addSublayer(stroke)
            }
            arc.strokeEnd = 0.25
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            if let scale = window?.backingScaleFactor {
                track.contentsScale = scale
                arc.contentsScale = scale
            }
        }

        func setColors(track trackColor: CGColor, arc arcColor: CGColor) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.strokeColor = trackColor
            arc.strokeColor = arcColor
            CATransaction.commit()
        }

        func setRunning(_ running: Bool) {
            guard running != (arc.animation(forKey: Self.animationKey) != nil) else { return }
            guard running else {
                arc.removeAnimation(forKey: Self.animationKey)
                return
            }
            let rotation = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            let steps = (0...8).map { Double($0) / 8 }
            rotation.values = steps.map { $0 * 2 * Double.pi }
            rotation.keyTimes = steps.map { NSNumber(value: $0) }
            rotation.duration = 1
            rotation.calculationMode = .discrete
            rotation.repeatCount = .infinity
            arc.add(rotation, forKey: Self.animationKey)
        }
    }
}
