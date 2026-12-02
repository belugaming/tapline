import Foundation

/// How a subwoofer and the main speakers add up around the crossover, from three measurements
/// at the same microphone position: the subwoofer alone, the speakers alone and both together.
///
/// The together measurement is the reference for timing: separate runs may start a little apart
/// (two audio interfaces), so the analysis finds the offset at which the complex sum of the two
/// separate measurements matches the together one, then works with the sub as it was heard there.
public struct SubwooferIntegration: Sendable, Equatable {
    public struct Dip: Sendable, Equatable {
        public var frequency: Double
        /// How far the together measurement falls below the in-phase sum, dB.
        public var depthDB: Double
    }

    /// A change at the subwoofer that makes the two add up better.
    public struct Suggestion: Sendable, Equatable {
        public var invertPolarity: Bool
        /// Seconds. Positive: delay the subwoofer; negative: the subwoofer is late, so delay the
        /// speakers (or move the subwoofer closer).
        public var delay: Double
        /// The loss that would be left, dB (as `lossDB`).
        public var lossDB: Double
        /// The same change as a phase setting at the crossover, degrees later (0 ..< 360).
        public var phaseDegrees: Double
        /// The together response with the change, dB.
        public var predicted: [Double]
    }

    /// 20 – 300 Hz, 1/48 octave.
    public var frequencies: [Double]
    public var sub: [Double]
    public var mains: [Double]
    public var together: [Double]
    /// What the two would give if they were exactly in phase: the best case.
    public var inPhase: [Double]
    /// Where the subwoofer and the speakers are equally loud.
    public var crossover: Double
    /// How much the together measurement falls below the in-phase sum, averaged from half to
    /// twice the crossover frequency, dB. Around 0 when they add up well.
    public var lossDB: Double
    public var dip: Dip?
    /// The together measurement matches the sum of the separate ones (at some offset between the
    /// runs). Without that, nothing is said about timing.
    public var consistent: Bool
    /// Offset of the subwoofer-alone run against the others that the fit found, seconds.
    public var runOffset: Double
    /// How much later the subwoofer's sound arrives than the speakers' around the crossover,
    /// seconds, within half a period either way.
    public var subLag: Double?
    public var suggestion: Suggestion?

    /// The suggested change is worth making.
    public var needsChange: Bool {
        guard let suggestion else { return false }
        return lossDB - suggestion.lossDB >= 1
    }

    public static func analyze(sub subIR: RoomImpulse, mains mainsIR: RoomImpulse, together togetherIR: RoomImpulse) -> SubwooferIntegration? {
        let fs = subIR.sampleRate
        guard mainsIR.sampleRate == fs, togetherIR.sampleRate == fs, fs > 1000 else { return nil }
        let t0 = min(subIR.peakTime, mainsIR.peakTime, togetherIR.peakTime) - 0.02
        let length = Int(0.5 * fs)
        guard let fft = ComplexFFT(count: ComplexFFT.size(atLeast: 4 * length)) else { return nil }
        let n = fft.count
        let binHz = fs / Double(n)
        let grid = ImpulseDSP.logGrid(from: 20, to: 300, perOctave: 48)

        func spectrum(_ ir: RoomImpulse) -> [(re: Double, im: Double)] {
            let offset = Int(((t0 - ir.startTime) * fs).rounded())
            var re = [Double](repeating: 0, count: n), im = [Double](repeating: 0, count: n)
            let fade = length / 4
            for j in 0..<length {
                let i = offset + j
                guard i >= 0, i < ir.samples.count else { continue }
                var v = Double(ir.samples[i])
                if j >= length - fade { v *= 0.5 + 0.5 * cos(Double.pi * Double(j - (length - fade)) / Double(fade)) }
                re[j] = v
            }
            fft.transform(&re, &im)
            return grid.map { f in
                let k = min(n / 2, Int((f / binHz).rounded()))
                return (re[k], im[k])
            }
        }
        let s = spectrum(subIR), m = spectrum(mainsIR), b = spectrum(togetherIR)
        func db(_ c: (re: Double, im: Double)) -> Double { 20 * log10(max(hypot(c.re, c.im), 1e-12)) }
        let subDB = s.map(db), mainsDB = m.map(db), togetherDB = b.map(db)
        let inPhaseDB = grid.indices.map { 20 * log10(max(hypot(s[$0].re, s[$0].im) + hypot(m[$0].re, m[$0].im), 1e-12)) }

        // Crossover: where the speakers, rising, first reach the subwoofer (sixth-octave smoothed).
        let smoothSub = Smoothing.fractionalOctave(subDB, grid: grid) { _ in 1.0 / 6 }
        let smoothMains = Smoothing.fractionalOctave(mainsDB, grid: grid) { _ in 1.0 / 6 }
        var crossover = 80.0
        if let i = grid.indices.first(where: { grid[$0] >= 30 && grid[$0] <= 250 && smoothMains[$0] >= smoothSub[$0] }),
           grid.indices.contains(where: { $0 < i && smoothSub[$0] > smoothMains[$0] }) {
            crossover = grid[i]
        }
        let band = grid.indices.filter { grid[$0] >= crossover / 2 && grid[$0] <= crossover * 2 }
        guard band.count >= 8 else { return nil }

        func sum(polarity: Double, delay: Double) -> [(re: Double, im: Double)] {
            grid.indices.map { i in
                let w = -2 * Double.pi * grid[i] * delay
                let c = cos(w), sn = sin(w)
                let sr = polarity * (s[i].re * c - s[i].im * sn), si = polarity * (s[i].re * sn + s[i].im * c)
                return (m[i].re + sr, m[i].im + si)
            }
        }
        func loss(_ levels: [Double]) -> Double {
            band.reduce(0.0) { $0 + inPhaseDB[$1] - levels[$1] } / Double(band.count)
        }

        // The offset between the runs at which the separate measurements add up to the together one.
        var fit = (error: Double.infinity, polarity: 1.0, delay: 0.0)
        var atZero = Double.infinity
        for polarity in [1.0, -1.0] {
            for step in -400...400 {
                let delay = Double(step) * 0.00005
                let pred = sum(polarity: polarity, delay: delay).map(db)
                let error = sqrt(band.reduce(0.0) { $0 + pow(pred[$1] - togetherDB[$1], 2) } / Double(band.count))
                if error < fit.error { fit = (error, polarity, delay) }
                if polarity == 1, step == 0 { atZero = error }
            }
        }
        if atZero <= fit.error + 0.3 { fit = (atZero, 1, 0) }
        let consistent = fit.error <= 2

        let measuredLoss = loss(togetherDB)
        let gap = grid.indices.map { inPhaseDB[$0] - togetherDB[$0] }
        let smoothGap = Smoothing.fractionalOctave(gap, grid: grid) { _ in 1.0 / 12 }
        var dip: Dip?
        if let worst = band.max(by: { smoothGap[$0] < smoothGap[$1] }), smoothGap[worst] >= 6 {
            dip = Dip(frequency: grid[worst], depthDB: smoothGap[worst])
        }

        var result = SubwooferIntegration(frequencies: grid, sub: subDB, mains: mainsDB, together: togetherDB, inPhase: inPhaseDB,
                                          crossover: crossover, lossDB: measuredLoss, dip: dip, consistent: consistent,
                                          runOffset: fit.delay, subLag: nil, suggestion: nil)
        guard consistent else { return result }

        // Changes, on top of the subwoofer as it was heard in the together run.
        func change(invert: Bool, delay: Double) -> [Double] {
            sum(polarity: fit.polarity * (invert ? -1 : 1), delay: fit.delay + delay).map(db)
        }
        let period = 1 / crossover
        var lag = (loss: Double.infinity, delay: 0.0)
        for step in Int(-period / 2 / 0.0001)...Int(period / 2 / 0.0001) {
            let d = Double(step) * 0.0001
            let l = loss(change(invert: false, delay: d))
            if l < lag.loss { lag = (l, d) }
        }
        result.subLag = -lag.delay

        var options: [(invert: Bool, delay: Double, loss: Double)] = []
        for invert in [false, true] {
            for step in -100...150 {
                let d = Double(step) * 0.0001
                options.append((invert, d, loss(change(invert: invert, delay: d))))
            }
        }
        let best = options.map(\.loss).min() ?? measuredLoss
        // The simplest of the near-best: little delay, delaying the subwoofer rather than the speakers.
        func cost(_ o: (invert: Bool, delay: Double, loss: Double)) -> Double {
            (o.delay >= 0 ? o.delay : 2 * -o.delay) * 1000 + (o.invert ? 0.5 : 0)
        }
        if let pick = options.filter({ $0.loss <= best + 0.3 }).min(by: { cost($0) < cost($1) }) {
            var phase = (pick.invert ? 180 : 0) + pick.delay * crossover * 360
            phase = phase.truncatingRemainder(dividingBy: 360)
            if phase < 0 { phase += 360 }
            result.suggestion = Suggestion(invertPolarity: pick.invert, delay: pick.delay, lossDB: pick.loss,
                                           phaseDegrees: phase, predicted: change(invert: pick.invert, delay: pick.delay))
        }
        return result
    }
}
