import Foundation

/// How the room lets sound die away: a low-frequency waterfall (cumulative spectral decay),
/// the decay time of each resonance, and reverberation time per octave band (Schroeder
/// backward integration, T20 / T30).
public struct RoomDecay: Sendable, Equatable {
    /// Level over time from 20 to 300 Hz. Each slice is a 200 ms Hann window centred `times`
    /// after the direct sound, so the first slices still include the direct sound.
    public struct Waterfall: Sendable, Equatable {
        public var frequencies: [Double]
        /// Seconds after the direct sound.
        public var times: [Double]
        /// `levels[time][frequency]`, dB relative to the loudest point.
        public var levels: [[Double]]
    }

    /// A resonance that keeps ringing after the sound has stopped.
    public struct Mode: Sendable, Equatable {
        public var frequency: Double
        /// Time to die away by 60 dB, seconds.
        public var decayTime: Double
        /// Level 100 ms after the direct sound, dB relative to the waterfall's loudest point.
        public var levelDB: Double
    }

    /// Reverberation time of one octave band, seconds. Nil where the measurement's dynamic
    /// range (signal over noise in that band) is too small for it.
    public struct Band: Sendable, Equatable {
        public var centre: Double
        public var t20: Double?
        public var t30: Double?
        public var rt60: Double? { t30 ?? t20 }
    }

    public var waterfall: Waterfall
    /// Longest decay first.
    public var modes: [Mode]
    public var bands: [Band]

    public static let octaveCentres: [Double] = [63, 125, 250, 500, 1000, 2000, 4000]

    /// The room's typical decay: the median RT60 of the 125 Hz – 2 kHz bands.
    public var roomDecayTime: Double? {
        let values = bands.filter { $0.centre >= 125 && $0.centre <= 2000 }.compactMap(\.rt60).sorted()
        guard !values.isEmpty else { return nil }
        return values.count % 2 == 1 ? values[values.count / 2] : (values[values.count / 2 - 1] + values[values.count / 2]) / 2
    }

    /// Resonances ringing at least `factor` times as long as the room as a whole, longest first.
    public func ringingModes(factor: Double = 1.5) -> [Mode] {
        guard let room = roomDecayTime else { return [] }
        return modes.filter { $0.decayTime >= factor * room }
    }

    public static func analyze(_ impulse: RoomImpulse) -> RoomDecay? {
        guard impulse.sampleRate > 1000, impulse.samples.count > Int(0.3 * impulse.sampleRate) else { return nil }
        let x = impulse.samples.map(Double.init)
        let p = impulse.peakIndex
        guard let low = lowFrequencyDecay(x, peak: p, sampleRate: impulse.sampleRate) else { return nil }
        let bands = octaveCentres.compactMap { centre -> Band? in
            guard centre * sqrt(2) < impulse.sampleRate * 0.45 else { return nil }
            return bandDecay(x, peak: p, sampleRate: impulse.sampleRate, centre: centre)
        }
        return RoomDecay(waterfall: low.waterfall, modes: low.modes, bands: bands)
    }

    // MARK: - Low frequencies

    static let windowSeconds = 0.2
    static let hopSeconds = 0.01

    static func lowFrequencyDecay(_ x: [Double], peak p: Int, sampleRate fs: Double) -> (waterfall: Waterfall, modes: [Mode])? {
        // Down to about 2.4 kHz: everything here is below 300 Hz.
        let factor = max(1, Int(fs / 2400))
        let filtered = ImpulseDSP.bandFiltered(x, sampleRate: fs, low: nil, high: 400)
        let d = stride(from: 0, to: filtered.count, by: factor).map { filtered[$0] }
        let rate = fs / Double(factor)
        let dp = p / factor
        let w = Int(windowSeconds * rate) / 2 * 2
        let tMax = min(0.8, Double(d.count - dp - w / 2) / rate)
        guard w > 16, tMax >= 0.3, let fft = ComplexFFT(count: ComplexFFT.size(atLeast: 8 * w)) else { return nil }
        let n = fft.count
        let binHz = rate / Double(n)
        let kMax = min(n / 2, Int(330 / binHz) + 1)
        let hann = (0..<w).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(w)) }

        // dB per slice and bin.
        let sliceCount = Int(tMax / hopSeconds) + 1
        var levels = [[Double]]()
        levels.reserveCapacity(sliceCount)
        var re = [Double](repeating: 0, count: n), im = [Double](repeating: 0, count: n)
        for s in 0..<sliceCount {
            let start = dp + Int((Double(s) * hopSeconds * rate).rounded()) - w / 2
            for j in 0..<n { re[j] = 0; im[j] = 0 }
            for j in 0..<w where start + j >= 0 && start + j < d.count { re[j] = d[start + j] * hann[j] }
            fft.transform(&re, &im)
            levels.append((0..<kMax).map { 10 * log10(re[$0] * re[$0] + im[$0] * im[$0] + 1e-30) })
        }
        let lowBin = max(1, Int(20 / binHz)), highBin = min(kMax - 1, Int(300 / binHz) + 1)
        var top = -Double.infinity
        for row in levels { for k in lowBin...highBin { top = max(top, row[k]) } }
        levels = levels.map { $0.map { $0 - top } }

        // The waterfall shown: 1/24 octave, a slice every 50 ms up to half a second.
        let grid = ImpulseDSP.logGrid(from: 20, to: 300, perOctave: 24)
        let shown = stride(from: 0, through: min(0.5, tMax), by: 0.05).map { $0 }
        let bin = { (f: Double) in min(kMax - 1, max(0, Int((f / binHz).rounded()))) }
        let waterfall = Waterfall(frequencies: grid, times: shown,
                                  levels: shown.map { t in
                                      let row = levels[min(levels.count - 1, Int((t / hopSeconds).rounded()))]
                                      return grid.map { row[bin($0)] }
                                  })

        // Resonances: peaks of what still rings 100 ms after the direct sound.
        let ringRow = levels[min(levels.count - 1, Int((0.1 / hopSeconds).rounded()))]
        let ringTop = (lowBin...highBin).map { ringRow[$0] }.max() ?? 0
        var modes: [Mode] = []
        for k in lowBin...highBin {
            let f = Double(k) * binHz
            guard f >= 20, f <= 300, ringRow[k] >= ringTop - 25 else { continue }
            let near = bin(f * pow(2, -1.0 / 12))...bin(f * pow(2, 1.0 / 12))
            guard near.allSatisfy({ $0 == k || ringRow[$0] < ringRow[k] }) else { continue }
            let wide = bin(f * pow(2, -1.0 / 6))...bin(f * pow(2, 1.0 / 6))
            guard ringRow[k] - (wide.map { ringRow[$0] }.min() ?? ringRow[k]) >= 3 else { continue }
            guard let t = decayTime(levels.map { $0[k] }) else { continue }
            modes.append(Mode(frequency: f, decayTime: t, levelDB: ringRow[k]))
        }
        modes.sort { $0.decayTime > $1.decayTime }
        return (waterfall, Array(modes.prefix(8)))
    }

    /// T60 from one bin's level over the slices: the straight part of the decay, from half a
    /// window after its peak down 30 dB or to just above the noise.
    static func decayTime(_ level: [Double]) -> Double? {
        let early = min(level.count - 1, Int(0.15 / hopSeconds))
        guard let iMax = (0...early).max(by: { level[$0] < level[$1] }) else { return nil }
        let start = iMax + Int(windowSeconds / 2 / hopSeconds)
        guard start + 5 < level.count else { return nil }
        let tail = level.suffix(max(3, level.count / 5)).sorted()
        let floor = tail[tail.count / 2]
        let stop = max(level[start] - 30, floor + 6)
        var end = start
        while end + 1 < level.count, level[end + 1] > stop { end += 1 }
        guard end - start >= 4 else { return nil }
        let t = (start...end).map { Double($0) * hopSeconds }
        guard let s = ImpulseDSP.slope(t, Array(level[start...end])), s < -1 else { return nil }
        return -60 / s
    }

    // MARK: - Octave bands

    /// Schroeder backward integration of one octave band, with the noise floor subtracted and the
    /// integration stopped where the decay meets the noise (a simplified Lundeby method).
    static func bandDecay(_ x: [Double], peak p: Int, sampleRate fs: Double, centre: Double) -> Band {
        let y = ImpulseDSP.bandFiltered(x, sampleRate: fs, low: centre / sqrt(2), high: centre * sqrt(2))
        let e = y[p...].map { $0 * $0 }
        let block = max(1, Int(0.01 * fs))
        let blocks = e.count / block
        guard blocks >= 20 else { return Band(centre: centre) }
        let env = (0..<blocks).map { b in e[(b * block)..<((b + 1) * block)].reduce(0, +) / Double(block) }
        let tailCount = max(block, e.count / 10)
        let noise = e.suffix(tailCount).reduce(0, +) / Double(tailCount)
        guard let maxBlock = env.indices.max(by: { env[$0] < env[$1] }), env[maxBlock] > 0 else { return Band(centre: centre) }
        let maxEnv = env[maxBlock]
        let dynamic = 10 * log10(maxEnv / max(noise, maxEnv * 1e-15))

        // Where the decay meets the noise.
        var cut = blocks - 1
        for b in maxBlock..<blocks where env[b] <= noise * pow(10, 0.5) { cut = b; break }
        // The late decay's slope, for the energy that would follow beyond the cut.
        let dB = env.map { 10 * log10(max($0, 1e-300)) }
        let maxDB = dB[maxBlock], noiseDB = 10 * log10(max(noise, 1e-300))
        let late = (maxBlock...cut).filter { dB[$0] <= maxDB - 5 && dB[$0] >= max(noiseDB + 10, maxDB - 45) }
        var tailEnergy = 0.0
        if late.count >= 3, let s = ImpulseDSP.slope(late.map(Double.init), late.map { dB[$0] }), s < 0 {
            let perSample = -s * log(10) / 10 / Double(block)
            tailEnergy = max(env[cut] - noise, 0) / perSample
        }
        let end = min(e.count, (cut + 1) * block)
        var curve = [Double](repeating: 0, count: end)
        var sum = tailEnergy
        for i in stride(from: end - 1, through: 0, by: -1) {
            sum += e[i] - noise
            curve[i] = sum
        }
        guard let total = curve.first, total > 0 else { return Band(centre: centre) }
        let schroeder = curve.map { 10 * log10(max($0, total * 1e-30) / total) }
        let endDB = 10 * log10(max(tailEnergy, total * 1e-30) / total)

        func fit(_ upper: Double, _ lower: Double) -> Double? {
            guard dynamic >= -lower + 10, endDB <= lower else { return nil }
            let step = max(1, block / 10)
            var t: [Double] = [], v: [Double] = []
            for i in stride(from: 0, to: end, by: step) where schroeder[i] <= upper && schroeder[i] >= lower {
                t.append(Double(i) / fs); v.append(schroeder[i])
            }
            guard t.count >= 5, let s = ImpulseDSP.slope(t, v), s < 0 else { return nil }
            return -60 / s
        }
        return Band(centre: centre, t20: fit(-5, -25), t30: fit(-5, -35))
    }
}
