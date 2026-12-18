import AgentBarCore
import AppKit

/// The two clocks that keep the status item and the panel honest.
///
/// A file of its own for the same reason the first-run flow got one: this is the
/// part of `MenuBarController` that runs forever, and it reads very differently
/// from the parts that respond to a click. The rules it implements are stated on
/// the type itself — push carries every state move, the timers cover only what
/// time alone changes, and the open clock sweeps as well as reads, because the
/// closed one does not run while the panel is up.
extension MenuBarController {

    func scheduleTimer(open: Bool) {
        timer?.invalidate()
        timer = nil
        guard isRunning else { return }
        let interval = open ? Self.openInterval : Self.closedInterval
        // Constructed and added by hand rather than `scheduledTimer`, which
        // would install it in `.default` as well: the panel's own tracking loop
        // must not stop the clock while the user drags across a row, and
        // `.common` is the mode that survives it.
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.startTick(open: open) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func startTick(open: Bool) {
        guard isRunning, !tickRunning else { return }
        tickRunning = true
        Task {
            defer { tickRunning = false }
            await tick(open: open)
        }
    }

    func tick(open: Bool) async {
        if open {
            guard model.isOnScreen, panel?.isOnScreen == true else {
                // The panel can disappear without a dismissal callback.
                model.isOnScreen = false
                scheduleTimer(open: false)
                await model.sweepAndRefresh()
                statusItem?.update(from: model.snapshot)
                return
            }
            // **Sweeping, not only reading.** The open clock used to re-read the
            // store and leave the retiring to the closed clock, which does not
            // run while the panel is up — so a session the watchdog had given up
            // on stayed on the list, reading `Unknown`, for as long as somebody
            // left the panel open. `unknown` is derived on every read, so the
            // row was always *labelled* correctly; what never happened was it
            // leaving. A sweep is a walk over the live records and an actor hop,
            // which is affordable at this cadence precisely because
            // [ADR-0012](../../docs/adr/ADR-0012-a-finished-session-is-retired-not-doubted.md)
            // keeps that list short.
            await model.sweepAndRefresh()
            guard isRunning, model.isOnScreen else {
                statusItem?.update(from: model.snapshot)
                return
            }
            await model.refreshUsage()
            // Content height reports its own changes. A ticking duration needs
            // only an anchor check, not another fitting-size/layout pass.
            if let button = statusItem?.button {
                panel?.reposition(under: button, remeasure: false)
            }
        } else {
            // Nothing else retires a session whose agent died — and the power
            // assertion in step 08 depends on that happening.
            await model.sweepAndRefresh()
        }
        statusItem?.update(from: model.snapshot)
    }

    /// The Mac came back from sleep.
    ///
    /// > **A sweep, not a read, and a third signal alongside the two clocks
    /// > above.** `ContinuousClock` counts through system sleep, so the
    /// > watchdog's verdict on every session is already correct the instant the
    /// > machine wakes — what has not happened is anybody asking. Push carries
    /// > state moves and a sleeping Mac received none, so without this the panel
    /// > and the status item show the state from before the lid closed until the
    /// > forty-five-second closed clock next fires. Sweeping is what retires
    /// > those rows rather than merely relabelling them.
    public func systemDidWake() {
        Task {
            await model.sweepAndRefresh()
            statusItem?.update(from: model.snapshot)
            if let button = statusItem?.button { panel?.reposition(under: button) }
        }
    }
    func observeSurfaceVisibility() {
        let centre = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [
            (NSWorkspace.screensDidSleepNotification, true),
            (NSWorkspace.screensDidWakeNotification, false),
        ] {
            surfaceObservers.append(
                centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.screensAreAsleep = asleep
                        self?.surfaceVisibilityDidChange()
                    }
                })
        }
        surfaceObservers.append(
            centre.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.surfaceVisibilityDidChange() }
            })
    }

    /// Only visual work follows visibility; the watchdog keeps its closed clock.
    func surfaceVisibilityDidChange() {
        guard isRunning else { return }
        let visible = !screensAreAsleep && panel?.isOnScreen == true
        guard model.isOnScreen != visible else { return }
        model.isOnScreen = visible
        scheduleTimer(open: visible)
        if visible {
            if let button = statusItem?.button { panel?.reposition(under: button) }
            startTick(open: true)
        }
    }

}
