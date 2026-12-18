import AgentBarCore
import Foundation
import Testing

@testable import CodexAppServer

@Suite("Quota service to alert policy")
struct QuotaAlertIntegrationTests {
    @Test func orderingAndExpiredCallbacksKeepWindowAttribution() async throws {
        let clock = QuotaServiceTests.Clock()
        let spawns = QuotaServiceTests.Spawns()
        let observations = QuotaServiceTests.Observations()
        let original = try #require(
            String(data: Fixtures.data("rate-limits-many-buckets"), encoding: .utf8))
        let newer = original.replacingOccurrences(
            of: #""usedPercent": 12"#, with: #""usedPercent": 91"#)
        spawns.configure = { number, transport in
            transport.reactions[AccountMethods.rateLimits] = [
                .result(number == 1 ? original : newer)
            ]
        }
        let service = QuotaServiceTests.service(
            clock: clock, spawns: spawns, observations: observations)
        await service.start()
        #expect(await QuotaServiceTests.eventually { observations.all.count == 1 })
        let first = try #require(observations.all.first)
        var policy = QuotaAlertPolicy()
        let initial = policy.evaluate(first, rules: .init(), now: clock.now)
        #expect(
            initial.map(\.window.identity) == [.init(bucket: .mapped("agent"), role: .secondary)])
        clock.advance(by: 300)
        await service.turnFinished()
        #expect(await QuotaServiceTests.eventually { observations.all.count == 2 })
        let next = try #require(observations.all.last)
        let reordered = QuotaReading(
            windows: Array(next.reading.windows.reversed()), takenAt: next.reading.takenAt,
            observedAt: next.reading.observedAt,
            ordinaryUsageAllowed: next.reading.ordinaryUsageAllowed)
        let event = QuotaObservation(
            reading: reordered, comparableWindows: next.comparableWindows,
            previousInstant: next.previousInstant, freshUntil: next.freshUntil)
        let changes = policy.evaluate(event, rules: .init(), now: clock.now)
        #expect(
            changes.map(\.window.identity)
                == Array(repeating: .init(bucket: .mapped("codex"), role: .primary), count: 2))
        #expect(
            changes.map(\.change) == [
                .threshold(level: 90, used: 91), .jump(points: 79, elapsed: .seconds(300)),
            ])
        var delayed = QuotaAlertPolicy()
        #expect(
            delayed.evaluate(first, rules: .init(), now: first.freshUntil.advanced(by: .seconds(1)))
                .isEmpty)
        #expect(
            delayed.evaluate(event, rules: .init(), now: event.freshUntil).allSatisfy {
                if case .threshold = $0.change { return true }
                return false
            })
        await service.stop()
    }
}
