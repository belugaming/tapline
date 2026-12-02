import Foundation
import Testing
@testable import TaplineCore

@Suite struct HearingStaircaseTests {
    /// A listener who hears every tone at or above `threshold`.
    private func run(threshold: Double, start: Double = -50) -> HearingStaircase {
        var s = HearingStaircase(start: start)
        while !s.isFinished { s.respond(heard: s.level >= threshold) }
        return s
    }

    @Test func findsAnIdealListenersThreshold() {
        for threshold in [-87.0, -72.5, -61.0, -44.0, -30.0] {
            let s = run(threshold: threshold)
            guard case .threshold(let t) = s.outcome else {
                Issue.record("no threshold for \(threshold): \(String(describing: s.outcome))")
                continue
            }
            // A 1-up/1-down staircase with 2 dB final steps lands within a step of it.
            #expect(abs(t - threshold) <= 2.0, "threshold \(threshold) → \(t)")
            #expect(s.trials < 30)
        }
    }

    @Test func stepsHalveAtReversals() {
        var s = HearingStaircase(start: -50)
        #expect(s.step == 8)
        s.respond(heard: true)   // -58
        s.respond(heard: false)  // reversal at -58 → step 4, -54
        #expect(s.reversals == [-58] && s.step == 4 && s.level == -54)
        s.respond(heard: true)   // reversal at -54 → step 2, -56
        #expect(s.step == 2 && s.level == -56)
    }

    @Test func neverPlaysAboveTheLimit() {
        var s = HearingStaircase(start: -30)
        var loudest = s.level
        while !s.isFinished {
            s.respond(heard: false)
            loudest = max(loudest, s.level)
        }
        #expect(loudest <= HearingTest.maxLevelDB)
        #expect(s.outcome == .notHeard)
    }

    @Test func stillHeardAtTheBottomEndsBelowRange() {
        var s = HearingStaircase(start: -100)
        while !s.isFinished { s.respond(heard: true) }
        #expect(s.outcome == .belowRange)
        #expect(s.level == HearingTest.minLevelDB)
    }

    @Test func inconsistentAnswersStillEnd() {
        var s = HearingStaircase(start: -50, reversalsNeeded: 100, maxTrials: 25)
        var heard = false
        while !s.isFinished { heard.toggle(); s.respond(heard: heard) }
        #expect(s.trials == 25)
        if case .threshold = s.outcome {} else { Issue.record("expected an estimate") }
    }
}

@Suite struct HearingSessionTests {
    @Test func walksBothEarsAndRecordsEveryFrequency() {
        // Left ear 10 dB less sensitive than the right everywhere.
        func threshold(_ ear: HearingTest.Ear, _ f: Double) -> Double { ear == .left ? -60 : -70 }
        var session = HearingTestSession()
        #expect(session.current == .init(ear: .left, frequency: 1000))
        var answers = 0
        while let step = session.current {
            session.respond(heard: session.level >= threshold(step.ear, step.frequency))
            answers += 1
            #expect(session.level <= HearingTest.maxLevelDB)
        }
        #expect(session.thresholds.isComplete)
        #expect(answers < 18 * 30)
        for f in HearingTest.frequencies {
            #expect(abs(session.thresholds.left[f]! + 60) <= 2)
            #expect(abs(session.thresholds.right[f]! + 70) <= 2)
        }
    }

    @Test func notHeardIsRememberedAsALowerBound() {
        var session = HearingTestSession(ears: [.right], frequencies: [8000])
        while !session.isFinished { session.respond(heard: false) }
        #expect(session.thresholds.right[8000] == HearingTest.maxLevelDB)
        #expect(session.thresholds.notHeard[.right] == [8000])
    }
}

@Suite struct HearingCompensationTests {
    private func thresholds(left: [Double], right: [Double]) -> HearingThresholds {
        HearingThresholds(left: Dictionary(uniqueKeysWithValues: zip(HearingTest.frequencies, left)),
                          right: Dictionary(uniqueKeysWithValues: zip(HearingTest.frequencies, right)))
    }

    /// A plausible relative curve: the ear and the headphones are least sensitive in the bass.
    private let typical: [Double] = [-55, -62, -68, -70, -72, -74, -73, -68, -64]

    @Test func equalEarsWithoutDipsNeedNothing() {
        let t = thresholds(left: typical, right: typical)
        #expect(HearingCompensation.bands(for: t).isEmpty)
    }

    @Test func theNaturalShapeIsNotCorrected() {
        // A smooth, steep high-frequency roll-off on both ears (could be the headphones):
        // relative only, so it stays.
        let shape: [Double] = [-50, -60, -66, -70, -68, -64, -60, -54, -48]
        #expect(HearingCompensation.bands(for: thresholds(left: shape, right: shape)).isEmpty)
    }

    @Test func weakerEarGetsHalfTheDifference() {
        var left = typical
        left[3] += 10 // 1 kHz: left 10 dB worse
        let gains = HearingCompensation.gains(for: thresholds(left: left, right: typical))
        // (10 - 3 dB dead zone) / 2
        #expect(abs(gains[.left]![1000]! - 3.5) < 1e-9)
        #expect(gains[.right]![1000]! == 0)
        let bands = HearingCompensation.bands(for: thresholds(left: left, right: typical))
        #expect(bands.count == 1)
        #expect(bands[0].channels == .left && bands[0].frequency == 1000)
        let r = ResponseCurve.responseDB(bands: bands, frequencies: [1000], sampleRate: 48_000, channel: .left)[0]
        #expect(abs(r - 3.5) < 0.2)
        #expect(ResponseCurve.responseDB(bands: bands, frequencies: [1000], sampleRate: 48_000, channel: .right)[0] == 0)
    }

    @Test func aNotchOnBothEarsIsPartlyFilled() {
        var t = typical
        t[6] += 14 // 4 kHz notch on both ears
        let gains = HearingCompensation.gains(for: thresholds(left: t, right: t))
        // Reference: median of 3k, 4k, 6k = -68 (6 kHz); 4 kHz at -59 → 9 dB loss → 3 dB.
        #expect(abs(gains[.left]![4000]! - 3) < 1e-9)
        #expect(abs(gains[.right]![4000]! - 3) < 1e-9)
        #expect(gains[.left]!.filter { $0.key != 4000 }.allSatisfy { $0.value == 0 })
    }

    @Test func boostsAreCapped() {
        var left = typical
        left[2] += 30; left[3] += 30; left[4] += 30 // 500 Hz-2 kHz: left far worse
        let t = thresholds(left: left, right: typical)
        let gains = HearingCompensation.gains(for: t)
        #expect(gains[.left]!.values.allSatisfy { $0 <= 6 })
        let bands = HearingCompensation.bands(for: t)
        let probe = (0..<300).map { 50 * pow(400, Double($0) / 299) }
        let peak = ResponseCurve.responseDB(bands: bands, frequencies: probe, sampleRate: 48_000, channel: .left).max()!
        #expect(peak <= 6.3, "peak \(peak)")
        #expect(bands.allSatisfy { $0.channels == .left && $0.gain > 0 })
    }

    @Test func endsAreOnlyBalanced() {
        var t = typical
        t[8] += 12 // 8 kHz worse on both ears: not a dip with two neighbours
        #expect(HearingCompensation.bands(for: thresholds(left: t, right: t)).isEmpty)
    }

    @Test func bandwidthFollowsTheTestFrequencies() {
        let f = HearingTest.frequencies
        #expect(abs(HearingCompensation.q(at: 1, in: f) - 1.41) < 0.01)  // 250 Hz: octaves apart
        #expect(abs(HearingCompensation.q(at: 6, in: f) - 2.87) < 0.01)  // 4 kHz: neighbours closer
    }
}

@Suite struct HearingThresholdsCodingTests {
    @Test func roundTripsThroughJSON() throws {
        let t = HearingThresholds(left: [1000: -70.5, 4000: -60], right: [1000: -72, 4000: -24],
                                  notHeard: [.right: [4000]])
        let decoded = try JSONDecoder().decode(HearingThresholds.self, from: JSONEncoder().encode(t))
        #expect(decoded == t)
    }
}
