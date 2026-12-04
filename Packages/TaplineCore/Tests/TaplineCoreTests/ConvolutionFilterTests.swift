import Foundation
import Testing
@testable import TaplineCore
import TaplineDSP

/// Deterministic noise for test signals and filters.
private struct Random {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(Int64(bitPattern: state >> 11) & 0xFFFFF) / Float(0xFFFFF) * 2 - 1
    }
    mutating func signal(_ count: Int, amplitude: Float = 0.3) -> [Float] { (0..<count).map { _ in next() * amplitude } }
    /// A decaying random filter with roughly unit energy.
    mutating func fir(_ count: Int) -> [Float] {
        let tau = max(1, Double(count) / 4)
        let raw = (0..<count).map { i in next() * Float(exp(-Double(i) / tau)) }
        let energy = raw.reduce(0) { $0 + $1 * $1 }
        return raw.map { $0 / max(energy, 1e-9).squareRoot() }
    }
}

@Suite struct ConvolutionFilterKernelTests {
    typealias Rig = VirtualSpeakerKernelTests
    static let rate = 48_000.0
    static let look = Rig.lookahead(rate)
    static let latency = DSPKernel.convolutionLatency
    /// Samples until a switched-on filter plays fully: one block, then the 30 ms fade.
    static let settle = latency + Int(0.030 * rate) + 8

    static func settings(enabled: Bool) -> DSPSettings {
        var s = DSPSettings()
        s.effects.limiterEnabled = false
        s.effects.convolutionEnabled = enabled
        s.effects.convolution = "test"
        return s
    }

    static func makeKernel(rate: Double = rate, enabled: Bool = true) -> DSPKernel {
        let kernel = DSPKernel()
        kernel.configure(sampleRate: rate, layout: KernelLayout(sourceBufferIndices: [0], leftBuffer: 0, leftChannel: 0, rightBuffer: 0, rightChannel: 1))
        kernel.setSettings(settings(enabled: enabled), sampleRate: rate)
        return kernel
    }

    /// Direct convolution of `x` with `h` at one output index.
    static func expected(_ h: [Float], _ x: [Float], at n: Int) -> Double {
        var acc = 0.0
        for j in 0..<h.count where n - j >= 0 && n - j < x.count { acc += Double(h[j]) * Double(x[n - j]) }
        return acc
    }

    static func maxError(_ out: [Float], _ h: [Float], _ x: [Float], range: Range<Int>, delay: Int) -> Double {
        range.reduce(0) { max($0, abs(Double(out[$1]) - expected(h, x, at: $1 - delay))) }
    }

    @Test(arguments: [1, 256, 257, 3000])
    func aStereoFilterConvolvesEachChannelWithItsOwnResponse(length: Int) {
        var random = Random(seed: UInt64(length))
        let hl = random.fir(length), hr = random.fir(length)
        let total = 6000 + length
        let left = random.signal(total), right = random.signal(total)
        let kernel = Self.makeKernel()
        kernel.setConvolution(ConvolutionFilter(sampleRate: Self.rate, left: hl, right: hr), key: "stereo")
        let out = Rig.process(kernel, left, right, cycles: [64, 100, 333, 512, 7, 1024, 256])
        let delay = Self.latency + Self.look
        let range = (Self.settle + Self.look)..<total
        #expect(Self.maxError(out.left, hl, left, range: range, delay: delay) < 2e-4)
        #expect(Self.maxError(out.right, hr, right, range: range, delay: delay) < 2e-4)
    }

    @Test func aMonoFilterPlaysOnBothChannels() {
        var random = Random(seed: 21)
        let h = random.fir(700)
        let left = random.signal(6000), right = random.signal(6000)
        let kernel = Self.makeKernel()
        kernel.setConvolution(ConvolutionFilter(sampleRate: Self.rate, left: h), gain: 0.5, key: "mono")
        let out = Rig.process(kernel, left, right)
        let delay = Self.latency + Self.look
        let range = (Self.settle + Self.look)..<6000
        let half = h.map { $0 * 0.5 }
        #expect(Self.maxError(out.left, half, left, range: range, delay: delay) < 1e-4)
        #expect(Self.maxError(out.right, half, right, range: range, delay: delay) < 1e-4)
    }

    @Test func aFilterLongerThanVirtualSpeakersPlaysInFull() {
        // An echo beyond the 65,536 taps Virtual Speakers take.
        var h = [Float](repeating: 0, count: 100_000)
        h[0] = 1
        h[99_999] = 0.5
        var random = Random(seed: 4)
        let total = 106_000
        let x = random.signal(total)
        let kernel = Self.makeKernel()
        kernel.setConvolution(ConvolutionFilter(sampleRate: Self.rate, left: h), key: "long")
        let out = Rig.process(kernel, x, x, cycles: [512])
        let delay = Self.latency + Self.look
        for t in stride(from: 100_500 + delay, to: total, by: 97) {
            let want = x[t - delay] + 0.5 * x[t - delay - 99_999]
            #expect(abs(out.left[t] - want) < 2e-4)
        }
    }

    @Test func switchesOnAndOffWithoutClicks() {
        let count = 12_000
        let tone = (0..<count).map { Float(0.5 * sin(2 * Double.pi * 440 * Double($0) / Self.rate)) }
        let kernel = Self.makeKernel(enabled: false)
        kernel.setConvolution(ConvolutionFilter(sampleRate: Self.rate, left: [1]), key: "unit")

        let off = Rig.process(kernel, Array(tone[..<3000]), Array(tone[..<3000]))
        #expect(zip(off.left[Self.look...], tone).allSatisfy { $0 == $1 }, "dry while off")

        kernel.setSettings(Self.settings(enabled: true), sampleRate: Self.rate)
        let on = Rig.process(kernel, Array(tone[3000..<8000]), Array(tone[3000..<8000]))
        kernel.setSettings(Self.settings(enabled: false), sampleRate: Self.rate)
        let offAgain = Rig.process(kernel, Array(tone[8000...]), Array(tone[8000...]))
        let out = off.left + on.left + offAgain.left

        #expect(Rig.maxStep(out, in: 1..<count) < Rig.maxStep(tone, in: 1..<count) * 1.2, "no click")
        for t in (3000 + Self.settle + Self.look)..<8000 {
            #expect(abs(out[t] - tone[t - Self.look - Self.latency]) < 1e-5)
        }
        let dryFrom = 8000 + Int(0.030 * Self.rate) + Self.look + 4
        #expect((dryFrom..<count).allSatisfy { out[$0] == tone[$0 - Self.look] })
    }

    @Test func playsAlongsideVirtualSpeakers() {
        var random = Random(seed: 8)
        let x = random.signal(6000)
        var s = Self.settings(enabled: true)
        s.effects.virtualSpeakersEnabled = true
        let kernel = Self.makeKernel()
        kernel.setSettings(s, sampleRate: Self.rate)
        kernel.setConvolution(ConvolutionFilter(sampleRate: Self.rate, left: [0.5]), key: "half")
        kernel.setVirtualSpeakers(BinauralIRs(sampleRate: Self.rate, responses: [[1], [0], [0], [1]]), gain: 1, key: "unit")
        let out = Rig.process(kernel, x, x)
        let delay = Self.latency + DSPKernel.virtualSpeakerLatency + Self.look
        for t in (2 * Self.settle + Self.look)..<6000 {
            #expect(abs(out.left[t] - 0.5 * x[t - delay]) < 1e-5)
        }
        #expect(kernel.latency(virtualSpeakers: true, phase: .minimum, convolution: true) == delay)
        #expect(kernel.latency(virtualSpeakers: false, phase: .minimum) == Self.look)
    }

    @Test func aSampleRateChangeDropsTheFilterUntilANewOneArrives() {
        var random = Random(seed: 9)
        let filter = ConvolutionFilter(sampleRate: Self.rate, left: random.fir(600), right: random.fir(600))
        let kernel = Self.makeKernel()
        kernel.setConvolution(filter, key: "48k")
        let left = random.signal(6000), right = random.signal(6000)
        _ = Rig.process(kernel, left, right)

        let newRate = 44_100.0
        kernel.configure(sampleRate: newRate, layout: KernelLayout(sourceBufferIndices: [0], leftBuffer: 0, leftChannel: 0, rightBuffer: 0, rightChannel: 1))
        kernel.setSettings(Self.settings(enabled: true), sampleRate: newRate)
        #expect(kernel.convolutionKey == nil, "the app has to send a filter for the new rate")
        let dry = Rig.process(kernel, left, right)
        let look = Rig.lookahead(newRate)
        #expect((look..<6000).allSatisfy { dry.left[$0] == left[$0 - look] })

        // Made at 48 kHz: the kernel wrapper resamples it.
        kernel.setConvolution(filter, key: "44.1k")
        let wet = Rig.process(kernel, left, right)
        let resampled = filter.resampled(to: newRate)
        let settle = Self.latency + Int(0.030 * newRate) + 8 + look
        #expect(Self.maxError(wet.left, resampled.left, left, range: settle..<6000, delay: Self.latency + look) < 2e-4)
        #expect(Self.maxError(wet.right, resampled.right!, right, range: settle..<6000, delay: Self.latency + look) < 2e-4)
    }

    @Test func removingTheFilterFadesToDry() {
        var random = Random(seed: 3)
        let tone = (0..<10_000).map { Float(0.3 * sin(2 * Double.pi * 300 * Double($0) / Self.rate)) }
        let kernel = Self.makeKernel()
        kernel.setConvolution(ConvolutionFilter(sampleRate: Self.rate, left: random.fir(400)), key: "x")
        _ = Rig.process(kernel, Array(tone[..<4000]), Array(tone[..<4000]))
        kernel.setConvolution(nil, key: nil)
        let out = Rig.process(kernel, Array(tone[4000...]), Array(tone[4000...]))
        kernel.collectReleasedSets()
        let dry = Int(0.030 * Self.rate) + Self.look + 4
        #expect((dry..<6000).allSatisfy { out.left[$0] == tone[4000 + $0 - Self.look] })
    }

    @Test func playsOnlyWithAFilterChosen() {
        var s = DSPSettings()
        s.effects.convolutionEnabled = true
        #expect(s.kernelParams(sampleRate: Self.rate).convolution_enabled == 0)
        s.effects.convolution = "id"
        #expect(s.kernelParams(sampleRate: Self.rate).convolution_enabled == 1)
        s.effects.convolutionEnabled = false
        #expect(s.kernelParams(sampleRate: Self.rate).convolution_enabled == 0)
    }

    @Test func settingsWithoutTheFilterStillDecode() throws {
        let old = try JSONDecoder().decode(EffectsSettings.self, from: Data(#"{"balance":0.25}"#.utf8))
        #expect(old.balance == 0.25 && !old.convolutionEnabled && old.convolution.isEmpty)
        var fx = EffectsSettings()
        fx.convolutionEnabled = true
        fx.convolution = "abc"
        #expect(try JSONDecoder().decode(EffectsSettings.self, from: JSONEncoder().encode(fx)) == fx)
    }
}

@Suite struct ConvolutionFilterTests {
    static func file(_ channels: [[Float]], rate: Double = 48_000) -> WAVFile { WAVFile(sampleRate: rate, channels: channels) }

    @Test func readsMonoStereoAndTwoMonoFiles() throws {
        let mono = try ConvolutionFilter(wavFiles: [Self.file([[1, 0.5]])])
        #expect(!mono.isStereo && mono.left == [1, 0.5])

        let stereo = try ConvolutionFilter(wavFiles: [Self.file([[1, 0.5], [0.25]])])
        #expect(stereo.left == [1, 0.5] && stereo.right == [0.25, 0])

        let pair = try ConvolutionFilter(wavFiles: [Self.file([[1]]), Self.file([[0, 0.5]])])
        #expect(pair.left == [1, 0] && pair.right == [0, 0.5])

        // The same on both channels is one filter.
        #expect(try !ConvolutionFilter(wav: Self.file([[1, 0.5], [1, 0.5]])).isStereo)
        // Through the WAV file it is stored as.
        #expect(try ConvolutionFilter(wav: WAVFile.parse(stereo.wav.encoded())) == stereo)
    }

    @Test func refusesWhatIsNotAFilter() {
        #expect(throws: ConvolutionFilter.ImportError.unsupportedChannelCount(4)) {
            _ = try ConvolutionFilter(wav: Self.file([[1], [1], [1], [1]]))
        }
        #expect(throws: ConvolutionFilter.ImportError.unsupportedChannelCount(2)) {
            _ = try ConvolutionFilter(wavFiles: [Self.file([[1], [0.5]]), Self.file([[1]])])
        }
        #expect(throws: ConvolutionFilter.ImportError.sampleRateMismatch) {
            _ = try ConvolutionFilter(wavFiles: [Self.file([[1]]), Self.file([[1]], rate: 44_100)])
        }
        #expect(throws: ConvolutionFilter.ImportError.silent) {
            _ = try ConvolutionFilter(wav: Self.file([[1], [0, 0]]))
        }
        #expect(throws: ConvolutionFilter.ImportError.wrongFileCount(3)) {
            _ = try ConvolutionFilter(wavFiles: [Self.file([[1]]), Self.file([[1]]), Self.file([[1]])])
        }
    }

    @Test func trimsSilenceButKeepsTheChannelsInTime() {
        let left: [Float] = [0, 0, 0, 1, 0.5, 0, 0]
        let right: [Float] = [0, 0, 0, 0, 1, 0.25, 0]
        let trimmed = ConvolutionFilter(sampleRate: 48_000, left: left, right: right).trimmed()
        #expect(trimmed.left == [1, 0.5, 0] && trimmed.right == [0, 1, 0.25])
        #expect(trimmed.delay == 0)

        // Too long: cut, with a fade at the end.
        let long = ConvolutionFilter(sampleRate: 48_000, left: [Float](repeating: 0.5, count: 4000)).trimmed(maxLength: 1000)
        #expect(long.length == 1000 && long.left[0] == 0.5 && abs(long.left[999]) < 1e-6)
    }

    @Test func reportsItsDelayAndPeakGain() {
        var symmetric = [Float](repeating: 0, count: 1025)
        symmetric[512] = 0.5
        let linear = ConvolutionFilter(sampleRate: 48_000, left: symmetric)
        #expect(linear.delay == 512)
        #expect(abs(linear.peakGainDB - -6.02) < 0.01)
        // Two equal taps add up to +6 dB at DC.
        #expect(abs(ConvolutionFilter(sampleRate: 48_000, left: [1, 1]).peakGainDB - 6.02) < 0.01)
        // The louder channel counts.
        #expect(abs(ConvolutionFilter(sampleRate: 48_000, left: [0.5], right: [2]).peakGainDB - 6.02) < 0.01)
    }

    @Test func resamplingKeepsTheGainAndTheTiming() {
        // A low-pass-like bump 10 ms in.
        var h = [Float](repeating: 0, count: 2000)
        for i in 0..<64 { h[480 + i] = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / 64)) / 32 }
        let filter = ConvolutionFilter(sampleRate: 48_000, left: h)
        let up = filter.prepared(sampleRate: 96_000)
        #expect(up.sampleRate == 96_000)
        #expect(abs(Double(up.left.reduce(0, +)) - Double(h.reduce(0, +))) < 0.02, "the gain at DC")
        // Trimmed to its onset, so the peak is half the bump in: 32 samples at 48 kHz.
        #expect(abs(up.delay - 64) <= 4)
        #expect(filter.prepared(sampleRate: 48_000).length <= 66)
    }
}
