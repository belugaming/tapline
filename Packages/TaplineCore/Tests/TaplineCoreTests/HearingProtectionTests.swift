import Foundation
import Testing
@testable import TaplineCore
import TaplineDSP

enum TestSignals {
    static let rate = 48_000.0

    /// Pink noise (Paul Kellet's filter) at about `dbfs` RMS (AES17), deterministic.
    static func pink(_ count: Int, dbfs: Double, seed: UInt64 = 1) -> [Float] {
        var state = seed
        var b = [Double](repeating: 0, count: 7)
        var out = [Double](repeating: 0, count: count)
        for i in 0..<count {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let w = Double(Int64(bitPattern: state >> 11) & 0xFFFFF) / Double(0xFFFFF) * 2 - 1
            b[0] = 0.99886 * b[0] + w * 0.0555179
            b[1] = 0.99332 * b[1] + w * 0.0750759
            b[2] = 0.96900 * b[2] + w * 0.1538520
            b[3] = 0.86650 * b[3] + w * 0.3104856
            b[4] = 0.55000 * b[4] + w * 0.5329522
            b[5] = -0.7616 * b[5] - w * 0.0168980
            out[i] = b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + w * 0.5362
            b[6] = w * 0.115926
        }
        let ms = out.reduce(0) { $0 + $1 * $1 } / Double(count)
        let scale = sqrt(DigitalLevel.meanSquare(dbfs: dbfs) / ms)
        return out.map { Float($0 * scale) }
    }

    static func sine(_ f: Double, dbfs: Double, count: Int, phase: Int = 0) -> [Float] {
        let a = pow(10, dbfs / 20)
        return (0..<count).map { Float(a * sin(2 * .pi * f * Double($0 + phase) / rate)) }
    }

    /// A piano-like note every `period` seconds: harmonics of `f0` falling as 1/n^2, each
    /// decaying faster the higher it is.
    static func piano(_ count: Int, f0: Double = 262, period: Double = 1, peakDBFS: Double = -10) -> [Float] {
        let a = pow(10, peakDBFS / 20) / 1.6
        let p = Int(period * rate)
        return (0..<count).map { i in
            let t = Double(i % p) / rate
            var x = 0.0
            for n in 1...24 {
                let f = f0 * Double(n)
                guard f < 20_000 else { break }
                x += sin(2 * .pi * f * t) / Double(n * n) * exp(-t * (1.5 + 0.6 * Double(n)))
            }
            return Float(a * x * min(1, t * rate / 48))
        }
    }

    static func rmsDBFS(_ x: ArraySlice<Float>) -> Double {
        DigitalLevel.dbfs(meanSquare: x.reduce(0) { $0 + Double($1) * Double($1) } / Double(max(x.count, 1)))
    }
}

@Suite struct SPLEstimateTests {
    @Test func sensitivityInVolts() {
        // 100 dB SPL/V with 1.25 V at full scale: 101.9 dB SPL for a full-scale sine.
        let c = SPLCalibration(method: .specs, sensitivity: 100, sensitivityUnit: .perVolt, outputVolts: 1.25)
        #expect(abs(c.fullScaleSPL! - 101.94) < 0.01)
        #expect(abs(c.spl(levelDBFS: -20, volumeDB: -10)! - 71.94) < 0.01)
        #expect(abs(c.spl(levelDBFS: -20, volumeDB: nil)! - 81.94) < 0.01)
    }

    @Test func sensitivityInMilliwatts() {
        // 1 V into 32 Ω is 31.25 mW: +14.95 dB over 1 mW.
        let c = SPLCalibration(method: .specs, sensitivity: 100, sensitivityUnit: .perMilliwatt, impedanceOhms: 32, outputVolts: 1)
        #expect(abs(c.fullScaleSPL! - 114.95) < 0.01)
    }

    @Test func measuredWithThePhone() {
        // A -20 dBFS tone read as 78 dB SPL with the volume at -12 dB: full scale at full volume is 110.
        let c = SPLCalibration(method: .measured, toneDBFS: -20, measuredSPL: 78, volumeDBAtCalibration: -12)
        #expect(abs(c.fullScaleSPL! - 110) < 1e-9)
        #expect(abs(c.spl(levelDBFS: -20, volumeDB: -12)! - 78) < 1e-9)
        #expect(abs(c.spl(levelDBFS: -20, volumeDB: -6)! - 84) < 1e-9)
        // A DAC with a knob: valid at the knob position only, no volume term.
        let knob = SPLCalibration(method: .measured, toneDBFS: -20, measuredSPL: 78)
        #expect(knob.spl(levelDBFS: -10, volumeDB: nil) == 88)
        #expect(c.uncertaintyDB > SPLCalibration().uncertaintyDB)
    }

    @Test func implausibleCalibrationProtectsNothing() {
        let bad = SPLCalibration(method: .specs, sensitivity: 5, outputVolts: 1)
        #expect(!bad.isValid && bad.fullScaleSPL == nil && bad.digitalCeiling(spl: 100, volumeDB: nil) == nil)
        var s = HearingProtectionSettings()
        s.ceilingEnabled = true
        s.sustainedEnabled = true
        #expect(ProtectionParams(s, volumeDB: nil, attenuationDB: -6).ceiling == nil)
        #expect(ProtectionParams(s, volumeDB: nil, attenuationDB: -6).attenuationDB == 0)
        s.calibration = bad
        #expect(ProtectionParams(s, volumeDB: nil, attenuationDB: 0).ceiling == nil)
        #expect(!s.isCalibrated)
    }

    @Test func ceilingConversion() {
        let c = SPLCalibration(method: .measured, toneDBFS: 0, measuredSPL: 120, volumeDBAtCalibration: 0)
        #expect(abs(c.digitalCeiling(spl: 100, volumeDB: 0)! - 0.1) < 1e-9)
        // Turned down 10 dB: the same SPL allows 10 dB more digital level.
        #expect(abs(c.digitalCeiling(spl: 100, volumeDB: -10)! - pow(10, -0.5)) < 1e-9)
        // Never above full scale, never below -60 dBFS: it only ever lowers the limiter.
        #expect(c.digitalCeiling(spl: 130, volumeDB: 0) == 1)
        #expect(abs(c.digitalCeiling(spl: 20, volumeDB: 0)! - 0.001) < 1e-12)
        // The kernel's ceiling: the lower of the user's and the protection's, limiter on.
        var settings = DSPSettings()
        settings.effects.limiterEnabled = false
        let p = settings.kernelParams(sampleRate: 48_000, protection: ProtectionParams(ceiling: 0.1))
        #expect(p.limiter_enabled == 1 && abs(p.limiter_ceiling - 0.1) < 1e-7)
        settings.effects.limiterEnabled = true
        settings.effects.limiterCeilingDB = -6
        #expect(abs(settings.kernelParams(sampleRate: 48_000, protection: ProtectionParams(ceiling: 0.1)).limiter_ceiling - 0.1) < 1e-7)
        #expect(abs(settings.kernelParams(sampleRate: 48_000, protection: ProtectionParams(ceiling: 1)).limiter_ceiling - Float(dbToLinear(-6))) < 1e-7)
    }
}

@Suite struct AWeightingTests {
    @Test func analogCurveMatchesTheStandardTable() {
        // IEC 61672-1 Table 3, rounded to 0.1 dB.
        let table: [(Double, Double)] = [(31.5, -39.4), (100, -19.1), (1000, 0), (4000, 1.0), (10_000, -2.5)]
        for (f, db) in table {
            #expect(abs(AWeighting.gainDB(at: f) - db) < 0.15, "\(f) Hz")
        }
    }

    /// The kernel's level meter: A-weighted, in dBFS (sine = its own level at 1 kHz).
    @Test(arguments: [100.0, 1000, 4000, 8000])
    func kernelMeterIsAWeighted(frequency: Double) {
        let k = DSPKernel()
        k.configure(sampleRate: TestSignals.rate, layout: KernelLayout(sourceBufferIndices: [], leftBuffer: 0, leftChannel: 0, rightBuffer: 0, rightChannel: 1))
        k.setSettings(DSPSettings(), sampleRate: TestSignals.rate, protection: ProtectionParams(levelMeter: true))
        let x = TestSignals.sine(frequency, dbfs: -20, count: 24_000)
        _ = AudioUnitKernelTests.process(k, x, x)
        let first = k.readMeters(sourceCount: 0)
        _ = AudioUnitKernelTests.process(k, TestSignals.sine(frequency, dbfs: -20, count: 24_000, phase: 24_000), TestSignals.sine(frequency, dbfs: -20, count: 24_000, phase: 24_000))
        let second = k.readMeters(sourceCount: 0)
        let ms = (second.levelEnergyL - first.levelEnergyL) / Double(second.levelSamples - first.levelSamples)
        let level = DigitalLevel.dbfs(meanSquare: ms)
        // The bilinear transform falls a little short at the top: within 0.8 dB at 8 kHz.
        #expect(abs(level - (-20 + AWeighting.gainDB(at: frequency))) < (frequency > 5000 ? 0.8 : 0.3), "\(frequency) Hz: \(level)")
    }

    @Test func shortTermLevelAveragesTheLastSecond() {
        var s = ShortTermLevel(window: 1)
        #expect(s.ingest(energyL: 0, energyR: 0, samples: 0, sampleRate: 1000) == nil)
        _ = s.ingest(energyL: 100, energyR: 50, samples: 1000, sampleRate: 1000)   // 0.1
        let ms = s.ingest(energyL: 110, energyR: 60, samples: 2000, sampleRate: 1000)  // 0.01: the old second drops out
        #expect(abs(ms! - 0.01) < 1e-12)
    }
}

@Suite struct NoiseDoseTests {
    let cal = Calendar(identifier: .gregorian)
    var noon: Date { cal.date(from: DateComponents(timeZone: .current, year: 2026, month: 12, day: 1, hour: 12))! }

    @Test func eightHoursAt85IsTheDailyAllowance() {
        var d = NoiseDose(date: noon, calendar: cal)
        for i in 0..<(8 * 60) { d.add(levelDBA: 85, seconds: 60, at: noon.addingTimeInterval(Double(i)), calendar: cal) }
        #expect(abs(d.percent - 100) < 1e-9)
        // 3 dB more halves the time: 4 hours at 88, 15 minutes at 100.
        #expect(abs(NoiseDose.allowedSeconds(levelDBA: 88) - 4 * 3600) < 1e-6)
        #expect(abs(NoiseDose.allowedSeconds(levelDBA: 100) - 15 * 60) < 1e-6)
    }

    @Test func quietListeningDoesNotCountAndMidnightResets() {
        var d = NoiseDose(date: noon, calendar: cal)
        d.add(levelDBA: 75, seconds: 3600, at: noon, calendar: cal)
        #expect(d.percent == 0)
        d.add(levelDBA: 94, seconds: 60, at: noon, calendar: cal)   // 1 h allowed: 1.667 %
        #expect(abs(d.percent - 100.0 / 60) < 1e-9)
        let tomorrow = noon.addingTimeInterval(13 * 3600)
        #expect(d.percent(at: tomorrow, calendar: cal) == 0)
        d.add(levelDBA: 85, seconds: 60, at: tomorrow, calendar: cal)
        #expect(d.day == NoiseDose.dayKey(tomorrow, calendar: cal))
        #expect(abs(d.percent - 100.0 / 480) < 1e-9)
        let back = try? JSONDecoder().decode(NoiseDose.self, from: JSONEncoder().encode(d))
        #expect(back == d)
    }
}

@Suite struct SustainedGuardTests {
    @Test func turnsDownGentlyToTheThresholdAndBackUp() {
        var g = SustainedLevelGuard(thresholdDBA: 90)
        var started = 0
        // Five minutes at 96 dB(A) before the guard (what is measured is after it).
        for _ in 0..<(5 * 60 * 4) {
            if g.update(levelDBA: 96 + g.attenuationDB, seconds: 0.25) { started += 1 }
        }
        #expect(started == 1)
        #expect(abs(g.attenuationDB + 6) < 0.3, "\(g.attenuationDB)")
        // Never faster than 0.5 dB/s, never deeper than 12 dB.
        var g2 = SustainedLevelGuard(thresholdDBA: 80)
        var last = 0.0
        for _ in 0..<(3 * 60 * 4) {
            _ = g2.update(levelDBA: 110 + g2.attenuationDB, seconds: 0.25)
            #expect(last - g2.attenuationDB <= 0.125 + 1e-9)
            last = g2.attenuationDB
        }
        #expect(g2.attenuationDB == -SustainedLevelGuard.maxAttenuationDB)
        // Quiet again: back to 0 within a few minutes.
        for _ in 0..<(4 * 60 * 4) { _ = g.update(levelDBA: 70 + g.attenuationDB, seconds: 0.25) }
        #expect(g.attenuationDB == 0)
    }
}

@Suite struct NotificationThrottleTests {
    @Test func oneNotificationPerKindAndRepeatsMerge() {
        var t = NotificationThrottle(interval: 30)
        let t0 = Date(timeIntervalSince1970: 1000)
        #expect(t.event("spike", at: t0) == 0)
        #expect(t.event("tonal", at: t0) == 0)            // another kind is independent
        #expect(t.event("spike", at: t0 + 5) == nil)
        #expect(t.event("spike", at: t0 + 10) == nil)
        #expect(t.due(at: t0 + 20).isEmpty)
        // The next one after the interval mentions the two it held back.
        #expect(t.event("spike", at: t0 + 31) == 2)
        #expect(t.event("spike", at: t0 + 40) == nil)
        // Nothing new: the held one goes out as a summary once the interval is over.
        let due = t.due(at: t0 + 62)
        #expect(due.count == 1 && due[0].kind == "spike" && due[0].count == 1 && due[0].since == t0 + 40)
        #expect(t.due(at: t0 + 200).isEmpty)
        #expect(t.event("spike", at: t0 + 70) == nil)    // the summary counts as a notification
        #expect(t.event("spike", at: t0 + 93) == 1)
    }
}

@Suite struct TrebleGuardTests {
    static let rate = TestSignals.rate

    static func kernel(_ sensitivity: TrebleGuardSensitivity = .medium) -> DSPKernel {
        let k = DSPKernel()
        k.configure(sampleRate: rate, layout: KernelLayout(sourceBufferIndices: [], leftBuffer: 0, leftChannel: 0, rightBuffer: 0, rightChannel: 1))
        var s = DSPSettings()
        s.effects.limiterEnabled = false
        k.setSettings(s, sampleRate: rate, protection: ProtectionParams(trebleGuard: sensitivity))
        return k
    }

    /// Runs `x` through the guard and returns the output and the deepest cut it reported.
    static func run(_ k: DSPKernel, _ x: [Float]) -> ([Float], Float, UInt32) {
        let before = k.readMeters(sourceCount: 0)
        let out = AudioUnitKernelTests.process(k, x, x).left
        let m = k.readMeters(sourceCount: 0)
        return (out, m.trebleGuardReductionDB, m.trebleGuardSpikes - before.trebleGuardSpikes)
    }

    @Test func idleOnPinkNoiseWithTransients() {
        var x = TestSignals.pink(Int(6 * Self.rate), dbfs: -24)
        // Broadband hits 12 dB louder, 30 ms each, twice a second.
        for start in stride(from: Int(Self.rate), to: x.count, by: Int(Self.rate / 2)) {
            for i in start..<min(start + 1440, x.count) { x[i] *= 4 }
        }
        let (out, cut, spikes) = Self.run(Self.kernel(), x)
        #expect(spikes == 0 && cut < 0.5, "cut \(cut) dB, \(spikes) spikes")
        // Idle, the split changes nothing in level.
        #expect(abs(TestSignals.rmsDBFS(out[48_000...]) - TestSignals.rmsDBFS(x[48_000...])) < 0.1)
    }

    @Test func idleOnPianoNotes() {
        let x = TestSignals.piano(Int(6 * Self.rate))
        let (_, cut, spikes) = Self.run(Self.kernel(.high), x)
        #expect(spikes == 0 && cut < 0.5, "cut \(cut) dB, \(spikes) spikes")
        let detector = TonalDetector()
        for start in stride(from: 4096, through: x.count, by: 4800) {
            detector.update(detector.analyze(Array(x[(start - 4096)..<start]), sampleRate: Self.rate), seconds: 0.1, sensitivity: .high)
            #expect(detector.cutDB == 0)
        }
    }

    @Test func catchesALoudTrebleBurst() {
        let music = TestSignals.pink(Int(4 * Self.rate), dbfs: -24)
        var x = music
        // A 3 kHz burst 15 dB above the music, 200 ms.
        let burst = TestSignals.sine(3000, dbfs: -9, count: 9600)
        let at = Int(3 * Self.rate)
        for i in 0..<burst.count { x[at + i] += burst[i] }
        let (out, cut, spikes) = Self.run(Self.kernel(), x)
        #expect(spikes >= 1 && cut > 10, "cut \(cut) dB, \(spikes) spikes")
        // Within milliseconds: from 5 ms in, the burst plays at least 10 dB lower.
        let lookahead = Int(0.0015 * Self.rate)
        let held = TestSignals.rmsDBFS(out[(at + lookahead + 240)..<(at + lookahead + 9600)])
        #expect(held < -9 - 10 + 1, "burst at \(held) dBFS")
        // Never a boost, and the music around it plays on.
        #expect(abs(TestSignals.rmsDBFS(out[48_000..<at]) - TestSignals.rmsDBFS(x[48_000..<at])) < 0.2)
    }

    @Test func catchesASteadyToneOverMusic() {
        let k = Self.kernel()
        let detector = TonalDetector()
        let n = Int(4 * Self.rate)
        let music = TestSignals.pink(n, dbfs: -24)
        let tone = TestSignals.sine(4000, dbfs: -24, count: n)
        var x = music
        for i in Int(Self.rate)..<n { x[i] += tone[i] }
        var cut = 0.0
        var out: [Float] = []
        // As the app does: the detector reads the input every 100 ms and hands the kernel its cut.
        for start in stride(from: 0, to: n, by: 4800) {
            let chunk = Array(x[start..<start + 4800])
            out += AudioUnitKernelTests.process(k, chunk, chunk).left
            if start + 4800 >= 4096 {
                cut = detector.update(detector.analyze(Array(x[(start + 4800 - 4096)..<(start + 4800)]), sampleRate: Self.rate), seconds: 0.1, sensitivity: .medium)
                k.setTrebleGuardTonalCut(cut)
            }
        }
        #expect(cut <= -6, "cut \(cut)")
        #expect(abs(detector.tone!.frequency - 4000) < 20)
        // The tone ends up at least 6 dB down in the output.
        let detectorOut = TonalDetector()
        let reading = detectorOut.analyze(Array(out.suffix(4096)), sampleRate: Self.rate)!
        let readingIn = detectorOut.analyze(Array(x.suffix(4096)), sampleRate: Self.rate)!
        #expect(readingIn.levelDBFS - reading.levelDBFS > 5, "\(readingIn.levelDBFS) -> \(reading.levelDBFS)")
    }

    @Test func absoluteCapHoldsTheBand() {
        let k = DSPKernel()
        k.configure(sampleRate: Self.rate, layout: KernelLayout(sourceBufferIndices: [], leftBuffer: 0, leftChannel: 0, rightBuffer: 0, rightChannel: 1))
        k.setSettings(DSPSettings(), sampleRate: Self.rate, protection: ProtectionParams(trebleGuard: .low, trebleCapDBFS: -20))
        let x = TestSignals.sine(5000, dbfs: -6, count: 48_000)
        let out = AudioUnitKernelTests.process(k, x, x).left
        let level = TestSignals.rmsDBFS(out[24_000...])
        // About the cap: the split's other bands leak a little of a tone near their edges.
        #expect(level < -18 && level > -21.5, "\(level)")
        #expect(k.readMeters(sourceCount: 0).trebleGuardCaps >= 1)
    }
}

@Suite struct ProtectionLimiterTests {
    /// The limiter at a hearing-protection ceiling clamps a sudden +20 dB burst to it.
    @Test func clampsASuddenBurstToTheCeiling() {
        let rate = TestSignals.rate
        let cal = SPLCalibration(method: .measured, toneDBFS: -20, measuredSPL: 90, volumeDBAtCalibration: 0)  // 0 dBFS = 110 dB SPL
        var hp = HearingProtectionSettings()
        hp.calibration = cal
        hp.ceilingEnabled = true
        hp.ceilingSPL = 95
        let protection = ProtectionParams(hp, volumeDB: 0, attenuationDB: 0)
        let ceiling = protection.ceiling!
        #expect(abs(ceiling - pow(10, -15.0 / 20)) < 1e-9)
        let k = DSPKernel()
        k.configure(sampleRate: rate, layout: KernelLayout(sourceBufferIndices: [], leftBuffer: 0, leftChannel: 0, rightBuffer: 0, rightChannel: 1))
        var s = DSPSettings()
        s.effects.limiterEnabled = false   // protection switches it on anyway
        k.setSettings(s, sampleRate: rate, protection: protection)
        var x = TestSignals.sine(1000, dbfs: -24, count: 48_000)
        for i in 24_000..<36_000 { x[i] *= 10 }   // +20 dB: peaks at -4 dBFS
        let out = AudioUnitKernelTests.process(k, x, x).left
        let peak = out.reduce(0) { max($0, abs($1)) }
        #expect(Double(peak) <= ceiling * 1.0001, "peak \(peak), ceiling \(ceiling)")
        #expect(k.readMeters(sourceCount: 0).gainReductionDB > 5)
        // The quiet part is untouched: no boost, no cut.
        let quiet = out[2000..<20_000].reduce(0) { max($0, abs($1)) }
        #expect(abs(Double(quiet) - pow(10, -24.0 / 20)) < 0.002)
    }
}
