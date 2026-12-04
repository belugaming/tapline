import CoreAudio
import Foundation
import TaplineDSP

public struct KernelMeters: Sendable, Equatable {
    public var peakL: Float = 0
    public var peakR: Float = 0
    public var rmsL: Float = 0
    public var rmsR: Float = 0
    public var gainReductionDB: Float = 0
    public var clippedSamples: UInt32 = 0
    public var ioCycles: UInt64 = 0
    public var sourcePeaks: [Float] = []
    /// Running totals of the A-weighted output energy and its samples (see tl_meters).
    public var levelEnergyL: Double = 0
    public var levelEnergyR: Double = 0
    public var levelSamples: UInt64 = 0
    /// Treble guard: deepest cut since the last read, and running event counts.
    public var trebleGuardReductionDB: Float = 0
    public var trebleGuardSpikes: UInt32 = 0
    public var trebleGuardCaps: UInt32 = 0

    public init() {}
}

/// What one channel of a multichannel output is, for the kernel.
public enum KernelChannelRole: Sendable, Equatable {
    /// Not a known speaker: passes through untouched.
    case passthrough
    case speaker
    /// An LFE channel: the EQ leaves out its boosts above 120 Hz.
    case lfe

    public init(_ position: SpeakerPosition) {
        self = position.isLFE ? .lfe : (position == .unknown ? .passthrough : .speaker)
    }
}

public struct KernelLayout: Sendable, Equatable {
    public var sourceBufferIndices: [Int]
    /// Stereo pair inside each source buffer (0/1 for mixdown taps).
    public var sourceLeftChannel: Int
    public var sourceRightChannel: Int
    public var leftBuffer: Int
    public var leftChannel: Int
    public var rightBuffer: Int
    public var rightChannel: Int
    /// Sources mirror the output stream; pass non-stereo channels through.
    public var passthrough: Bool
    /// Multichannel speakers: one role per channel of the output stream (which holds the
    /// stereo pair; needs `passthrough`). Empty: stereo processing only.
    public var channelRoles: [KernelChannelRole]

    public init(sourceBufferIndices: [Int], sourceLeftChannel: Int = 0, sourceRightChannel: Int = 1,
                leftBuffer: Int, leftChannel: Int, rightBuffer: Int, rightChannel: Int, passthrough: Bool = false,
                channelRoles: [KernelChannelRole] = []) {
        self.sourceBufferIndices = sourceBufferIndices
        self.sourceLeftChannel = sourceLeftChannel
        self.sourceRightChannel = sourceRightChannel
        self.leftBuffer = leftBuffer
        self.leftChannel = leftChannel
        self.rightBuffer = rightBuffer
        self.rightChannel = rightChannel
        self.passthrough = passthrough
        self.channelRoles = channelRoles
    }
}

/// Owns the C realtime kernel. All methods are safe to call from the main thread.
public final class DSPKernel: @unchecked Sendable {
    public static let maxSources = Int(TL_MAX_SOURCES)
    public static let analyzerCapacity = Int(TL_ANALYZER_SIZE)
    /// Samples of delay Virtual Speakers add while they are on.
    public static let virtualSpeakerLatency = Int(TL_CONV_BLOCK)
    /// Samples of delay the convolution filter adds while it is on, on top of the delay inside
    /// the filter itself (`ConvolutionFilter.delay`).
    public static let convolutionLatency = Int(TL_CONV_BLOCK)
    /// Channels of a multichannel output the kernel processes.
    public static let maxChannels = Int(TL_MAX_CHANNELS)

    /// Samples of delay `phase` adds while it is on.
    public static func linearPhaseLatency(sampleRate: Double, phase: FilterPhase) -> Int {
        LinearPhaseEQ.latency(sampleRate: sampleRate, phase: phase)
    }

    public let pointer: OpaquePointer

    /// The rate of the last `configure`.
    public private(set) var sampleRate: Double = 48_000
    /// Identifies the virtual-speaker set last handed to the kernel; nil when there is none
    /// or a reconfigure for another sample rate dropped it.
    public private(set) var virtualSpeakersKey: String?
    /// Identifies the convolution filter last handed to the kernel; nil when there is none or a
    /// reconfigure for another sample rate dropped it.
    public private(set) var convolutionKey: String?
    /// What the linear-phase FIRs last handed to the kernel were made from, by length; none when
    /// there is none or a reconfigure for another sample rate dropped it.
    public private(set) var linearPhaseSpecs: [FilterPhase: LinearPhaseEQ.Spec] = [:]

    public init() {
        guard let k = tl_kernel_create() else { fatalError("Unable to allocate DSP kernel") }
        pointer = k
    }

    deinit {
        tl_kernel_destroy(pointer)
    }

    /// Opaque client-data pointer for the IOProc.
    public var clientData: UnsafeMutableRawPointer { UnsafeMutableRawPointer(pointer) }

    /// The C IOProc to register with AudioDeviceCreateIOProcID.
    public static let ioProc: AudioDeviceIOProc = tl_ioproc

    public func configure(sampleRate: Double, layout: KernelLayout) {
        var l = tl_layout()
        l.source_count = Int32(min(layout.sourceBufferIndices.count, Self.maxSources))
        withUnsafeMutableBytes(of: &l.source_buffer_index) { raw in
            let p = raw.bindMemory(to: Int32.self)
            for i in 0..<Self.maxSources {
                p[i] = i < layout.sourceBufferIndices.count ? Int32(layout.sourceBufferIndices[i]) : -1
            }
        }
        l.source_channel_l = Int32(layout.sourceLeftChannel)
        l.source_channel_r = Int32(layout.sourceRightChannel)
        l.passthrough = layout.passthrough ? 1 : 0
        l.out_buffer_l = Int32(layout.leftBuffer)
        l.out_channel_l = Int32(layout.leftChannel)
        l.out_buffer_r = Int32(layout.rightBuffer)
        l.out_channel_r = Int32(layout.rightChannel)
        let roles = layout.channelRoles.count >= 3 && layout.channelRoles.count <= Self.maxChannels ? layout.channelRoles : []
        l.channel_count = Int32(roles.count)
        withUnsafeMutableBytes(of: &l.channel_role) { raw in
            let p = raw.bindMemory(to: Int32.self)
            for i in 0..<Self.maxChannels {
                p[i] = switch i < roles.count ? roles[i] : .passthrough {
                case .passthrough: Int32(TL_ROLE_PASS)
                case .speaker: Int32(TL_ROLE_SPEAKER)
                case .lfe: Int32(TL_ROLE_LFE)
                }
            }
        }
        tl_kernel_configure(pointer, sampleRate, &l)
        // The kernel drops a set made for another rate.
        let rate = sampleRate < 8000 ? 48_000 : sampleRate
        if rate != self.sampleRate {
            virtualSpeakersKey = nil
            convolutionKey = nil
            linearPhaseSpecs = [:]
        }
        self.sampleRate = rate
    }

    /// Hands a set of virtual-speaker impulse responses (nil: none) to the IO thread, which
    /// crossfades to it. `key` identifies the set and its preparation: handing over the same
    /// key again does nothing. Resamples first if `irs` is not at the configured rate.
    public func setVirtualSpeakers(_ irs: BinauralIRs?, gain: Float, key: String?) {
        guard key != virtualSpeakersKey else { return }
        virtualSpeakersKey = key
        guard var irs, irs.length > 0 else {
            tl_kernel_set_ir_set(pointer, nil)
            return
        }
        if irs.sampleRate != sampleRate { irs = irs.resampled(to: sampleRate) }
        let r = irs.responses
        let length = UInt32(min(irs.length, Int(TL_CONV_MAX_TAPS)))
        let rate = sampleRate
        let set = r[0].withUnsafeBufferPointer { a in
            r[1].withUnsafeBufferPointer { b in
                r[2].withUnsafeBufferPointer { c in
                    r[3].withUnsafeBufferPointer { d in
                        [a.baseAddress!, b.baseAddress!, c.baseAddress!, d.baseAddress!].withUnsafeBufferPointer {
                            tl_ir_set_create($0.baseAddress!, length, rate, gain)
                        }
                    }
                }
            }
        }
        tl_kernel_set_ir_set(pointer, set)
    }

    /// Hands a convolution filter (nil: none) to the IO thread, which crossfades to it. `key`
    /// identifies the filter and its preparation: handing over the same key again does nothing.
    /// Resamples first if `filter` is not at the configured rate.
    public func setConvolution(_ filter: ConvolutionFilter?, gain: Float = 1, key: String?) {
        guard key != convolutionKey else { return }
        convolutionKey = key
        guard var filter, filter.length > 0 else {
            tl_kernel_set_filter(pointer, nil)
            return
        }
        if filter.sampleRate != sampleRate { filter = filter.resampled(to: sampleRate) }
        let length = UInt32(min(filter.length, ConvolutionFilter.maxLength))
        let rate = sampleRate
        let set: OpaquePointer? = filter.left.withUnsafeBufferPointer { l in
            if let right = filter.right {
                return right.withUnsafeBufferPointer { r in
                    tl_filter_set_create(l.baseAddress!, r.baseAddress!, length, rate, gain)
                }
            }
            return tl_filter_set_create(l.baseAddress!, nil, length, rate, gain)
        }
        tl_kernel_set_filter(pointer, set)
    }

    /// Hands the FIRs of one linear-phase length to the IO thread, which crossfades to them.
    /// FIRs for another rate than the configured one are dropped.
    public func setLinearPhase(_ fir: PreparedFIR) {
        guard fir.spec.sampleRate == sampleRate, let set = fir.take() else { return }
        linearPhaseSpecs[fir.spec.phase] = fir.spec
        tl_kernel_set_fir(pointer, fir.spec.phase.kernelMode, set)
    }

    /// Takes the FIRs of one length away; the kernel fades out what of them plays, then frees them.
    public func removeLinearPhase(_ phase: FilterPhase) {
        guard phase.isLinear, linearPhaseSpecs.removeValue(forKey: phase) != nil else { return }
        tl_kernel_set_fir(pointer, phase.kernelMode, nil)
    }

    /// What the FIRs of `phase` in the kernel were made from.
    public func linearPhaseSpec(_ phase: FilterPhase) -> LinearPhaseEQ.Spec? { linearPhaseSpecs[phase] }

    /// Designs the FIRs for `settings` at the length of `phase` (by default the settings' own)
    /// and hands them over, on the calling thread (tests).
    public func setLinearPhase(settings: DSPSettings, phase: FilterPhase? = nil) {
        if let fir = LinearPhaseEQ.prepare(LinearPhaseEQ.Spec(settings: settings, sampleRate: sampleRate, phase: phase)) {
            setLinearPhase(fir)
        }
    }

    /// Samples of delay the kernel adds at the configured rate with Virtual Speakers on or off and
    /// the EQ at `phase`, once that plays: the limiter's look-ahead and what the convolutions add.
    /// What a host compensates (the Audio Unit's latency).
    public func latency(virtualSpeakers: Bool, phase: FilterPhase, convolution: Bool = false) -> Int {
        var p = tl_params()
        tl_params_init(&p)
        p.virtual_speakers_enabled = virtualSpeakers ? 1 : 0
        p.convolution_enabled = convolution ? 1 : 0
        p.linear_phase = phase.kernelMode
        return Int(tl_kernel_latency(pointer, &p))
    }

    /// Frees sets the IO thread is done with.
    public func collectReleasedSets() {
        tl_kernel_collect(pointer)
    }

    public func setSettings(_ settings: DSPSettings, sampleRate: Double, levelMatchedBypass: Bool = true,
                            simulation: DeviceSimulation? = nil, simulating: Bool = false,
                            loudness: LoudnessCompensation? = nil, protection: ProtectionParams? = nil) {
        var p = settings.kernelParams(sampleRate: sampleRate, levelMatchedBypass: levelMatchedBypass,
                                      simulation: simulation, simulating: simulating, loudness: loudness, protection: protection)
        tl_kernel_set_params(pointer, &p)
    }

    /// Multichannel outputs: the EQ on the other speakers and each speaker's correction, for
    /// an output with `layout` whose processed stream starts at device channel `firstChannel`.
    public func setSpeakers(_ settings: DSPSettings, layout: SpeakerLayout?, firstChannel: Int = 0, sampleRate: Double) {
        var s = settings.kernelSpeakers(layout: layout, firstChannel: firstChannel, sampleRate: sampleRate)
        tl_kernel_set_speakers(pointer, &s)
    }

    /// The treble band's gain the tonal detector wants, in dB (0 or less). Lock-free.
    public func setTrebleGuardTonalCut(_ db: Double) {
        tl_kernel_set_guard_gain(pointer, Float(dbToLinear(min(0, db))))
    }

    public func setSourceGain(_ gain: Float, at index: Int) {
        tl_kernel_set_source_gain(pointer, Int32(index), gain)
    }

    public func readMeters(sourceCount: Int) -> KernelMeters {
        var m = tl_meters()
        tl_kernel_read_meters(pointer, &m)
        var out = KernelMeters()
        out.peakL = m.peak_l
        out.peakR = m.peak_r
        out.rmsL = m.rms_l
        out.rmsR = m.rms_r
        out.gainReductionDB = m.gain_reduction_db
        out.clippedSamples = m.clipped_samples
        out.ioCycles = m.io_cycles
        out.levelEnergyL = m.level_energy_l
        out.levelEnergyR = m.level_energy_r
        out.levelSamples = m.level_samples
        out.trebleGuardReductionDB = m.guard_reduction_db
        out.trebleGuardSpikes = m.guard_spikes
        out.trebleGuardCaps = m.guard_caps
        out.sourcePeaks = withUnsafeBytes(of: &m.source_peak) { raw in
            Array(raw.bindMemory(to: Float.self).prefix(min(sourceCount, Self.maxSources)))
        }
        return out
    }

    /// Fills `buffer` with the newest analyzer samples. `post` selects the processed signal.
    @discardableResult
    public func copyAnalyzer(post: Bool, into buffer: inout [Float]) -> UInt64 {
        let count = UInt32(min(buffer.count, Self.analyzerCapacity))
        return buffer.withUnsafeMutableBufferPointer {
            tl_kernel_copy_analyzer(pointer, post ? 1 : 0, $0.baseAddress!, count)
        }
    }
}
