import AgentBarCore
import Foundation
import Testing
import os

@testable import CodexAppServer

/// When a reading is taken, and what happens to the last one when it fails.
@Suite("Quota refresh policy")
struct QuotaServiceTests {

    final class Clock: TimeSource, @unchecked Sendable {
        private let lock = NSLock()
        private var instant = MonotonicInstant.origin
        private var wall = Date(timeIntervalSince1970: 1_787_000_000)
        var now: MonotonicInstant { lock.withLock { instant } }
        var wallTime: Date { lock.withLock { wall } }
        func advance(by seconds: Int) {
            lock.withLock {
                instant = instant.advanced(by: .seconds(seconds))
                wall.addTimeInterval(Double(seconds))
            }
        }
        func moveWall(by amount: TimeInterval) {
            lock.withLock { wall.addTimeInterval(amount) }
        }
    }

    final class Spawns: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [ScriptedTransport] = []
        var configure: @Sendable (Int, ScriptedTransport) -> Void = { _, _ in }

        var all: [ScriptedTransport] { lock.withLock { made } }
        var count: Int { all.count }

        func make(_ url: URL) -> any AppServerTransport {
            let transport = ScriptedTransport()
            lock.withLock {
                configure(made.count + 1, transport)
                made.append(transport)
            }
            return transport
        }
    }

    final class Observations: Sendable {
        private let values = OSAllocatedUnfairLock(initialState: [QuotaObservation]())
        var all: [QuotaObservation] { values.withLock { $0 } }
        func record(_ value: QuotaObservation) { values.withLock { $0.append(value) } }
    }

    actor ExitGate {
        private(set) var waiting = false
        private var released = false
        private var continuation: CheckedContinuation<Void, Never>?

        func wait() async {
            waiting = true
            guard !released else { return }
            await withCheckedContinuation { continuation = $0 }
        }

        func release() {
            released = true
            continuation?.resume()
            continuation = nil
        }
    }

    static func eventually(
        timeout: Duration = .seconds(2), _ predicate: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        repeat {
            if await predicate() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        } while ContinuousClock.now < deadline
        return false
    }

    static func liveBody() throws -> String {
        try #require(String(data: Fixtures.data("rate-limits-live"), encoding: .utf8))
    }

    static let installed = CodexExecutable(url: URL(filePath: "/x/codex"))

    static func service(
        clock: Clock, spawns: Spawns, executable: CodexExecutable? = installed,
        observations: Observations = Observations()
    ) -> QuotaService {
        QuotaService(
            settings: QuotaSettings(), clientVersion: "0.1.0", clock: clock,
            budget: .seconds(1), locate: { executable }, transport: { spawns.make($0) },
            onObservation: observations.record)
    }

    @Test("A response produces one fresh observation and cached reads produce none")
    func readsTheLimits() async throws {
        let clock = Clock()
        let spawns = Spawns()
        let observations = Observations()
        let body = try Self.liveBody()
        spawns.configure = { $1.reactions[AccountMethods.rateLimits] = [.result(body)] }
        let service = Self.service(clock: clock, spawns: spawns, observations: observations)
        await service.start()
        #expect(await Self.eventually { await service.snapshot().status == .fresh })
        let snapshot = await service.snapshot()
        #expect(snapshot.lastAvailable?.windows.first?.fractionUsed == 0.8)
        #expect(snapshot.lastResponse?.takenAt == clock.wallTime)
        #expect(snapshot.lastResponse?.ordinaryUsageAllowed == nil)
        #expect(observations.all.count == 1)
        #expect(observations.all.first?.comparableWindows.isEmpty == true)
        let child = try #require(spawns.all.first)
        #expect(child.methodsCalled == ["initialize", "initialized", AccountMethods.rateLimits])
        let quotaRequest = try #require(child.sent.last)
        let request = try #require(
            JSONSerialization.jsonObject(with: Data(quotaRequest.utf8)) as? [String: Any])
        #expect(request["params"] == nil)
        await service.stop()
    }

    @Test("Panel, wake and turn requests share the same child slot and throttle")
    func coalescesRequests() async throws {
        let clock = Clock()
        let spawns = Spawns()
        let observations = Observations()
        let body = try Self.liveBody()
        spawns.configure = { $1.reactions[AccountMethods.rateLimits] = [.result(body)] }
        let service = Self.service(clock: clock, spawns: spawns, observations: observations)
        await service.start()
        #expect(await Self.eventually { observations.all.count == 1 })
        clock.advance(by: 299)
        await service.panelOpened()
        await service.turnFinished()
        await service.systemDidWake(since: clock.now)
        #expect(spawns.count == 1)
        clock.advance(by: 1)
        let wake = clock.now
        await service.systemDidWake(since: wake)
        await service.systemDidWake(since: wake)
        await service.turnFinished()
        #expect(await Self.eventually { observations.all.count == 2 })
        #expect(spawns.count == 2)
        #expect(observations.all.last?.comparableWindows.count == 1)
        await service.stop()
    }

    @Test("Failure and empty responses preserve display and interrupt comparison continuity")
    func retainsLastGoodReading() async throws {
        let clock = Clock()
        let spawns = Spawns()
        let observations = Observations()
        let body = try Self.liveBody()
        let empty = #"{"rateLimits":{},"ordinaryUsageAllowed":false}"#
        spawns.configure = { reading, child in
            switch reading {
            case 2: child.reactions[AccountMethods.rateLimits] = [.silence]
            case 3: child.reactions[AccountMethods.rateLimits] = [.result(empty)]
            default: child.reactions[AccountMethods.rateLimits] = [.result(body)]
            }
        }
        let service = Self.service(clock: clock, spawns: spawns, observations: observations)
        await service.start()
        #expect(await Self.eventually { await service.snapshot().status == .fresh })
        let first = await service.snapshot().lastAvailable

        clock.advance(by: 300)
        await service.turnFinished()
        #expect(await Self.eventually { await service.snapshot().status == .failed })
        #expect(await service.snapshot().lastAvailable == first)
        #expect(observations.all.count == 1)

        clock.advance(by: 300)
        await service.panelOpened()
        #expect(spawns.count == 2)
        clock.advance(by: 300)
        await service.panelOpened()
        #expect(await Self.eventually { await service.snapshot().status == .unavailable })
        let emptySnapshot = await service.snapshot()
        #expect(emptySnapshot.lastResponse?.ordinaryUsageAllowed == false)
        #expect(emptySnapshot.lastAvailable == first)
        #expect(observations.all.count == 1)
        #expect(
            spawns.all.last?.methodsCalled == [
                "initialize", "initialized", AccountMethods.rateLimits,
            ])

        clock.advance(by: 1200)
        await service.turnFinished()
        #expect(await Self.eventually { observations.all.count == 2 })
        #expect(observations.all.last?.comparableWindows.isEmpty == true)
        #expect(spawns.all.allSatisfy { $0.ended })
        await service.stop()
    }

    @Test("Freshness uses elapsed time and plan changes invalidate comparison")
    func agesAndRebaselines() async throws {
        let clock = Clock()
        let spawns = Spawns()
        let observations = Observations()
        let body = try Self.liveBody()
        let differentPlan = body.replacingOccurrences(of: "\"plus\"", with: "\"pro\"")
        spawns.configure = { index, child in
            child.reactions[AccountMethods.rateLimits] = [.result(index < 3 ? body : differentPlan)]
        }
        let service = Self.service(clock: clock, spawns: spawns, observations: observations)
        await service.start()
        #expect(await Self.eventually { observations.all.count == 1 })
        clock.moveWall(by: 900_000)
        #expect(await service.snapshot().status == .fresh)
        clock.advance(by: 601)
        clock.moveWall(by: -1_000_000)
        #expect(await service.snapshot().status == .stale)
        #expect(observations.all.count == 1)
        await service.systemDidWake(since: clock.now)
        #expect(await Self.eventually { observations.all.count == 2 })
        #expect(observations.all.last?.comparableWindows.isEmpty == true)
        clock.advance(by: 300)
        await service.turnFinished()
        #expect(await Self.eventually { observations.all.count == 3 })
        #expect(observations.all.last?.comparableWindows.isEmpty == true)
        await service.stop()
    }

    @Test("Restart waits for exit and ignores an old successful reply")
    func restartDuringExit() async throws {
        let clock = Clock()
        let spawns = Spawns()
        let observations = Observations()
        let gate = ExitGate()
        let body = try Self.liveBody()
        spawns.configure = { index, child in
            child.reactions[AccountMethods.rateLimits] = [.result(body)]
            if index == 2 { child.beforeExit = gate.wait }
        }
        let service = Self.service(clock: clock, spawns: spawns, observations: observations)
        await service.start()
        #expect(await Self.eventually { observations.all.count == 1 })
        clock.advance(by: 300)
        await service.turnFinished()
        #expect(await Self.eventually { await gate.waiting })
        let stopping = Task { await service.stop() }
        #expect(await Self.eventually { await service.snapshot().status == .stale })
        await service.turnFinished()
        await service.start()
        clock.advance(by: 299)
        await service.panelOpened()
        #expect(spawns.count == 2)
        await gate.release()
        await stopping.value
        #expect(observations.all.count == 1)
        #expect(spawns.count == 2)

        clock.advance(by: 1)
        await service.turnFinished()
        #expect(await Self.eventually { observations.all.count == 2 })
        #expect(spawns.count == 3)
        #expect(observations.all.last?.comparableWindows.isEmpty == true)
        await service.stop()
    }

    @Test("Missing Codex leaves the service unavailable without spawning a child")
    func withoutCodex() async {
        let spawns = Spawns()
        let service = Self.service(clock: Clock(), spawns: spawns, executable: nil)
        await service.start()
        await service.panelOpened()
        await service.stop()
        #expect(await service.snapshot().status == .unavailable)
        #expect(spawns.all.isEmpty)
    }
}

extension QuotaServiceTests {
    @Test("Discovery delay does not shorten the following attempt's start floor")
    func startsFloorAfterDiscovery() async throws {
        let clock = Clock()
        let spawns = Spawns()
        let body = try Self.liveBody()
        spawns.configure = { $1.reactions[AccountMethods.rateLimits] = [.result(body)] }
        let service = QuotaService(
            settings: QuotaSettings(), clientVersion: "0.1.0", clock: clock,
            locate: {
                clock.advance(by: 2)
                return Self.installed
            }, transport: { spawns.make($0) })
        await service.start()
        #expect(await Self.eventually { await service.snapshot().status == .fresh })

        clock.advance(by: 298)
        await service.turnFinished()
        #expect(await service.timerDeadline == MonotonicInstant.origin.advanced(by: .seconds(302)))
        #expect(spawns.count == 1)

        clock.advance(by: 2)
        await service.turnFinished()
        #expect(await Self.eventually { spawns.count == 2 })
        await service.stop()
    }

    @Test(
        "Overdue background and wake reconcile once in either delivery order",
        arguments: [false, true])
    func coalescesResume(timerFirst: Bool) async throws {
        let clock = Clock()
        let spawns = Spawns()
        let observations = Observations()
        let body = try Self.liveBody()
        spawns.configure = { $1.reactions[AccountMethods.rateLimits] = [.result(body)] }
        let service = Self.service(clock: clock, spawns: spawns, observations: observations)
        await service.start()
        #expect(await Self.eventually { observations.all.count == 1 })
        let overdue = try #require(await service.timerDeadline)
        clock.advance(by: 120)
        let sleep = clock.now
        clock.advance(by: 600)
        let resumed = clock.now

        if timerFirst {
            await service.timerFired(at: overdue)
            #expect(await Self.eventually { observations.all.count == 2 })
            clock.advance(by: 1)
            await service.systemDidWake(since: sleep)
        } else {
            await service.systemDidWake(since: sleep)
            #expect(await Self.eventually { observations.all.count == 2 })
            clock.advance(by: 1)
            await service.timerFired(at: overdue)
        }

        #expect(await service.timerDeadline == resumed.advanced(by: .seconds(595)))
        #expect(spawns.count == 2)
        await service.stop()
    }

    @Test("The interval cannot be configured below the floor")
    func clampsTheInterval() {
        let defaults = UserDefaults(suiteName: "quota-interval-\(UUID().uuidString)")
        defaults?.set(1, forKey: QuotaSettings.intervalDefaultsKey)
        #expect(
            QuotaSettings.load(from: defaults ?? .standard).interval
                == QuotaSettings.minimumInterval)

        defaults?.set(90, forKey: QuotaSettings.intervalDefaultsKey)
        #expect(QuotaSettings.load(from: defaults ?? .standard).interval == .seconds(90 * 60))

        // Nonsense is not worth a diagnostic; the documented default is the
        // honest answer to it.
        defaults?.set("half past three", forKey: QuotaSettings.intervalDefaultsKey)
        #expect(
            QuotaSettings.load(from: defaults ?? .standard).interval
                == QuotaSettings.defaultInterval)

        // An interval longer than a day is the feature switched off with extra
        // steps, and the ceiling keeps every downstream clock inside its range.
        defaults?.set(60 * 24 * 30, forKey: QuotaSettings.intervalDefaultsKey)
        #expect(
            QuotaSettings.load(from: defaults ?? .standard).interval
                == QuotaSettings.maximumInterval)
    }

    /// The twin of `survivesAnAbsurdWindowLength`. This multiplication is on a
    /// number a person can type into `defaults write`, and an overflow in Swift
    /// is a trap — a crash on every launch that they could never connect to what
    /// they typed.
    @Test("A defaults value that cannot become seconds falls back rather than trapping")
    func survivesAnAbsurdInterval() {
        let defaults = UserDefaults(suiteName: "quota-overflow-\(UUID().uuidString)")
        defaults?.set(Int.max, forKey: QuotaSettings.intervalDefaultsKey)
        #expect(
            QuotaSettings.load(from: defaults ?? .standard).interval
                == QuotaSettings.defaultInterval)

        // Just inside the overflow, and still clamped rather than accepted.
        defaults?.set(Int.max / 61, forKey: QuotaSettings.intervalDefaultsKey)
        #expect(
            QuotaSettings.load(from: defaults ?? .standard).interval
                == QuotaSettings.maximumInterval)
    }
}
