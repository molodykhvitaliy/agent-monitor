import AgentBarCore
import Foundation
import Testing
import os

@testable import CodexAppServer

@Suite("Shared quota cadence")
struct QuotaCadenceTests {
    private let epoch = Date(timeIntervalSince1970: 1_787_000_000)

    @Test("The healthy default captures a just-missed change within ten minutes")
    func healthyObservationGap() {
        var schedule = QuotaSchedule(interval: QuotaSettings.defaultInterval)
        var completed = MonotonicInstant.origin
        var wall = epoch
        schedule.request(.launch)
        var starts: [MonotonicInstant] = []
        for index in 0..<8 {
            let next = schedule.next(now: completed, wallTime: wall)
            let late = index.isMultiple(of: 2) ? Duration.zero : .seconds(2)
            // A fast reading followed by a late and slow one is the worst
            // case for the time between observations, not two equally slow reads.
            let work = index.isMultiple(of: 2) ? Duration.milliseconds(1) : .seconds(3)
            let start = next.time.advanced(by: late)
            let observation = start.advanced(by: work)
            if let last = starts.last {
                #expect(start - last >= .seconds(300))
                #expect(observation - completed <= .seconds(600))
            }
            starts.append(start)
            schedule.begin(at: start, wallTime: wall)
            wall = wall.addingTimeInterval(index.isMultiple(of: 2) ? 595 : 597)
            completed = observation
            schedule.succeeded(reading(at: completed, wall: wall))
        }
        #expect(starts.filter { $0 - .origin < .seconds(3600) }.count == 7)
    }

    @Test("Mixed automatic triggers share one floor and one deferred request per interval")
    func burstFloor() {
        var schedule = QuotaSchedule(interval: QuotaSettings.defaultInterval)
        schedule.request(.launch)
        var starts: [(MonotonicInstant, QuotaSchedule.Trigger)] = []
        for second in 0..<3600 {
            let now = MonotonicInstant.origin.advanced(by: .seconds(second))
            let wall = epoch.addingTimeInterval(Double(second))
            if second.isMultiple(of: 7) { schedule.request(.turnEnded) }
            if second.isMultiple(of: 13) { schedule.request(.panelOpened) }
            if second.isMultiple(of: 111) { schedule.request(.systemWake) }
            let next = schedule.next(now: now, wallTime: wall)
            if next.time <= now {
                schedule.begin(at: now, wallTime: wall)
                starts.append((now, next.trigger))
                schedule.succeeded(reading(at: now, wall: wall))
            }
        }
        #expect(starts.count == 12)
        #expect(starts.first?.1 == .launch)
        #expect(
            zip(starts.dropFirst(), starts).allSatisfy { current, previous in
                current.0 - previous.0 == .seconds(300)
            })
    }

    @Test("Wake reconciles once after an overdue background deadline")
    func overdueWake() {
        var schedule = QuotaSchedule(interval: QuotaSettings.defaultInterval)
        schedule.begin(at: .origin, wallTime: epoch)
        let slept = Duration.seconds(36 * 3600)
        let now = MonotonicInstant.origin.advanced(by: slept)
        schedule.request(.systemWake)
        schedule.request(.panelOpened)
        #expect(schedule.next(now: now, wallTime: epoch).trigger == .systemWake)
        schedule.begin(at: now, wallTime: epoch)
        #expect(schedule.next(now: now, wallTime: epoch).time - now == .seconds(595))
    }

    @Test("A due reset is throttled and a repeated past stamp does not rearm the scheduler")
    func resetSchedule() {
        var schedule = QuotaSchedule(interval: QuotaSettings.defaultInterval)
        schedule.begin(at: .origin, wallTime: epoch)
        let due = epoch.addingTimeInterval(120)
        schedule.succeeded(reading(at: .origin, wall: epoch, reset: due))
        let next = schedule.next(now: .origin, wallTime: epoch)
        #expect(next.trigger == .resetDue)
        #expect(next.time - .origin == .seconds(300))

        let wall = epoch.addingTimeInterval(300)
        schedule.begin(at: next.time, wallTime: wall)
        schedule.succeeded(reading(at: next.time, wall: wall, reset: due))
        let nextBackground = schedule.next(now: next.time, wallTime: wall)
        #expect(nextBackground.time - next.time == .seconds(595))
        #expect(nextBackground.trigger == .interval)

        // Moving wall time backwards cannot resurrect the same due request.
        schedule.succeeded(reading(at: next.time, wall: epoch, reset: due))
        #expect(schedule.next(now: next.time, wallTime: epoch).trigger == .interval)
    }

    @Test("Failure backoff covers every trigger and a usable response restores cadence")
    func retryBackoff() {
        var schedule = QuotaSchedule(interval: QuotaSettings.defaultInterval)
        var now = MonotonicInstant.origin
        for expected in [600, 1200, 2400, 3600, 3600] {
            schedule.begin(at: now, wallTime: epoch)
            schedule.failed()
            schedule.request(.panelOpened)
            schedule.request(.turnEnded)
            schedule.request(.systemWake)
            let next = schedule.next(now: now, wallTime: epoch)
            #expect(next.time - now == .seconds(expected))
            now = next.time
        }
        schedule.begin(at: now, wallTime: epoch)
        schedule.succeeded(reading(at: now, wall: epoch))
        #expect(schedule.next(now: now, wallTime: epoch).time - now == .seconds(595))
    }

    @Test("The interval preference keeps its slower deadline and five-minute floor")
    func preferences() {
        var schedule = QuotaSchedule(interval: .seconds(900))
        schedule.begin(at: .origin, wallTime: epoch)
        #expect(schedule.next(now: .origin, wallTime: epoch).time - .origin == .seconds(900))
        schedule.request(.panelOpened)
        #expect(schedule.next(now: .origin, wallTime: epoch).time - .origin == .seconds(300))
        #expect(QuotaSettings(interval: .seconds(1)).interval == .seconds(300))
        #expect(QuotaSettings(interval: .seconds(100_000)).interval == .seconds(86_400))
    }

    private func reading(
        at instant: MonotonicInstant, wall: Date, reset: Date? = nil
    ) -> QuotaReading {
        QuotaReading(
            windows: [QuotaWindow(fractionUsed: 0.8, resetsAt: reset)],
            takenAt: wall, observedAt: instant, ordinaryUsageAllowed: nil)
    }
}

@Suite("Quota child lifecycle", .timeLimit(.minutes(1)))
struct QuotaChildLifecycleTests {
    @Test("An in-flight stop and restart keep the child slot until actual exit")
    func restartWaitsForChildExit() async throws {
        let blocked = try ProcessTransportTests.FakeCodex(
            body: #"""
                trap '' TERM
                while IFS= read -r line; do
                  case "$line" in
                    *initialize*)
                      printf '%s' '{"id":1,"result":{"userAgent":"AgentBar/9.9.9",'
                      printf '%s' '"codexHome":"/x","platformFamily":"unix",'
                      printf '%s\n' '"platformOs":"macos"}}' ;;
                    *rateLimits*)
                      printf 'reading\n' > "$0.reading"
                      while :; do sleep 0.1; done ;;
                  esac
                done
                """#)
        let healthy = try ProcessTransportTests.FakeCodex(body: ProcessTransportTests.answering)
        let marker = blocked.directory.appending(path: "codex.reading")
        let first = CodexProcessTransport(
            executable: blocked.executable, terminationGrace: .seconds(1))
        let second = CodexProcessTransport(executable: healthy.executable)
        let overlapping = OSAllocatedUnfairLock(initialState: Optional<Bool>.none)
        let clock = QuotaServiceTests.Clock()
        let service = QuotaService(
            clientVersion: "0.1.0", clock: clock,
            locate: { QuotaServiceTests.installed },
            transport: { _ in
                overlapping.withLock { overlap -> any AppServerTransport in
                    guard first.spawnCount != 0 else { return first }
                    overlap = first.isChildRunning
                    return second
                }
            })
        await service.start()
        #expect(
            await QuotaServiceTests.eventually {
                FileManager.default.fileExists(atPath: marker.path(percentEncoded: false))
            })
        let stopping = Task { await service.stop() }
        #expect(await QuotaServiceTests.eventually { first.hasPendingKill })
        clock.advance(by: 300)
        await service.start()
        await stopping.value
        #expect(await QuotaServiceTests.eventually { await service.snapshot().status == .fresh })
        #expect(overlapping.withLock { $0 } == false)
        #expect(first.spawnCount == 1)
        #expect(second.spawnCount == 1)
        #expect(!first.isChildRunning && !second.isChildRunning)
        await service.stop()
    }
}
