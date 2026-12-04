import Foundation
import TaplineDSP

/// A FIR filter from a WAV file, for the kernel's convolution filter: a room or headphone
/// correction made elsewhere (REW, rePhase, DRC-FIR, AutoEq's convolution files…), one impulse
/// response for both channels or one for each.
public struct ConvolutionFilter: Equatable, Sendable {
    public enum ImportError: Error, Equatable {
        /// Not mono or stereo (or, of two files, not two mono ones).
        case unsupportedChannelCount(Int)
        /// Nothing but silence.
        case silent
        case sampleRateMismatch
        case wrongFileCount(Int)
    }

    /// The longest filter the kernel plays, in samples at the device rate.
    public static let maxLength = Int(TL_FILTER_MAX_TAPS)

    public var sampleRate: Double
    /// The left channel's impulse response, or the one both channels share.
    public private(set) var left: [Float]
    /// The right channel's, as long as `left`; nil: the same as the left.
    public private(set) var right: [Float]?

    public var isStereo: Bool { right != nil }
    public var length: Int { left.count }
    public var duration: Double { sampleRate > 0 ? Double(length) / sampleRate : 0 }

    public init(sampleRate: Double, left: [Float], right: [Float]? = nil) {
        self.sampleRate = sampleRate
        if let right, right != left {
            let n = max(left.count, right.count)
            self.left = left + [Float](repeating: 0, count: n - left.count)
            self.right = right + [Float](repeating: 0, count: n - right.count)
        } else {
            self.left = left
            self.right = nil
        }
    }

    /// A mono file plays on both channels, a stereo file's channels on left and right.
    public init(wav: WAVFile) throws {
        let c = wav.channels
        switch c.count {
        case 1: self.init(sampleRate: wav.sampleRate, left: c[0])
        case 2: self.init(sampleRate: wav.sampleRate, left: c[0], right: c[1])
        default: throw ImportError.unsupportedChannelCount(c.count)
        }
        try validate()
    }

    /// Two mono files: the left channel's filter, then the right one's.
    public init(left: WAVFile, right: WAVFile) throws {
        guard left.channels.count == 1 else { throw ImportError.unsupportedChannelCount(left.channels.count) }
        guard right.channels.count == 1 else { throw ImportError.unsupportedChannelCount(right.channels.count) }
        guard left.sampleRate == right.sampleRate else { throw ImportError.sampleRateMismatch }
        self.init(sampleRate: left.sampleRate, left: left.channels[0], right: right.channels[0])
        try validate()
    }

    /// One mono or stereo file, or two mono files (left, right).
    public init(wavFiles: [WAVFile]) throws {
        switch wavFiles.count {
        case 1: try self.init(wav: wavFiles[0])
        case 2: try self.init(left: wavFiles[0], right: wavFiles[1])
        default: throw ImportError.wrongFileCount(wavFiles.count)
        }
    }

    private var channels: [[Float]] { right.map { [left, $0] } ?? [left] }

    private func validate() throws {
        guard sampleRate >= 8000, channels.allSatisfy({ ($0.map(abs).max() ?? 0) > 1e-9 }) else { throw ImportError.silent }
    }

    /// The filter as a mono or stereo WAV, the form Tapline stores imported filters in.
    public var wav: WAVFile { WAVFile(sampleRate: sampleRate, channels: channels) }

    // MARK: - What it does

    /// Samples before the filter's main peak: the delay it adds by itself. Next to none for a
    /// minimum-phase filter, half its length for a linear-phase one.
    public var delay: Int {
        var best = 0
        var peak: Float = 0
        for c in channels {
            for (i, v) in c.enumerated() where abs(v) > peak {
                peak = abs(v)
                best = i
            }
        }
        return best
    }

    /// The filter's highest gain at any frequency, on either channel, in dB. Above 0, loud
    /// music can clip (or work the limiter).
    public var peakGainDB: Double {
        guard length > 0 else { return 0 }
        let n = max(4096, 1 << Int(ceil(log2(Double(length)))))
        var peak = 0.0
        for c in channels {
            let s = BinauralIRs.spectrum(c, size: n)
            // Bin 0 holds DC in `re` and Nyquist in `im` (vDSP's packed layout).
            peak = max(peak, Double(s.re[0]) * Double(s.re[0]), Double(s.im[0]) * Double(s.im[0]))
            for k in 1..<(n / 2) {
                let re = Double(s.re[k]), im = Double(s.im[k])
                peak = max(peak, re * re + im * im)
            }
        }
        return peak > 0 ? 10 * log10(peak) : 0
    }

    // MARK: - Preparing for the kernel

    /// Drops the silence before the first and after the last sound (more than 100 dB below the
    /// peak, the same on both channels so they stay in time), then cuts what is left to
    /// `maxLength` samples with a short fade-out.
    public func trimmed(maxLength: Int = ConvolutionFilter.maxLength) -> ConvolutionFilter {
        let all = channels
        let peak = all.map { $0.map(abs).max() ?? 0 }.max() ?? 0
        guard peak > 0, length > 0, maxLength > 0 else { return self }
        let floor = peak * 1e-5
        let start = all.compactMap { $0.firstIndex { abs($0) > floor } }.min() ?? 0
        var end = (all.compactMap { $0.lastIndex { abs($0) > floor } }.max() ?? (length - 1)) + 1
        var cut = false
        if end - start > maxLength {
            end = start + maxLength
            cut = true
        }
        var out = all.map { Array($0[start..<end]) }
        if cut {
            let fade = min(Int(0.005 * sampleRate), maxLength / 8)
            for c in out.indices {
                for i in 0..<fade {
                    out[c][end - start - fade + i] *= Float(0.5 + 0.5 * cos(Double.pi * Double(i + 1) / Double(fade)))
                }
            }
        }
        var result = self
        result.left = out[0]
        result.right = out.count > 1 ? out[1] : nil
        return result
    }

    /// Band-limited resampling (Kaiser-windowed sinc), scaled so the filter keeps its gain.
    /// Stops after `maxLength` output samples.
    public func resampled(to rate: Double, maxLength: Int = ConvolutionFilter.maxLength) -> ConvolutionFilter {
        guard rate > 0, sampleRate > 0, abs(rate - sampleRate) > 1e-9 else { return self }
        let ratio = rate / sampleRate
        let outCount = min(maxLength, Int((Double(length) * ratio).rounded(.up)))
        let resampler = Resampler(ratio: ratio)
        var result = self
        result.sampleRate = rate
        result.left = resampler.run(left, count: outCount)
        result.right = right.map { resampler.run($0, count: outCount) }
        return result
    }

    /// Ready for the kernel at `rate`: trimmed, cut (with a fade) to what fits the kernel at
    /// that rate, and resampled.
    public func prepared(sampleRate rate: Double) -> ConvolutionFilter {
        let fits = rate > 0 ? Int(Double(Self.maxLength) * sampleRate / rate) : Self.maxLength
        return trimmed(maxLength: max(1, min(Self.maxLength, fits))).resampled(to: rate)
    }
}
