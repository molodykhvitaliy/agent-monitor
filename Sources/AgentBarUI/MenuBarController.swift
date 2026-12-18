import AgentBarCore
import AppKit
import SwiftUI

/// Assembles the menu-bar presence: the status item, the panel, and the two
/// clocks that keep them honest.
///
/// **Liveness is driven, and mostly by push.** `StoreSnapshot` is an immutable
/// reading and the store owns no timer, so nothing re-reads it by itself. The
/// three signals, in order of how much they matter:
///
/// | Signal | Carries | Latency |
/// |---|---|---|
/// | Push, from the ingest boundary | every state move an event caused | immediate |
/// | Timer, panel open, 1 s | `sweep()`, then the durations ticking | 1 s |
/// | Timer, panel closed, 45 s | `sweep()`, then a reading | up to a minute |
///
/// Push is not an optimisation: without it a waiting agent — the one signal the
/// product exists for — would sit unannounced behind the closed-panel poll. The
/// timers cover only what time alone changes, and `unknown` is not among them
/// because it is derived on every read.
@MainActor
public final class MenuBarController {
    /// While the panel is open, so its durations tick.
    static let openInterval: TimeInterval = 1
    /// While it is closed. The watchdog's tightest allowance is fifteen
    /// *minutes*, so this is ample once push exists.
    static let closedInterval: TimeInterval = 45
    /// A burst of pushes — a busy turn moves a session several times a second —
    /// collapses into one reading.
    static let pushCoalescingInterval: Duration = .milliseconds(150)

    /// How often the first-run flow re-reads the install reports while an
    /// install step is on screen.
    ///
    /// A user who runs the installer in a terminal, or answers Codex's own trust
    /// prompt, has to see the step flip without pressing anything here — and
    /// nothing pushes an install report, because it is a file on disk. Three
    /// seconds is fast enough to feel live on a surface measured in a minute,
    /// and it runs **only** while that surface is up.
    static let onboardingWatchInterval: Duration = .seconds(3)

    /// What a click on the status item means.
    enum Activation: Sendable, Hashable {
        /// An open is in flight. The click abandons it.
        case cancelOpen
        /// The first-run flow is hanging from this button.
        case dismissOnboarding
        case closePanel
        case openPanel
    }

    /// The whole of the click's decision, as a function of what is on screen.
    ///
    /// > **The onboarding case is not a nicety.** A click on the status item is
    /// > exempt from the panel's dismissal monitor — that exemption is what
    /// > makes the item a toggle at all — so without a rule here the click falls
    /// > through to the panel and opens it *on top of* the first-run flow, two
    /// > surfaces anchored to the same point. Clicking the item while the flow
    /// > is up means "close this", exactly as it does with a menu open.
    ///
    /// A pure decision on the type so it can be tested — `MenuBarController`
    /// itself needs a real status bar, and no test builds one.
    static func activation(
        isOpening: Bool, onboardingIsVisible: Bool, panelIsVisible: Bool
    ) -> Activation {
        if isOpening { return .cancelOpen }
        if onboardingIsVisible { return .dismissOnboarding }
        return panelIsVisible ? .closePanel : .openPanel
    }

    /// Reached by `MenuBarController+Clock`.
    let model: PanelModel
    /// Reached by `MenuBarController+Onboarding`.
    private(set) var onboarding: OnboardingModel
    private let settingsWindow: SettingsWindowController
    /// Reached by `MenuBarController+Onboarding`.
    private(set) var statusItem: StatusItemController?
    /// Reached by `MenuBarController+Clock`.
    var panel: PanelController?
    /// The first-run flow's own panel, built only if the flow is going to run.
    /// Reached by `MenuBarController+Onboarding`.
    var onboardingPanel: PanelController?
    /// Polls the install reports while the flow is showing, and only then.
    /// Reached by `MenuBarController+Onboarding`.
    var onboardingWatch: Task<Void, Never>?
    /// The second measurement of a step, taken once its transition has settled.
    /// See `repositionOnboarding`.
    var onboardingRemeasure: Task<Void, Never>?
    /// Reached by `MenuBarController+Clock`.
    var timer: Timer?
    /// Reached by `MenuBarController+Clock`.
    var pushPending = false
    private var screenObserver: NSObjectProtocol?
    var surfaceObservers: [NSObjectProtocol] = []
    var screensAreAsleep = false
    var tickRunning = false
    var isRunning = false
    /// The cancellable open between the click and the first fresh snapshot.
    /// A second click abandons it; stop cancels it before releasing the panel,
    /// so a late read cannot show a window or restart a clock after teardown.
    private var openTask: Task<Void, Never>?
    /// Two seams rather than one: the panel and the settings window need
    /// different things from the assembly.
    public init(
        services: any PanelServices,
        settings: any SettingsServices,
        onboardingState: OnboardingState = OnboardingState()
    ) {
        model = PanelModel(services: services)
        onboarding = OnboardingModel(
            panel: services, settings: settings, state: onboardingState)
        self.onboardingState = onboardingState
        settingsWindow = SettingsWindowController(model: SettingsModel(services: settings))
    }

    /// Reached by `MenuBarController+Onboarding`.
    private(set) var onboardingState: OnboardingState

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        let statusItem = StatusItemController { [weak self] button, takingKeyFocus in
            self?.toggle(from: button, takingKeyFocus: takingKeyFocus)
        }
        self.statusItem = statusItem

        panel = PanelController(
            content: PanelView(
                model: model,
                onSettings: { [weak self] in self?.showSettings() },
                onQuit: { NSApp.terminate(nil) },
                onContentHeightChange: { [weak self] height in
                    self?.panel?.contentHeightDidChange(height)
                }
            )
            .environment(\.accessibilityPreferences, AccessibilityPreferences.shared),
            onDismiss: { [weak self] in
                self?.statusItem?.setHighlighted(false)
                self?.model.isOnScreen = false
                self?.scheduleTimer(open: false)
            },
            onVisibilityChange: { [weak self] in self?.surfaceVisibilityDidChange() })

        // The menu bar can move to another display while the panel is open.
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let button = self.statusItem?.button else { return }
                self.panel?.reposition(under: button)
                self.surfaceVisibilityDidChange()
            }
        }

        observeSurfaceVisibility()

        scheduleTimer(open: false)
        Task { await refresh(includingIntegrations: true) }
        // Last, and deliberately: the flow anchors to the status item, so the
        // item has to exist, and it reads install reports, so the panel's own
        // first read is already in flight beside it.
        if OnboardingModel.shouldRun(onboardingState) { showOnboarding() }
    }

    public func stop() {
        // Hiding emits an occlusion callback; it must not restart a clock.
        isRunning = false
        // Before anything else: an open in flight would otherwise resume after
        // teardown, show a panel this method has already released, and re-arm
        // the timer it just invalidated.
        openTask?.cancel()
        openTask = nil
        onboardingWatch?.cancel()
        onboardingWatch = nil
        onboardingRemeasure?.cancel()
        onboardingRemeasure = nil
        onboardingPanel?.hide()
        onboardingPanel = nil
        // **Deliberately no `onboarding.finish()` here.** Every other exit —
        // completing it, the Settings link, clicking away, Escape — writes the
        // flag, because each of those is the user answering the flow. Quit is
        // not an answer to it: an app that was quit halfway through its first
        // run has not been introduced, and the next launch owes it one more
        // showing. This is the one path where "shown once" means "shown once
        // properly".

        timer?.invalidate()
        timer = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        let centre = NSWorkspace.shared.notificationCenter
        for observer in surfaceObservers { centre.removeObserver(observer) }
        surfaceObservers.removeAll()
        panel?.hide()
        model.isOnScreen = false
        panel = nil
        settingsWindow.close()
        statusItem?.remove()
        statusItem = nil
    }

    /// Opens the panel as key window — the seam obligation 7 asks for.
    ///
    /// No **hotkey** calls it: registering a system-wide key combination on the
    /// user's behalf is not a decision to bury in a design document, and the
    /// settings screen that should configure one is deferred. What exists is the
    /// capability, so a hotkey lands as a call site rather than as a redesign.
    /// `revealPanel()` below already uses it for a clicked notification.
    public func openTakingKeyFocus() {
        guard let button = statusItem?.button, panel?.isVisible == false else { return }
        toggle(from: button, takingKeyFocus: true)
    }

    /// The push leg's landing point. Called from the ingest boundary for every
    /// state move an event caused.
    ///
    /// Reads the store rather than trusting the changes themselves: a
    /// `StateChange` describes one session and the status item is about all of
    /// them, so the only correct answer is a fresh reading.
    public func stateDidChange(_ changes: [StateChange]) {
        guard !changes.isEmpty, !pushPending else { return }
        pushPending = true
        Task {
            try? await Task.sleep(for: Self.pushCoalescingInterval)
            pushPending = false
            await refresh(includingIntegrations: false)
            // A pushed change can add or remove a row while the panel is open.
            if let button = statusItem?.button { panel?.reposition(under: button) }
        }
    }

    /// Called after the endpoint binds, which is one of the two moments at
    /// which every install report can have changed.
    public func endpointDidChange() {
        Task { await refresh(includingIntegrations: true) }
    }

    // MARK: - Opening

    func toggle(from button: NSStatusBarButton, takingKeyFocus: Bool) {
        guard let panel else { return }
        switch Self.activation(
            isOpening: openTask != nil,
            onboardingIsVisible: onboardingPanel?.isVisible == true,
            panelIsVisible: panel.isVisible)
        {
        case .cancelOpen:
            // An open is already in flight. Abandon it rather than queue a
            // second one, and rather than drop the click on the floor.
            openTask?.cancel()
            openTask = nil
            return
        case .dismissOnboarding:
            endOnboarding()
            return
        case .closePanel:
            panel.hide()
            statusItem?.setHighlighted(false)
            model.isOnScreen = false
            scheduleTimer(open: false)
            return
        case .openPanel:
            break
        }
        // The card is opened by pressing the footer status, never by opening the
        // panel: a user with sessions running does not need to be told to
        // install anything.
        model.showsIntegrationCard = false
        openTask = Task {
            // Read *before* showing. The panel's height comes from the list, so
            // a first frame drawn from a stale snapshot would resize under the
            // pointer — and this costs one actor hop. Only this one: the limits
            // request that used to sit here waits on `QuotaService`, whose actor
            // does synchronous filesystem work looking for `codex`, and nothing
            // that can stall belongs between a click and the panel appearing.
            await model.refreshSnapshot()
            guard !Task.isCancelled else {
                self.openTask = nil
                return
            }
            panel.show(from: button, takingKeyFocus: takingKeyFocus)
            statusItem?.setHighlighted(panel.isVisible)
            openTask = nil
            surfaceVisibilityDidChange()
            statusItem?.update(from: model.snapshot)
            // Now that the panel is up: the reading takes a second or two to
            // land, and asking at the moment of opening is what makes it arrive
            // while the panel is still on screen rather than after it closes.
            await model.usagePanelOpened()
            // Reports touch the disk, so they follow the panel rather than
            // delaying it. They are re-read here and never on a timer: the drift
            // they find only resurfaces if something asks.
            await model.refreshIntegrations()
            panel.reposition(under: button)
        }
    }

    func refresh(includingIntegrations: Bool) async {
        if includingIntegrations { await model.refreshIntegrations() }
        await model.refreshSnapshot()
        statusItem?.update(from: model.snapshot)
    }

    // MARK: - Settings

    /// Opens the settings window, which is what the footer gear was reserved
    /// for. The panel closes first: it is a transient surface and would be
    /// dismissed by the window taking focus anyway, so doing it deliberately
    /// avoids a frame of both being on screen.
    public func showSettings(section: SettingsSection? = nil) {
        panel?.hide()
        statusItem?.setHighlighted(false)
        model.isOnScreen = false
        scheduleTimer(open: false)
        settingsWindow.show(section: section)
    }

    /// Opens the panel because the user clicked a notification.
    ///
    /// Taking key focus, and activating: clicking a banner is an explicit
    /// request to look at AgentBar. Without `NSApp.activate` a
    /// `.nonactivatingPanel` opened from an inactive accessory app can fail to
    /// become key — and `windowDidResignKey` would then close it again
    /// immediately, which reads as the click having done nothing.
    public func revealPanel() {
        NSApp.activate()
        // Unlike a click on the status item, this one is an explicit request for
        // the panel, so the flow gets out of the way rather than swallowing it.
        if onboardingPanel?.isVisible == true { endOnboarding() }
        openTakingKeyFocus()
    }
}
