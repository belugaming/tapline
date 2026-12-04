import Foundation
import TaplineDSP

/// Normalized biquad coefficients (a0 == 1), RBJ Audio EQ Cookbook designs.
public struct BiquadCoefficients: Hashable, Sendable {
    public var b0: Double
    public var b1: Double
    public var b2: Double
    public var a1: Double
    public var a2: Double

    public static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
    }

    public init(band: EQBand, sampleRate: Double) {
        self = Self.design(type: band.type, frequency: band.frequency, gainDB: band.gain, q: band.q, sampleRate: sampleRate)
    }

    public static func design(type: FilterType, frequency: Double, gainDB: Double, q: Double, sampleRate: Double) -> BiquadCoefficients {
        let nyquist = sampleRate / 2
        let f0 = min(max(frequency, 1), nyquist * 0.995)
        let q = max(q, 0.01)
        let a = pow(10, gainDB / 40)
        let w0 = 2 * Double.pi * f0 / sampleRate
        let cosW = cos(w0)
        let sinW = sin(w0)
        let alpha = sinW / (2 * q)

        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a0 = 1.0, a1 = 0.0, a2 = 0.0
        switch type {
        case .peak:
            b0 = 1 + alpha * a
            b1 = -2 * cosW
            b2 = 1 - alpha * a
            a0 = 1 + alpha / a
            a1 = -2 * cosW
            a2 = 1 - alpha / a
        case .lowShelf:
            let s = 2 * sqrt(a) * alpha
            b0 = a * ((a + 1) - (a - 1) * cosW + s)
            b1 = 2 * a * ((a - 1) - (a + 1) * cosW)
            b2 = a * ((a + 1) - (a - 1) * cosW - s)
            a0 = (a + 1) + (a - 1) * cosW + s
            a1 = -2 * ((a - 1) + (a + 1) * cosW)
            a2 = (a + 1) + (a - 1) * cosW - s
        case .highShelf:
            let s = 2 * sqrt(a) * alpha
            b0 = a * ((a + 1) + (a - 1) * cosW + s)
            b1 = -2 * a * ((a - 1) + (a + 1) * cosW)
            b2 = a * ((a + 1) + (a - 1) * cosW - s)
            a0 = (a + 1) - (a - 1) * cosW + s
            a1 = 2 * ((a - 1) - (a + 1) * cosW)
            a2 = (a + 1) - (a - 1) * cosW - s
        case .lowPass:
            b0 = (1 - cosW) / 2
            b1 = 1 - cosW
            b2 = (1 - cosW) / 2
            a0 = 1 + alpha
            a1 = -2 * cosW
            a2 = 1 - alpha
        case .highPass:
            b0 = (1 + cosW) / 2
            b1 = -(1 + cosW)
            b2 = (1 + cosW) / 2
            a0 = 1 + alpha
            a1 = -2 * cosW
            a2 = 1 - alpha
        case .notch:
            b0 = 1
            b1 = -2 * cosW
            b2 = 1
            a0 = 1 + alpha
            a1 = -2 * cosW
            a2 = 1 - alpha
        case .bandPass:
            b0 = alpha
            b1 = 0
            b2 = -alpha
            a0 = 1 + alpha
            a1 = -2 * cosW
            a2 = 1 - alpha
        }
        return BiquadCoefficients(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    /// Magnitude response |H(e^jw)| at the given frequency.
    public func magnitude(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let cw = cos(w), c2w = cos(2 * w)
        let num = b0 * b0 + b1 * b1 + b2 * b2 + 2 * (b0 * b1 + b1 * b2) * cw + 2 * b0 * b2 * c2w
        let den = 1 + a1 * a1 + a2 * a2 + 2 * (a1 + a1 * a2) * cw + 2 * a2 * c2w
        return sqrt(max(num, 0) / max(den, 1e-30))
    }

    public func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
        20 * log10(max(magnitude(at: frequency, sampleRate: sampleRate), 1e-9))
    }

    func cValue(channels: EQChannels = .both) -> tl_biquad {
        let mask: Int32 = switch channels { case .both: 0; case .left: 1; case .right: 2 }
        return tl_biquad(b0: b0, b1: b1, b2: b2, a1: a1, a2: a2, active: 1, channels: mask)
    }
}

public enum ResponseCurve {
    /// Log-spaced frequencies between `low` and `high`.
    public static func logFrequencies(count: Int, low: Double = 20, high: Double = 20_000) -> [Double] {
        guard count > 1 else { return [low] }
        let l = log10(low), h = log10(high)
        return (0..<count).map { pow(10, l + (h - l) * Double($0) / Double(count - 1)) }
    }

    /// Summed response in dB of all bands at the given frequencies. With `channel`
    /// (`.left` or `.right`), only the bands that process that channel count.
    public static func responseDB(bands: [EQBand], frequencies: [Double], sampleRate: Double, channel: EQChannels? = nil) -> [Double] {
        let coeffs = bands
            .filter { $0.isEnabled && (channel.map($0.channels.includes) ?? true) }
            .map { BiquadCoefficients(band: $0, sampleRate: sampleRate) }
        return frequencies.map { f in
            coeffs.reduce(0) { $0 + $1.magnitudeDB(at: f, sampleRate: sampleRate) }
        }
    }

    public static func responseDB(band: EQBand, frequencies: [Double], sampleRate: Double) -> [Double] {
        let c = BiquadCoefficients(band: band, sampleRate: sampleRate)
        return frequencies.map { c.magnitudeDB(at: $0, sampleRate: sampleRate) }
    }

    private static let probe = logFrequencies(count: 480)

    /// Largest boost of the summed curve of either channel, used for automatic preamp.
    public static func maxBoostDB(bands: [EQBand], sampleRate: Double) -> Double {
        guard bands.contains(where: \.isEnabled) else { return 0 }
        guard bands.contains(where: { $0.isEnabled && $0.channels != .both }) else {
            return responseDB(bands: bands, frequencies: probe, sampleRate: sampleRate).max() ?? 0
        }
        return [EQChannels.left, .right].map {
            responseDB(bands: bands, frequencies: probe, sampleRate: sampleRate, channel: $0).max() ?? 0
        }.max() ?? 0
    }

    // Pink noise has equal power per octave, so every point of a log-spaced grid carries the
    // same power. Each point is weighted by the K-weighting filter of ITU-R BS.1770 (the
    // loudness of LUFS meters): a high-pass around 40 Hz and +4 dB above 2 kHz.
    private static let loudnessGrid = logFrequencies(count: 320)
    private static let loudnessWeights: [Double] = {
        let shelf = BiquadCoefficients(b0: 1.53512485958697, b1: -2.69169618940638, b2: 1.19839281085285,
                                       a1: -1.69065929318241, a2: 0.73248077421585)
        let highPass = BiquadCoefficients(b0: 1, b1: -2, b2: 1, a1: -1.99004745483398, a2: 0.99007225036621)
        return loudnessGrid.map { f in
            let g = shelf.magnitude(at: f, sampleRate: 48_000) * highPass.magnitude(at: f, sampleRate: 48_000)
            return g * g
        }
    }()

    /// How much the bands change the loudness of pink noise, in dB (LU): positive when the
    /// curve makes music louder. With `channel`, only the bands that process that channel count.
    public static func loudnessChangeDB(bands: [EQBand], sampleRate: Double, channel: EQChannels? = nil) -> Double {
        let response = responseDB(bands: bands, frequencies: loudnessGrid, sampleRate: sampleRate, channel: channel)
        var power = 0.0, total = 0.0
        for (db, w) in zip(response, loudnessWeights) {
            power += w * pow(10, db / 10)
            total += w
        }
        return 10 * log10(max(power / total, 1e-12))
    }
}

extension DSPSettings {
    /// Builds the C parameter block for the realtime kernel. With `levelMatchedBypass`, the
    /// bypassed signal plays at the loudness of the EQ (see `bypassGainDB`), else at unity.
    /// `simulation` fills the kernel's "Listen as" block, which plays while `simulating`.
    /// `loudness` fills the loudness compensation block (nil: off), with its headroom.
    public func kernelParams(sampleRate: Double, levelMatchedBypass: Bool = true,
                             simulation: DeviceSimulation? = nil, simulating: Bool = false,
                             loudness: LoudnessCompensation? = nil, protection: ProtectionParams? = nil) -> tl_params {
        var p = tl_params()
        tl_params_init(&p)
        p.eq_enabled = eqEnabled ? 1 : 0
        let preampDB = effectivePreampDB(sampleRate: sampleRate)
        p.preamp = Float(dbToLinear(preampDB))
        if levelMatchedBypass {
            p.bypass_gain = Float(dbToLinear(Self.bypassGainDB(loudnessDB: preampDB + curveLoudnessDB(sampleRate: sampleRate))))
        }

        // EQ bands keep their slot index so filter state survives edits.
        // Tone macros live in the last four slots.
        var stages = [tl_biquad](repeating: tl_biquad(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0, active: 0, channels: 0), count: Int(TL_MAX_STAGES))
        for (i, band) in bands.prefix(Self.maxBands).enumerated() where band.isEnabled {
            stages[i] = BiquadCoefficients(band: band.clamped(), sampleRate: sampleRate).cValue(channels: band.channels)
        }
        let toneBase = Int(TL_MAX_STAGES) - 4
        for (i, band) in tone.bands.enumerated() where band.isEnabled {
            stages[toneBase + i] = BiquadCoefficients(band: band, sampleRate: sampleRate).cValue()
        }
        withUnsafeMutableBytes(of: &p.stages) { raw in
            let ptr = raw.bindMemory(to: tl_biquad.self)
            for i in 0..<Int(TL_MAX_STAGES) { ptr[i] = stages[i] }
        }

        p.output_gain = Float(dbToLinear(effects.outputGainDB.clamped(to: EffectsSettings.outputGainRange)))
        p.balance = Float(effects.balance.clamped(to: -1...1))
        p.width = Float(effects.width.clamped(to: 0...2))
        p.mono = effects.mono ? 1 : 0
        p.swap_channels = effects.swapChannels ? 1 : 0
        // Virtual speakers take crossfeed's place; the UI never switches on both.
        p.crossfeed_enabled = effects.crossfeedEnabled && !effects.virtualSpeakersEnabled ? 1 : 0
        p.virtual_speakers_enabled = effects.virtualSpeakersEnabled ? 1 : 0
        p.crossfeed = Float(effects.crossfeed.clamped(to: 0...1))
        // The filter comes separately (DSPKernel.setConvolution); without one nothing plays.
        p.convolution_enabled = effects.convolutionEnabled && !effects.convolution.isEmpty ? 1 : 0
        p.limiter_enabled = effects.limiterEnabled ? 1 : 0
        p.limiter_ceiling = Float(dbToLinear(effects.limiterCeilingDB.clamped(to: -12...0)))
        // The FIR comes separately (DSPKernel.setLinearPhase); the stages play until it is there.
        p.linear_phase = filterPhase.kernelMode

        if let simulation {
            // The limiter catches what the make-up gain pushes over; without it, keep the headroom.
            let makeup = effects.limiterEnabled ? simulation.makeupGainDB(sampleRate: sampleRate)
                : simulation.makeupGainDB(after: self, sampleRate: sampleRate, levelMatchedBypass: levelMatchedBypass)
            p.simulation = simulation.kernelBlock(sampleRate: sampleRate, makeupDB: makeup, enabled: simulating)
        }

        if let loudness, !loudness.isNeutral {
            p.loudness.enabled = 1
            p.loudness.gain = Float(dbToLinear(loudnessHeadroomDB(loudness, sampleRate: sampleRate)))
            let shelves = loudness.bands
            withUnsafeMutableBytes(of: &p.loudness.stages) { raw in
                let ptr = raw.bindMemory(to: tl_biquad.self)
                for (i, band) in shelves.enumerated() where i < Int(TL_LOUDNESS_STAGES) {
                    ptr[i] = BiquadCoefficients(band: band, sampleRate: sampleRate).cValue()
                }
            }
        }

        if let protection { Self.apply(protection, to: &p) }
        return p
    }

    /// Hearing protection: a lower limiter ceiling (which switches the limiter on), the
    /// sustained-level guard's attenuation, the treble guard and the level meter. Never a boost.
    static func apply(_ protection: ProtectionParams, to p: inout tl_params) {
        if let ceiling = protection.ceiling, ceiling.isFinite, ceiling > 0 {
            let c = Float(min(ceiling, 1))
            p.limiter_ceiling = p.limiter_enabled != 0 ? min(p.limiter_ceiling, c) : c
            p.limiter_enabled = 1
        }
        if protection.attenuationDB < 0 {
            p.output_gain *= Float(dbToLinear(max(protection.attenuationDB, -SustainedLevelGuard.maxAttenuationDB)))
        }
        if let sensitivity = protection.trebleGuard {
            p.treble_guard.enabled = 1
            p.treble_guard.spike_ratio = Float(pow(10, sensitivity.spikeDB / 10))
            p.treble_guard.floor = Float(DigitalLevel.meanSquare(dbfs: -45))
            p.treble_guard.min_gain = Float(dbToLinear(-TonalDetector.maxCutDB))
            p.treble_guard.cap = protection.trebleCapDBFS.map { Float(DigitalLevel.meanSquare(dbfs: $0)) } ?? 0
        }
        p.level_meter = protection.levelMeter ? 1 : 0
    }

    /// The gain (0 or less) the loudness compensation plays with so it never raises the peak
    /// gain of the chain: the EQ's own boosts are covered by the preamp (automatic, or the
    /// user's), so only what the shelves add on top of the EQ's largest boost is taken off.
    /// Anything left (Listen As, a hot master) is the limiter's.
    public func loudnessHeadroomDB(_ loudness: LoudnessCompensation, sampleRate: Double) -> Double {
        guard !loudness.isNeutral else { return 0 }
        let probe = ResponseCurve.logFrequencies(count: 240)
        let shelves = probe.map { loudness.responseDB(at: $0, sampleRate: sampleRate) }
        let bands = eqEnabled ? activeBands.map { $0.clamped() } : []
        let channels: [EQChannels?] = bands.contains { $0.channels != .both } ? [.left, .right] : [nil]
        var extra = 0.0
        for channel in channels {
            let eq = bands.isEmpty ? [Double](repeating: 0, count: probe.count)
                : ResponseCurve.responseDB(bands: bands, frequencies: probe, sampleRate: sampleRate, channel: channel)
            let eqPeak = max(0, eq.max() ?? 0)
            let combined = zip(eq, shelves).map { $0 + $1 }.max() ?? 0
            extra = max(extra, combined - eqPeak)
        }
        return -extra.clamped(to: 0...(LoudnessCompensation.maxBassDB + LoudnessCompensation.maxTrebleDB))
    }

    /// The EQ stages (in `kernelParams`' slots) that LFE channels leave out: boosts above 120 Hz.
    public var lfeSkippedStages: UInt32 {
        var mask: UInt32 = 0
        for (i, band) in bands.prefix(Self.maxBands).enumerated() where band.isEnabled && SpeakerSetup.skipsOnLFE(band.clamped()) {
            mask |= 1 << UInt32(i)
        }
        let toneBase = Int(TL_MAX_STAGES) - 4
        for (i, band) in tone.bands.enumerated() where band.isEnabled && SpeakerSetup.skipsOnLFE(band) {
            mask |= 1 << UInt32(toneBase + i)
        }
        return mask
    }

    /// The kernel's speaker block for a multichannel output with `layout`, whose processed
    /// stream starts at device channel `firstChannel`: whether the EQ plays on every speaker,
    /// and each measured speaker's correction, trim and delay (when they match the layout).
    public func kernelSpeakers(layout: SpeakerLayout?, firstChannel: Int = 0, sampleRate: Double) -> tl_speakers {
        var out = tl_speakers()
        tl_speakers_init(&out)
        out.eq_all = speakers.eqOnAllSpeakers ? 1 : 0
        out.lfe_skip = lfeSkippedStages

        let corrections = speakers.activeCorrections(for: layout)
        guard !corrections.isEmpty else { return out }
        // One headroom for every speaker, so the trims keep them level-matched.
        let headroom = SpeakerSetup.headroomDB(corrections, sampleRate: sampleRate)
        var channels = [tl_speaker](repeating: tl_speaker(), count: Int(TL_MAX_CHANNELS))
        withUnsafeBytes(of: out.channel) { raw in
            for (i, s) in raw.bindMemory(to: tl_speaker.self).enumerated() { channels[i] = s }
        }
        for i in channels.indices { channels[i].gain = Float(dbToLinear(headroom)) }
        for correction in corrections {
            let c = correction.channel - firstChannel
            guard channels.indices.contains(c) else { continue }
            var speaker = channels[c]
            let trim = correction.trimDB.isNaN ? 0 : correction.trimDB.clamped(to: SpeakerCorrection.trimRange)
            speaker.gain = Float(dbToLinear(trim + headroom))
            let delay = correction.delayMS.isNaN ? 0 : correction.delayMS.clamped(to: SpeakerCorrection.delayRange)
            speaker.delay = Float(delay / 1000)
            let bands = correction.bands.filter(\.isEnabled).prefix(SpeakerCorrection.maxBands).map(SpeakerSetup.mono)
            withUnsafeMutableBytes(of: &speaker.stages) { raw in
                let stages = raw.bindMemory(to: tl_biquad.self)
                for (i, band) in bands.enumerated() where i < Int(TL_MAX_SPEAKER_STAGES) {
                    stages[i] = BiquadCoefficients(band: band, sampleRate: sampleRate).cValue()
                }
            }
            channels[c] = speaker
        }
        withUnsafeMutableBytes(of: &out.channel) { raw in
            let p = raw.bindMemory(to: tl_speaker.self)
            for i in channels.indices { p[i] = channels[i] }
        }
        return out
    }
}
