import Foundation
import Testing
@testable import TaplineCore
import TaplineDSP

@Suite struct EqualLoudnessTests {
    /// ISO 226:2003's published 40-phon contour (Annex B). The 2023 edition moved the data by at
    /// most 0.6 dB, so Formula (1) with the 2023 parameters must land within that of it.
    @Test func fortyPhonContourMatchesThePublishedValues() {
        let published: [(Double, Double)] = [
            (20, 99.85), (31.5, 88.17), (50, 77.78), (100, 64.37), (200, 53.41), (500, 43.05),
            (1000, 40.01), (2000, 39.23), (4000, 36.65), (8000, 51.80), (12_500, 51.49),
        ]
        for (f, spl) in published {
            let level = EqualLoudness.soundPressureLevel(phon: 40, frequency: f)
            #expect(abs(level - spl) <= 0.6, "\(f) Hz: \(level) dB, published \(spl) dB")
        }
    }

    @Test func oneKilohertzIsTheLoudnessLevel() {
        for phon in stride(from: 20.0, through: 100, by: 10) {
            #expect(abs(EqualLoudness.soundPressureLevel(phon: phon, frequency: 1000) - phon) < 1e-9)
        }
    }

    @Test func contourDifferenceKnownValues() {
        // Turned down from 80 to 40 phon: 20 Hz needs about 21 dB more, 100 Hz about 12 dB,
        // 1 kHz nothing, the 3 kHz region a little less, 12.5 kHz about 6 dB more.
        let d = { EqualLoudness.compensationDB(frequency: $0, listening: 40, reference: 80) }
        #expect(abs(d(20) - 20.9) < 0.2)
        #expect(abs(d(100) - 11.8) < 0.2)
        #expect(abs(d(1000)) < 1e-9)
        #expect(abs(d(3150) + 1.7) < 0.2)
        #expect(abs(d(12_500) - 5.7) < 0.2)
        // 80 to 60 phon: about half of that in the bass.
        #expect(abs(EqualLoudness.compensationDB(frequency: 20, listening: 60, reference: 80) - 10.5) < 0.2)
    }

    @Test func zeroAtTheReferenceAndAbove() {
        for f in [20.0, 63, 250, 1000, 4000, 12_500] {
            #expect(EqualLoudness.compensationDB(frequency: f, listening: 80, reference: 80) == 0)
            #expect(EqualLoudness.compensationDB(frequency: f, listening: 95, reference: 80) == 0)
        }
        let c = LoudnessCompensation(listeningPhon: 80, referencePhon: 80)
        #expect(c.isNeutral && c.lowGainDB == 0 && c.highGainDB == 0)
    }

    @Test func boostGrowsAsTheLevelDrops() {
        var lastLow = -1.0, lastHigh = -1.0
        for listening in stride(from: 85.0, through: 20, by: -2.5) {
            let c = LoudnessCompensation(listeningPhon: listening, referencePhon: 85)
            #expect(c.lowGainDB >= lastLow - 1e-9, "\(listening) phon: bass \(c.lowGainDB) after \(lastLow)")
            #expect(c.highGainDB >= lastHigh - 1e-9, "\(listening) phon: treble \(c.highGainDB) after \(lastHigh)")
            #expect(c.lowGainDB <= LoudnessCompensation.maxBassDB && c.highGainDB <= LoudnessCompensation.maxTrebleDB)
            lastLow = c.lowGainDB
            lastHigh = c.highGainDB
            // The fitted shelves follow the contour difference in the bass where it is not capped.
            if c.lowGainDB < LoudnessCompensation.maxBassDB - 0.5 {
                let target = EqualLoudness.compensationDB(frequency: 63, listening: c.listeningPhon, reference: 85)
                #expect(abs(c.responseDB(at: 63) - target) < 1.5, "\(listening) phon at 63 Hz")
            }
        }
        #expect(lastLow == LoudnessCompensation.maxBassDB)
        #expect(LoudnessCompensation(listeningPhon: 70, referencePhon: 80).lowGainDB > 3)
        #expect(abs(LoudnessCompensation(listeningPhon: 70, referencePhon: 80).responseDB(at: 1000)) < 0.5)
    }

    @Test func listeningLevelFollowsTheVolumeOrTheManualLevel() {
        var fx = EffectsSettings()
        fx.loudnessReferencePhon = 80
        fx.loudnessManualPhon = 55
        #expect(fx.loudnessListeningPhon(outputVolumeDB: -20) == 60)
        #expect(fx.loudnessListeningPhon(outputVolumeDB: 3) == 80)
        #expect(fx.loudnessListeningPhon(outputVolumeDB: -96) == 20)
        // No volume control in macOS (a DAC with a knob): the manual level.
        #expect(fx.loudnessListeningPhon(outputVolumeDB: nil) == 55)
        fx.loudnessLevelSource = .manual
        #expect(fx.loudnessListeningPhon(outputVolumeDB: -20) == 55)
        #expect(fx.loudnessCompensation(outputVolumeDB: -20) == nil)
        fx.loudnessEnabled = true
        #expect(fx.loudnessCompensation(outputVolumeDB: -20)?.listeningPhon == 55)
    }

    @Test func settingsDecodeWithoutTheNewKeys() throws {
        let old = try JSONDecoder().decode(EffectsSettings.self, from: Data(#"{"limiterEnabled": true}"#.utf8))
        #expect(!old.loudnessEnabled && old.loudnessReferencePhon == 80 && old.loudnessLevelSource == .automatic)
        var fx = EffectsSettings()
        fx.loudnessEnabled = true
        fx.loudnessLevelSource = .manual
        fx.loudnessManualPhon = 48
        let back = try JSONDecoder().decode(EffectsSettings.self, from: JSONEncoder().encode(fx))
        #expect(back == fx)
    }
}

@Suite struct LoudnessKernelTests {
    static let rate = 48_000.0

    static func sine(_ f: Double, _ amplitude: Float, count: Int) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * .pi * f * Double($0) / rate)) }
    }

    static func peak(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { max($0, abs($1)) } }

    static func kernel(_ s: DSPSettings, loudness: LoudnessCompensation?) -> DSPKernel {
        let k = DSPKernel()
        k.configure(sampleRate: rate, layout: KernelLayout(sourceBufferIndices: [], leftBuffer: 0, leftChannel: 0, rightBuffer: 0, rightChannel: 1))
        k.setSettings(s, sampleRate: rate, loudness: loudness)
        return k
    }

    /// Gain in dB the kernel applies to a sine at `f`, once settled.
    static func gainDB(_ k: DSPKernel, _ f: Double) -> Double {
        let x = sine(f, 0.25, count: 48_000)
        let out = AudioUnitKernelTests.process(k, x, x).left
        return 20 * log10(Double(peak(out[24_000...])) / 0.25)
    }

    @Test func kernelPlaysTheShelvesWithTheirHeadroom() {
        let s = DSPSettings()
        let c = LoudnessCompensation(listeningPhon: 55, referencePhon: 80)
        let headroom = s.loudnessHeadroomDB(c, sampleRate: Self.rate)
        // Flat EQ: the headroom takes off what the shelves add at their peak.
        #expect(headroom < -c.lowGainDB + 0.5 && headroom > -c.lowGainDB - c.highGainDB - 0.5)
        for f in [40.0, 100, 1000, 12_000] {
            let expected = c.responseDB(at: f) + headroom
            let measured = Self.gainDB(Self.kernel(s, loudness: c), f)
            #expect(abs(measured - expected) < 0.3, "\(f) Hz: \(measured) dB, expected \(expected) dB")
            #expect(measured <= 0.05, "never a boost: \(f) Hz \(measured) dB")
        }
        // Off (the Audio Unit never passes one): the kernel leaves the signal alone.
        #expect(s.kernelParams(sampleRate: Self.rate).loudness.enabled == 0)
        #expect(abs(Self.gainDB(Self.kernel(s, loudness: nil), 40)) < 0.05)
    }

    @Test func automaticPreampCoversTheEQAndTheShelvesTogether() {
        // An EQ with its own 6 dB bass boost: the preamp already takes that off, so the
        // compensation only needs what it adds on top.
        let s = DSPSettings(bands: [EQBand(type: .lowShelf, frequency: 105, gain: 6, q: 0.7)])
        let c = LoudnessCompensation(listeningPhon: 60, referencePhon: 80)
        let headroom = s.loudnessHeadroomDB(c, sampleRate: Self.rate)
        #expect(headroom < 0 && headroom > -c.lowGainDB - c.highGainDB)
        let k = Self.kernel(s, loudness: c)
        for f in [30.0, 60, 1000, 10_000] {
            #expect(Self.gainDB(k, f) <= 0.05, "\(f) Hz")
        }
    }

    @Test func levelChangesRampWithoutClicks() {
        let k = Self.kernel(DSPSettings(), loudness: LoudnessCompensation(listeningPhon: 78, referencePhon: 80))
        let x = Self.sine(60, 0.2, count: 19_200)
        var out: [Float] = []
        // Settle, then jump to a much lower level and back off.
        out += AudioUnitKernelTests.process(k, Array(x[0..<4800]), Array(x[0..<4800])).left
        k.setSettings(DSPSettings(), sampleRate: Self.rate, loudness: LoudnessCompensation(listeningPhon: 30, referencePhon: 80))
        out += AudioUnitKernelTests.process(k, Array(x[4800..<9600]), Array(x[4800..<9600])).left
        k.setSettings(DSPSettings(), sampleRate: Self.rate, loudness: nil)
        out += AudioUnitKernelTests.process(k, Array(x[9600...]), Array(x[9600...])).left
        // A 60 Hz sine at 0.2 moves at most 0.0016 per sample; a gain jump would show as a step.
        var worst: Float = 0
        for i in 1..<out.count { worst = max(worst, abs(out[i] - out[i - 1])) }
        let at = (1..<out.count).max { abs(out[$0] - out[$0 - 1]) < abs(out[$1] - out[$1 - 1]) } ?? 0
        #expect(worst < 0.004, "largest step \(worst) at \(at)")
        let finite = out.allSatisfy { $0.isFinite }
        #expect(finite)
        // Switched off, it settles back to unity.
        let tail = Self.peak(out[(out.count - 2400)...])
        #expect(abs(tail - 0.2) < 0.003, "settled at \(tail)")
    }
}
