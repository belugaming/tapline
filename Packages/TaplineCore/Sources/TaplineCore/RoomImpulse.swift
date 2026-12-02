import Accelerate
import Foundation

/// A measured impulse response, kept for the time-domain analyses (bass decay, early
/// reflections, subwoofer timing). A short stretch before the direct sound and about a
/// second after it.
public struct RoomImpulse: Sendable, Equatable {
    public var samples: [Float]
    public var sampleRate: Double
    /// Time of `samples[0]` after the run sent its signal, seconds (including the audio
    /// interfaces' latency). Comparable between runs only as far as that latency stays the same.
    public var startTime: Double

    public init(samples: [Float], sampleRate: Double, startTime: Double = 0) {
        self.samples = samples
        self.sampleRate = sampleRate
        self.startTime = startTime
    }

    /// Index of the loudest sample: the direct sound.
    public var peakIndex: Int {
        var best = 0
        for i in samples.indices where abs(samples[i]) > abs(samples[best]) { best = i }
        return best
    }

    public var peakTime: Double { startTime + Double(peakIndex) / sampleRate }

    /// The stretch of a deconvolved sweep around its direct sound. `zero`: the index where a
    /// sound with no delay at all would peak; `peak`: the direct sound, if already found
    /// (else the loudest sample of `ir`).
    public static func segment(of ir: [Float], sampleRate: Double, zero: Int, peak: Int? = nil,
                               before: Double = 0.1, after: Double = 1.2) -> RoomImpulse? {
        guard !ir.isEmpty else { return nil }
        let p = peak ?? ir.indices.max { abs(ir[$0]) < abs(ir[$1]) } ?? 0
        let lo = max(0, p - Int(before * sampleRate))
        let hi = min(ir.count, p + Int(after * sampleRate))
        guard hi - lo > Int(0.05 * sampleRate) else { return nil }
        return RoomImpulse(samples: Array(ir[lo..<hi]), sampleRate: sampleRate, startTime: Double(lo - zero) / sampleRate)
    }
}

/// Complex FFT in double precision for the impulse analyses (power-of-two sizes).
final class ComplexFFT {
    let count: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetupD

    init?(count: Int) {
        let log2n = vDSP_Length(max(1, Int(ceil(log2(Double(max(count, 2)))))))
        guard let setup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        self.log2n = log2n
        self.count = 1 << Int(log2n)
        self.setup = setup
    }

    deinit { vDSP_destroy_fftsetupD(setup) }

    /// In place. The inverse is not scaled: divide by `count`.
    func transform(_ re: inout [Double], _ im: inout [Double], inverse: Bool = false) {
        precondition(re.count == count && im.count == count)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPDoubleSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zipD(setup, &split, 1, log2n, FFTDirection(inverse ? FFT_INVERSE : FFT_FORWARD))
            }
        }
    }

    static func size(atLeast n: Int) -> Int { 1 << Int(ceil(log2(Double(max(n, 2))))) }
}

enum ImpulseDSP {
    /// Zero-phase band filter in the frequency domain, with raised-cosine edges `edgeOctaves`
    /// wide on either side of each cut-off. Padded so the filter's ringing before the direct
    /// sound does not wrap around into the tail.
    static func bandFiltered(_ x: [Double], sampleRate: Double, low: Double?, high: Double?, edgeOctaves: Double = 1.0 / 6) -> [Double] {
        guard let fft = ComplexFFT(count: ComplexFFT.size(atLeast: 2 * x.count)) else { return x }
        let n = fft.count
        var re = x + [Double](repeating: 0, count: n - x.count)
        var im = [Double](repeating: 0, count: n)
        fft.transform(&re, &im)
        let binHz = sampleRate / Double(n)
        func edge(_ f: Double, at cut: Double) -> Double {
            // 0 well below the cut-off, 1 well above.
            let o = log2(max(f, 1e-9) / cut) / edgeOctaves
            if o <= -1 { return 0 }
            if o >= 1 { return 1 }
            return 0.5 - 0.5 * cos(Double.pi * (o + 1) / 2)
        }
        for k in 0...(n / 2) {
            let f = Double(k) * binHz
            var w = 1.0
            if let low { w *= edge(f, at: low) }
            if let high { w *= 1 - edge(f, at: high) }
            re[k] *= w; im[k] *= w
            if k > 0, k < n / 2 { re[n - k] *= w; im[n - k] *= w }
        }
        fft.transform(&re, &im, inverse: true)
        let scale = 1 / Double(n)
        return (0..<x.count).map { re[$0] * scale }
    }

    /// Magnitude of the analytic signal: the energy-time curve's envelope.
    static func envelope(_ x: [Double]) -> [Double] {
        guard let fft = ComplexFFT(count: ComplexFFT.size(atLeast: 2 * x.count)) else { return x.map(abs) }
        let n = fft.count
        var re = x + [Double](repeating: 0, count: n - x.count)
        var im = [Double](repeating: 0, count: n)
        fft.transform(&re, &im)
        for k in 1..<(n / 2) { re[k] *= 2; im[k] *= 2 }
        for k in (n / 2 + 1)..<n { re[k] = 0; im[k] = 0 }
        fft.transform(&re, &im, inverse: true)
        let scale = 1 / Double(n)
        return (0..<x.count).map { hypot(re[$0], im[$0]) * scale }
    }

    /// Least-squares slope of `y` over `x`.
    static func slope(_ x: [Double], _ y: [Double]) -> Double? {
        guard x.count >= 2, x.count == y.count else { return nil }
        let n = Double(x.count)
        let mx = x.reduce(0, +) / n, my = y.reduce(0, +) / n
        var sxy = 0.0, sxx = 0.0
        for i in x.indices { sxy += (x[i] - mx) * (y[i] - my); sxx += (x[i] - mx) * (x[i] - mx) }
        return sxx > 0 ? sxy / sxx : nil
    }

    /// Log-spaced frequencies, `perOctave` per octave, from `low` up to and including about `high`.
    static func logGrid(from low: Double, to high: Double, perOctave: Double) -> [Double] {
        let count = Int((log2(high / low) * perOctave).rounded()) + 1
        return (0..<count).map { low * pow(2, Double($0) / perOctave) }
    }
}

/// Made-up impulse responses, for previews and screenshots of the Room page.
public enum SyntheticRoom {
    public struct Mode: Sendable {
        public var frequency: Double
        public var decayTime: Double
        public var amplitude: Double
        public init(frequency: Double, decayTime: Double, amplitude: Double) {
            self.frequency = frequency; self.decayTime = decayTime; self.amplitude = amplitude
        }
    }

    /// A direct sound `delay` seconds after sending, reflections (delay after the direct sound,
    /// gain), resonances and a diffuse tail dying away in `rt60`; optionally band-limited
    /// (zero phase) to play the part of a subwoofer or of speakers above one.
    public static func impulse(sampleRate fs: Double = 48_000, rt60: Double = 0.3, modes: [Mode] = [],
                               reflections: [(delay: Double, gain: Double)] = [], tailLevel: Double = 0.03,
                               highPass: Double? = nil, lowPass: Double? = nil, delay: Double = 0.003,
                               invert: Bool = false, seed: UInt64 = 1) -> RoomImpulse {
        let pre = 0.1
        let count = Int(1.3 * fs)
        let p = Int((pre + delay) * fs)
        var x = [Double](repeating: 0, count: count)
        var state = seed
        func noise() -> Double {
            var sum = 0.0
            for _ in 0..<4 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                sum += Double(state >> 11) / Double(1 << 53) - 0.5
            }
            return sum * sqrt(3)
        }
        for i in x.indices {
            var v = 1e-5 * noise()
            if i > p {
                let t = Double(i - p) / fs
                v += tailLevel * noise() * pow(10, -3 * t / rt60)
                for m in modes { v += m.amplitude * sin(2 * Double.pi * m.frequency * t) * pow(10, -3 * t / m.decayTime) }
            }
            x[i] = v
        }
        x[p] += 1
        for r in reflections where p + Int(r.delay * fs) < count { x[p + Int(r.delay * fs)] += r.gain }
        if highPass != nil || lowPass != nil { x = ImpulseDSP.bandFiltered(x, sampleRate: fs, low: highPass, high: lowPass, edgeOctaves: 1) }
        if invert { x = x.map { -$0 } }
        return RoomImpulse(samples: x.map(Float.init), sampleRate: fs, startTime: -pre)
    }
}
