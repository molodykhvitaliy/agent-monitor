import AgentBarCore
import Foundation
import Testing

@testable import CodexAppServer

@Suite("Quota alert policy")
struct QuotaAlertPolicyTests {
    private struct Series {
        var policy = QuotaAlertPolicy()
        var rules = QuotaAlertRules()
        var previous: QuotaReading?

        mutating func read(
            _ seconds: Int, _ windows: [QuotaWindow], wall: Int? = nil,
            fresh: Bool = true, permission: Bool? = nil
        ) -> [QuotaAlert.Change] {
            let reading = QuotaReading(
                windows: windows, takenAt: Date(timeIntervalSince1970: Double(wall ?? seconds)),
                observedAt: .origin.advanced(by: .seconds(seconds)),
                ordinaryUsageAllowed: permission)
            let comparable = fresh ? previous.map { reading.comparableWindows(to: $0) } ?? [] : []
            let prior = previous?.observedAt
            previous = reading
            return policy.evaluate(
                QuotaObservation(
                    reading: reading, comparableWindows: comparable, previousInstant: prior,
                    freshUntil: reading.observedAt.advanced(by: .seconds(600))), rules: rules,
                now: reading.observedAt
            ).map(\.change)
        }
    }

    private func window(_ used: Int, reset: Int = 3_600, id: String = "meter") -> QuotaWindow {
        var value = QuotaWindow(
            bucketKey: id, role: .primary, windowDuration: .seconds(3_600),
            fractionUsed: Double(used) / 100, resetsAt: Date(timeIntervalSince1970: Double(reset)))
        value.measuredPercent = (0...100).contains(used) ? used : nil
        return value
    }

    @Test func firstEligibleReadingThroughAdapter() throws {
        var series = Series()
        let invalid = try RateLimitMappingTests.windows("rate-limits-nonsense-numbers")
        #expect(invalid.allSatisfy { $0.measuredPercent == nil })
        #expect(series.read(0, invalid).isEmpty)
        let valid = try RateLimitMappingTests.windows("rate-limits-live")
        #expect(series.read(300, valid) == [.threshold(level: 80, used: 80)])
    }

    @Test func startupEditsAndRecrossings() {
        var series = Series()
        #expect(series.read(0, [window(95)]) == [.threshold(level: 90, used: 95)])
        #expect(series.read(300, [window(88)]).isEmpty)
        #expect(series.read(600, [window(91)]).isEmpty)
        series.rules.upper = 91
        #expect(series.read(900, [window(92)]) == [.threshold(level: 91, used: 92)])
        series.rules.upper = 90
        #expect(series.read(1_200, [window(92)]).isEmpty)
        var restarted = Series()
        #expect(restarted.read(1_200, [window(92)]) == [.threshold(level: 90, used: 92)])
    }

    @Test func crossingMultipleLevelsAndJumpCooldown() {
        var series = Series()
        #expect(series.read(0, [window(65)]).isEmpty)
        #expect(series.read(300, [window(71)]).isEmpty)
        #expect(series.read(900, [window(76)]) == [.jump(points: 11, elapsed: .seconds(900))])
        #expect(series.read(1_200, [window(91)]) == [.threshold(level: 90, used: 91)])
        #expect(series.read(1_800, [window(97)]) == [.jump(points: 21, elapsed: .seconds(900))])
    }

    @Test(arguments: [true, false, nil] as [Bool?])
    func oneNonzeroRenewalRearmsOnlyItsWindow(permission: Bool?) {
        var series = Series()
        let other = window(92, reset: 8_000, id: "other")
        #expect(series.read(3_300, [window(95), other]).count == 2)
        #expect(
            series.read(3_600, [other, window(4, reset: 7_200)], permission: permission) == [.reset]
        )
        #expect(series.read(3_900, [window(4, reset: 7_200), other]).isEmpty)
        #expect(
            series.read(4_200, [window(91, reset: 7_200), other]).contains(
                .threshold(level: 90, used: 91)))
    }

    @Test(arguments: [-1, 1])
    func smallFutureDeadlineCorrectionPreservesWarnings(offset: Int) {
        var series = Series()
        #expect(series.read(0, [window(70)]).isEmpty)
        #expect(
            series.read(598, [window(80, reset: 3_600 + offset)]) == [
                .threshold(level: 80, used: 80), .jump(points: 10, elapsed: .seconds(598)),
            ])
        #expect(series.read(900, [window(79)]).isEmpty)
        #expect(series.read(1_200, [window(80, reset: 3_600 + offset)]).isEmpty)
    }

    @Test func onlyNearbyFutureDeadlinesPreserveContinuity() {
        for (now, stamp) in [(598, 3_598), (598, 3_602), (3_600, 3_601), (3_599, 3_599)] {
            var series = Series()
            _ = series.read(now - 300, [window(70)])
            #expect(series.read(now, [window(80, reset: stamp)]).isEmpty)
        }
    }

    @Test func rejectsCorrectionsAndAmbiguousBoundaries() {
        for (now, stamp, fresh, wall) in [
            (3_500, 7_200, true, 3_500), (3_600, 3_600, true, 3_600),
            (3_600, 7_210, true, 3_600), (3_600, 7_200, false, 3_600),
            (3_600, 7_200, true, 3_200), (3_600, 7_200, true, 3_650),
        ] {
            var series = Series()
            _ = series.read(3_300, [window(85)])
            #expect(series.read(now, [window(2, reset: stamp)], wall: wall, fresh: fresh).isEmpty)
        }
    }

    @Test func gapsUnsupportedAndRetriedReadings() {
        var series = Series()
        _ = series.read(0, [window(81)])
        #expect(series.read(300, [window(82), window(92)]).isEmpty)
        #expect(series.read(600, [window(93)]).isEmpty)
        #expect(series.read(600, [window(99)]).isEmpty)
        #expect(series.read(500, [window(99)]).isEmpty)
        #expect(series.read(900, [window(-1)]).isEmpty)
        #expect(series.read(1_200, [window(92)]).isEmpty)
        #expect(series.read(1_500, [window(0, id: "other")]).isEmpty)
        #expect(series.read(1_800, [window(91)]).isEmpty)
        #expect(series.read(2_800, [window(99)], fresh: false).isEmpty)
    }

    @Test func jumpUsesActualIntervalAndEditedBaseline() {
        var series = Series()
        _ = series.read(0, [window(60)])
        #expect(series.read(901, [window(70)]).isEmpty)
        series.rules.jumpPoints = 5
        #expect(series.read(1_201, [window(75)]).isEmpty)
        #expect(series.read(1_501, [window(79)]).isEmpty)
        #expect(
            series.read(1_801, [window(80)]) == [
                .threshold(level: 80, used: 80), .jump(points: 5, elapsed: .seconds(600)),
            ])
    }

    @Test func overflowPreservesKnownCoverageAndFutureCrossings() {
        var series = Series()
        _ = series.read(0, [window(20), window(92, id: "warned")])
        let crowded = (0...QuotaAlertPolicy.maximumWindows).map { window(99, id: String($0)) }
        #expect(series.read(300, crowded).isEmpty)
        #expect(series.read(600, [window(20), window(20, id: "warned")]).isEmpty)
        let changes = series.read(900, [window(91), window(91, id: "warned")])
        #expect(changes.filter { $0 == .threshold(level: 90, used: 91) }.count == 1)
    }

    @Test func boundedStateDuringChurn() {
        var series = Series()
        for index in 0..<200 {
            _ = series.read(index * 300, [window(99, id: String(index))])
            #expect(series.policy.cycles.count <= QuotaAlertPolicy.maximumWindows)
        }
        let crowded = (0...QuotaAlertPolicy.maximumWindows).map { window(99, id: String($0)) }
        #expect(series.read(60_000, crowded).isEmpty)
        for index in 1...40 {
            #expect(series.read(60_000 + index, [window(99)]).isEmpty)
        }
        #expect(
            series.policy.cycles.values.allSatisfy {
                $0.samples.count <= QuotaAlertPolicy.maximumSamples
            })
    }
}
