import Foundation
import Testing
@testable import TaplineCore

// Synthetic impulse responses with known decay, reflections and timing.

private let fs = 48_000.0

/// Deterministic, roughly Gaussian noise.
private struct Noise {
    var state: UInt64
    mutating func next() -> Double {
        var sum = 0.0
        for _ in 0..<4 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            sum += Double(state >> 11) / Double(1 << 53) - 0.5
        }
        return sum * sqrt(3)
    }
}

/// `seconds` long, the direct sound (a unit impulse) `pre` seconds in.
private func emptyIR(seconds: Double = 1.4, pre: Double = 0.1) -> (samples: [Double], peak: Int) {
    ([Double](repeating: 0, count: Int(seconds * fs)), Int(pre * fs))
}

/// A diffuse tail: noise dying away by 60 dB in `rt60` seconds, over a steady noise floor.
private func diffuseTail(rt60: Double, level: Double, floor: Double = 1e-6, seed: UInt64 = 1) -> [Double] {
    var (x, p) = emptyIR()
    var noise = Noise(state: seed)
    for i in x.indices {
        var v = floor * noise.next()
        if i > p { v += level * noise.next() * pow(10, -3 * Double(i - p) / fs / rt60) }
        x[i] = v
    }
    x[p] += 1
    return x
}

private func impulse(_ x: [Double], startTime: Double = 0) -> RoomImpulse {
    RoomImpulse(samples: x.map(Float.init), sampleRate: fs, startTime: startTime)
}

/// Linkwitz-Riley 4th order (two Butterworth biquads) on `x`.
private func linkwitzRiley(_ x: [Double], type: FilterType, frequency: Double) -> [Double] {
    let c = BiquadCoefficients.design(type: type, frequency: frequency, gainDB: 0, q: 1 / sqrt(2), sampleRate: fs)
    var y = x
    for _ in 0..<2 {
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        for i in y.indices {
            let x0 = y[i]
            let out = c.b0 * x0 + c.b1 * x1 + c.b2 * x2 - c.a1 * y1 - c.a2 * y2
            x2 = x1; x1 = x0; y2 = y1; y1 = out
            y[i] = out
        }
    }
    return y
}

@Suite("Room acoustics")
struct RoomAcousticsTests {
    // MARK: Decay

    @Test func reverberationTimePerOctave() throws {
        // One noise tail is a random signal: its decay in a narrow low band wanders by 10 to 20 %
        // (as in a real room). The mean over several gives the method's own accuracy.
        let runs = try (1...16).map { seed in try #require(RoomDecay.analyze(impulse(diffuseTail(rt60: 0.4, level: 0.05, seed: UInt64(seed))))) }
        for run in runs { #expect(run.bands.map(\.centre) == RoomDecay.octaveCentres) }
        for (b, centre) in RoomDecay.octaveCentres.enumerated() {
            let t30 = try runs.map { try #require($0.bands[b].t30, "T30 at \(centre) Hz") }
            let t20 = try runs.map { try #require($0.bands[b].t20, "T20 at \(centre) Hz") }
            let mean30 = t30.reduce(0, +) / Double(runs.count), mean20 = t20.reduce(0, +) / Double(runs.count)
            let tolerance = centre < 100 ? 0.12 : (centre < 200 ? 0.07 : 0.04)
            #expect(abs(mean30 / 0.4 - 1) < tolerance, "T30 at \(centre) Hz: \(t30)")
            #expect(abs(mean20 / 0.4 - 1) < (centre < 100 ? 0.2 : tolerance + 0.03), "T20 at \(centre) Hz: \(t20)")
        }
        let rooms = try runs.map { try #require($0.roomDecayTime) }
        #expect(abs(rooms.reduce(0, +) / Double(rooms.count) - 0.4) < 0.02, "\(rooms)")
    }

    @Test func noisyMeasurementGivesNoT30() throws {
        // The noise floor only 30 dB under the tail's start: not enough range for T30.
        let decay = try #require(RoomDecay.analyze(impulse(diffuseTail(rt60: 0.4, level: 0.05, floor: 0.05 * 0.03))))
        let band = try #require(decay.bands.first { $0.centre == 1000 })
        #expect(band.t30 == nil)
    }

    @Test func ringingModeStandsOut() throws {
        var x = diffuseTail(rt60: 0.25, level: 0.05, seed: 3)
        let p = Int(0.1 * fs)
        for i in p..<x.count {
            let t = Double(i - p) / fs
            x[i] += 0.3 * sin(2 * Double.pi * 52 * t) * pow(10, -3 * t / 0.41)
        }
        let decay = try #require(RoomDecay.analyze(impulse(x)))
        let mode = try #require(decay.modes.first)
        #expect(abs(mode.frequency - 52) < 2, "\(mode.frequency) Hz")
        #expect(abs(mode.decayTime - 0.41) < 0.05, "\(mode.decayTime) s")
        let room = try #require(decay.roomDecayTime)
        #expect(abs(room - 0.25) < 0.03, "room \(room) s")
        #expect(decay.ringingModes().count == 1)
        #expect(decay.ringingModes().first?.frequency == mode.frequency)

        // The waterfall: 52 Hz is still loud after 300 ms while the rest has died away.
        let w = decay.waterfall
        let late = try #require(w.times.firstIndex { $0 >= 0.3 })
        let at52 = try #require(w.frequencies.indices.min { abs(w.frequencies[$0] - 52) < abs(w.frequencies[$1] - 52) })
        let at150 = try #require(w.frequencies.indices.min { abs(w.frequencies[$0] - 150) < abs(w.frequencies[$1] - 150) })
        #expect(w.levels[late][at52] - w.levels[late][at150] > 20)
    }

    // MARK: Reflections

    @Test func earlyReflectionsFromDelayedCopies() throws {
        var (x, p) = emptyIR(seconds: 0.5)
        x[p] = 1
        x[p + Int(0.002 * fs)] = 0.5       // −6 dB, 2 ms: 0.69 m farther
        x[p + Int(0.0065 * fs)] = 0.18     // −15 dB, 6.5 ms
        var noise = Noise(state: 9)
        for i in x.indices { x[i] += 1e-5 * noise.next() }
        let etc = try #require(EarlyReflections.analyze(impulse(x)))
        #expect(etc.reflections.count == 2)
        let first = try #require(etc.reflections.first)
        #expect(abs(first.delay - 0.002) < 0.00005)
        #expect(abs(first.levelDB + 6.02) < 1)
        #expect(abs(first.extraPath - 0.686) < 0.02)
        #expect(first.isStrong)
        #expect(EarlyReflections.likelySurface(extraPath: first.extraPath) == .nearby)
        let second = try #require(etc.reflections.last)
        #expect(abs(second.delay - 0.0065) < 0.00005)
        #expect(abs(second.levelDB + 14.9) < 1)
        #expect(!second.isStrong)
        #expect(etc.strong.count == 1)
        #expect(etc.times.first ?? 0 < 0 && etc.times.last ?? 0 > 0.02)
        #expect(etc.levels.max() ?? -99 > -0.1)
    }

    @Test func impulseSegmentKeepsTiming() throws {
        var x = [Float](repeating: 0, count: 200_000)
        x[100_000] = 1
        let ir = try #require(RoomImpulse.segment(of: x, sampleRate: fs, zero: 99_520))
        #expect(abs(ir.peakTime - 0.01) < 1e-9)
        #expect(ir.samples.count == Int(1.3 * fs))
    }

    // MARK: Subwoofer

    /// Speakers high-passed and subwoofer low-passed at 85 Hz (Linkwitz-Riley), both 3 ms away.
    private func subAndMains(subDelay: Double = 0, invert: Bool = false) -> (sub: [Double], mains: [Double], together: [Double]) {
        var (direct, p) = emptyIR(seconds: 1.4)
        direct[p + Int(0.003 * fs)] = 1
        var delayed = [Double](repeating: 0, count: direct.count)
        delayed[p + Int((0.003 + subDelay) * fs)] = invert ? -1 : 1
        let mains = linkwitzRiley(direct, type: .highPass, frequency: 85)
        let sub = linkwitzRiley(delayed, type: .lowPass, frequency: 85)
        return (sub, mains, zip(sub, mains).map(+))
    }

    @Test func alignedSubwooferAddsUp() throws {
        let s = subAndMains()
        let check = try #require(SubwooferIntegration.analyze(sub: impulse(s.sub), mains: impulse(s.mains), together: impulse(s.together)))
        #expect(abs(check.crossover - 85) < 5)
        #expect(check.consistent)
        #expect(check.lossDB < 0.5)
        #expect(check.dip == nil)
        #expect(abs(check.subLag ?? 1) < 0.0003)
        #expect(!check.needsChange)
    }

    @Test func invertedSubwooferCancels() throws {
        let s = subAndMains(invert: true)
        let check = try #require(SubwooferIntegration.analyze(sub: impulse(s.sub), mains: impulse(s.mains), together: impulse(s.together)))
        #expect(check.consistent)
        #expect(check.lossDB > 4)
        let dip = try #require(check.dip)
        #expect(abs(dip.frequency / 85 - 1) < 0.15, "\(dip.frequency) Hz")
        #expect(dip.depthDB > 15)
        let suggestion = try #require(check.suggestion)
        #expect(suggestion.invertPolarity)
        #expect(abs(suggestion.delay) < 0.0005)
        #expect(suggestion.lossDB < 0.5)
        #expect(check.needsChange)
    }

    @Test func lateSubwooferIsFound() throws {
        let s = subAndMains(subDelay: 0.004)
        let check = try #require(SubwooferIntegration.analyze(sub: impulse(s.sub), mains: impulse(s.mains), together: impulse(s.together)))
        #expect(check.consistent)
        #expect(abs((check.subLag ?? 0) - 0.004) < 0.0004, "lag \(check.subLag ?? 0)")
        #expect(check.lossDB > 1.5)
        let suggestion = try #require(check.suggestion)
        #expect(suggestion.lossDB < 1)
        #expect(check.needsChange)
    }

    @Test func runsStartingApartAreRealigned() throws {
        // The subwoofer-alone run started 3 ms later than the others (its IR reads 3 ms early),
        // so its timing only comes from the together run.
        let s = subAndMains(subDelay: 0.004)
        let check = try #require(SubwooferIntegration.analyze(sub: impulse(s.sub, startTime: -0.003), mains: impulse(s.mains), together: impulse(s.together)))
        #expect(check.consistent)
        #expect(abs(check.runOffset - 0.003) < 0.0002, "offset \(check.runOffset)")
        #expect(abs((check.subLag ?? 0) - 0.004) < 0.0004)
    }

    @Test func mismatchedRunsSayNothingAboutTiming() throws {
        // The together run is not the sum of the other two (the level changed in between).
        let s = subAndMains()
        let louder = s.sub.map { $0 * 3 }
        let together = zip(louder, s.mains).map(+)
        let check = try #require(SubwooferIntegration.analyze(sub: impulse(s.sub), mains: impulse(s.mains), together: impulse(together)))
        #expect(!check.consistent)
        #expect(check.subLag == nil)
        #expect(check.suggestion == nil)
    }
}
