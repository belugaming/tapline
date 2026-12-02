import Foundation
import Testing
@testable import TaplineCore

@Suite struct ABXTests {
    @Test func pValueMatchesTheBinomialTail() {
        // 10 trials: P(≥ 9) = 11/1024, P(≥ 8) = 56/1024, P(≥ 5) = 638/1024.
        #expect(abs(ABXResult.pValue(correct: 9, trials: 10) - 11.0 / 1024) < 1e-12)
        #expect(abs(ABXResult.pValue(correct: 8, trials: 10) - 56.0 / 1024) < 1e-12)
        #expect(abs(ABXResult.pValue(correct: 5, trials: 10) - 638.0 / 1024) < 1e-12)
        #expect(abs(ABXResult.pValue(correct: 10, trials: 10) - 1.0 / 1024) < 1e-12)
        #expect(ABXResult.pValue(correct: 0, trials: 10) == 1)
        #expect(ABXResult.pValue(correct: 3, trials: 0) == 1)
        // Large n stays finite and sensible.
        let p = ABXResult.pValue(correct: 600, trials: 1000)
        #expect(p > 0 && p < 1e-9)
    }

    @Test func verdictNeedsPBelowFivePercent() {
        #expect(!ABXResult(correct: 8, trials: 10).canHearIt) // p ≈ 0.055
        #expect(ABXResult(correct: 9, trials: 10).canHearIt)  // p ≈ 0.011
        #expect(ABXResult(correct: 12, trials: 16).canHearIt) // p ≈ 0.038
        #expect(!ABXResult(correct: 11, trials: 16).canHearIt)
        #expect(ABXResult.correctNeeded(trials: 10) == 9)
        #expect(ABXResult.correctNeeded(trials: 16) == 12)
        #expect(ABXResult.correctNeeded(trials: 20) == 15)
        #expect(ABXResult.correctNeeded(trials: 4) == nil) // even 4/4 is p = 1/16
    }

    @Test func testScoresAnswersAndStops() {
        var test = ABXTest(xs: [.a, .b, .b, .a])
        #expect(test.currentX == .a)
        #expect(test.answer(.a) == true)
        #expect(test.answer(.a) == false)
        #expect(test.answer(.b) == true)
        #expect(!test.isFinished && test.result == nil)
        #expect(test.answer(.a) == true)
        #expect(test.isFinished && test.currentX == nil)
        #expect(test.answer(.a) == nil)
        #expect(test.result == ABXResult(correct: 3, trials: 4))
    }

    @Test func xIsRandomAndBalancedOverManyTrials() {
        var rng = SplitMix(seed: 42)
        let test = ABXTest(trialCount: 2000, using: &rng)
        var copy = test
        var countA = 0
        while let x = copy.currentX {
            if x == .a { countA += 1 }
            copy.answer(.a)
        }
        #expect(countA > 900 && countA < 1100)
        // Guessing "A" every time scores about half: nowhere near significant.
        #expect(!copy.result!.canHearIt)
    }

    @Test func levelMatchMakesBothEquallyLoud() {
        let sr = 48_000.0
        var a = DSPSettings(bands: [EQBand(type: .lowShelf, frequency: 105, gain: 6, q: 0.71), EQBand(frequency: 3000, gain: -4, q: 1.4)])
        a.autoPreamp = true
        let b = DSPSettings(bands: [EQBand(type: .highShelf, frequency: 8000, gain: 5, q: 0.71)])
        let (ma, mb) = DSPSettings.levelMatchedForABX(a, b, sampleRate: sr)
        #expect(abs(ma.abxLoudnessDB(sampleRate: sr) - mb.abxLoudnessDB(sampleRate: sr)) < 0.01)
        // Only ever turned down.
        #expect(ma.abxLoudnessDB(sampleRate: sr) <= a.abxLoudnessDB(sampleRate: sr) + 1e-9)
        #expect(mb.abxLoudnessDB(sampleRate: sr) <= b.abxLoudnessDB(sampleRate: sr) + 1e-9)
        // The curves themselves stay.
        #expect(ma.bands == a.bands && mb.bands == b.bands)
    }

    @Test func bypassPlaysAsAFlatEQAtTheSameLoudness() {
        let sr = 48_000.0
        let eq = DSPSettings(bands: [EQBand(type: .lowShelf, frequency: 105, gain: 8, q: 0.71)])
        var off = eq
        off.eqEnabled = false
        let (ma, mb) = DSPSettings.levelMatchedForABX(eq, off, sampleRate: sr)
        #expect(mb.eqEnabled && mb.activeBands.isEmpty)
        #expect(ma.bands == eq.bands)
        // The automatic preamp makes the EQ quieter than the original: the flat one comes down.
        #expect(eq.abxLoudnessDB(sampleRate: sr) < -1)
        #expect(abs(ma.abxLoudnessDB(sampleRate: sr) - mb.abxLoudnessDB(sampleRate: sr)) < 0.01)
    }

    @Test func outputGainCountsAndLargeDifferencesSpillIntoIt() {
        let sr = 48_000.0
        var loud = DSPSettings(bands: [])
        loud.effects.outputGainDB = 6
        var quiet = DSPSettings(preampDB: -22, autoPreamp: false, bands: [])
        quiet.effects.outputGainDB = -10
        let (ml, mq) = DSPSettings.levelMatchedForABX(loud, quiet, sampleRate: sr)
        #expect(abs(ml.abxLoudnessDB(sampleRate: sr) - mq.abxLoudnessDB(sampleRate: sr)) < 0.01)
        #expect(ml.preampDB == DSPSettings.preampRange.lowerBound)
        #expect(mq == quiet)
    }
}

/// Small deterministic generator for tests.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
