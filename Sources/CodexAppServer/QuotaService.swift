import AgentBarCore
import Foundation
import os

/// Owns the schedule, child lifetime and most recent Codex quota readings.
public actor QuotaService {
    private static let logger = Logger(
        subsystem: "com.molodykhvitalii.AgentBar", category: "quota")

    public typealias TransportFactory = @Sendable (URL) -> any AppServerTransport

    private struct Source: Equatable {
        let executable: CodexExecutable
        let version: CodexVersion
    }

    private let settings: QuotaSettings
    private let clientVersion: String
    private let clock: any TimeSource
    private let budget: Duration
    private let locate: @Sendable () -> CodexExecutable?
    private let makeTransport: TransportFactory
    private let observe: @Sendable (QuotaObservation) -> Void

    private var schedule: QuotaSchedule
    private var running = false
    private var runID: UInt64 = 0
    private var timer: Task<Void, Never>?
    private(set) var timerDeadline: MonotonicInstant?
    private var active: Task<Void, Never>?
    private var lastSource: Source?
    private var lastResponse: QuotaReading?
    private var lastAvailable: QuotaReading?
    private var status: QuotaSnapshot.Status = .unavailable

    /// The observation handler runs once per usable response on this actor.
    /// Consumers should return promptly and retain only their bounded state.
    public init(
        settings: QuotaSettings = QuotaSettings.load(),
        clientVersion: String,
        clock: any TimeSource = SystemTimeSource(),
        budget: Duration = AppServerExchange.defaultBudget,
        locate: @escaping @Sendable () -> CodexExecutable? = { CodexExecutable.locate() },
        transport: @escaping TransportFactory = { CodexProcessTransport(executable: $0) },
        onObservation: @escaping @Sendable (QuotaObservation) -> Void = { _ in }
    ) {
        self.settings = settings
        self.clientVersion = clientVersion
        self.clock = clock
        self.budget = budget
        self.locate = locate
        makeTransport = transport
        observe = onObservation
        schedule = QuotaSchedule(interval: settings.interval)
    }

    /// A cached read can update the panel, including when it crosses the age
    /// limit. Only a new response can reach the observation handler.
    public func snapshot() -> QuotaSnapshot {
        let displayedStatus: QuotaSnapshot.Status
        if status == .fresh, let lastAvailable,
            clock.now - lastAvailable.observedAt > settings.interval
        {
            displayedStatus = .stale
        } else {
            displayedStatus = status
        }
        return QuotaSnapshot(
            status: displayedStatus, lastResponse: lastResponse, lastAvailable: lastAvailable)
    }

    public func start() {
        guard !running else { return }
        running = true
        schedule.request(.launch)
        reschedule()
    }

    public func stop() async {
        guard running else { return }
        running = false
        runID &+= 1
        clearTimer()
        schedule.clearRequests()
        lastSource = nil
        status = lastAvailable == nil ? .unavailable : .stale
        active?.cancel()
        await active?.value
    }

    public func turnFinished() { request(.turnEnded) }
    public func panelOpened() { request(.panelOpened) }
    public func systemDidWake(since sleepStartedAt: MonotonicInstant) {
        // The schedule can resume ahead of AppKit's wake notification. A
        // recent attempt in the same sleep/wake cycle covers the wake too.
        if let attempt = schedule.lastAttempt, attempt >= sleepStartedAt,
            clock.now - attempt < QuotaSettings.minimumSpacing
        {
            reschedule()
        } else {
            request(.systemWake)
        }
    }

    private func request(_ trigger: QuotaSchedule.Trigger) {
        guard running else { return }
        // A read already in flight covers ordinary bursts. Wake may have
        // interrupted that exchange, so it leaves one pending request.
        if active == nil || trigger == .systemWake {
            schedule.request(trigger)
        }
        reschedule()
    }

    private func reschedule() {
        guard running, active == nil else { return }
        let now = clock.now
        let wallTime = clock.wallTime
        let next = schedule.next(now: now, wallTime: wallTime)
        if next.time <= now {
            clearTimer()
            active = Task { [weak self, runID] in
                await self?.read(trigger: next.trigger, run: runID)
            }
        } else if next.time != timerDeadline {
            clearTimer()
            timerDeadline = next.time
            timer = Task { [weak self] in
                do {
                    // The default tolerance can exceed the five-second freshness
                    // margin. Leave room for dispatch and the exchange.
                    try await Task.sleep(for: next.time - now, tolerance: .seconds(1))
                    await self?.timerFired(at: next.time)
                } catch is CancellationError {
                    // The single deadline moved or polling stopped.
                } catch {
                    Self.logger.error("quota scheduler sleep failed")
                }
            }
        }
    }

    func timerFired(at deadline: MonotonicInstant) {
        guard !Task.isCancelled, timerDeadline == deadline else { return }
        clearTimer()
        reschedule()
    }

    private func clearTimer() {
        timer?.cancel()
        timer = nil
        timerDeadline = nil
    }

    private func read(trigger: QuotaSchedule.Trigger, run: UInt64) async {
        defer {
            active = nil
            reschedule()
        }
        guard run == runID, !Task.isCancelled else { return }
        let executable = locate()
        let transport = executable.map { makeTransport($0.url) }
        // Executable discovery and dispatch to this task can take time.
        // Anchor the floor to the point where the attempt actually executes.
        schedule.begin(at: clock.now, wallTime: clock.wallTime)
        guard let executable, let transport else {
            recordUnavailable()
            return
        }
        Self.logger.debug("quota read started (\(trigger.rawValue, privacy: .public))")
        do {
            let (response, version) = try await AppServerExchange.run(
                transport: transport, clientVersion: clientVersion, budget: budget
            ) { exchange, version in
                (try await AccountMethods.readRateLimits(on: exchange), version)
            }
            guard run == runID, !Task.isCancelled else { return }
            record(response, from: Source(executable: executable, version: version))
        } catch {
            guard run == runID, !Task.isCancelled else { return }
            if case AppServerError.unimplemented = error {
                recordUnavailable()
            } else {
                status = .failed
                lastSource = nil
                schedule.failed()
                // Provider messages can contain account details.
                Self.logger.error("quota read failed")
            }
        }
    }

    private func record(_ response: GetAccountRateLimitsResponse, from source: Source) {
        let reading = QuotaReading(
            windows: RateLimitMapping.windows(from: response),
            takenAt: clock.wallTime, observedAt: clock.now,
            ordinaryUsageAllowed: response.ordinaryUsageAllowed)
        lastResponse = reading
        guard !reading.windows.isEmpty else {
            recordUnavailable()
            Self.logger.debug("quota read returned no windows")
            return
        }

        let previousInstant = lastAvailable?.observedAt
        var comparable: Set<QuotaWindow.Identity> = []
        if status == .fresh, lastSource == source, let previous = lastAvailable,
            reading.observedAt - previous.observedAt <= settings.interval
        {
            comparable = reading.comparableWindows(to: previous)
        }
        lastAvailable = reading
        lastSource = source
        status = .fresh
        schedule.succeeded(reading)
        observe(
            QuotaObservation(
                reading: reading, comparableWindows: comparable, previousInstant: previousInstant,
                freshUntil: reading.observedAt.advanced(by: settings.interval)))
        Self.logger.debug(
            "quota read succeeded: \(reading.windows.count, privacy: .public) windows")
    }

    private func recordUnavailable() {
        status = .unavailable
        lastSource = nil
        schedule.failed()
    }
}
