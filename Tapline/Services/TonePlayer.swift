import AVFoundation
import CoreAudio
import Foundation
import Synchronization
import TaplineCore

/// Plays the hearing test's pulsed tones on one ear of an output device.
///
/// Like the room measurement's sweeps, the tones come from Tapline's own process, which its
/// taps exclude, so the EQ does not touch them. The render block only reads atomics and
/// keeps its phase in memory set up beforehand: it never allocates, locks or calls into
/// Objective-C. Frequency, level and ear change only at the start of a pulse, so a change
/// never clicks.
@MainActor
final class TonePlayer {
    /// What the main thread asks for; the render block latches it at each pulse start.
    private final class Request: Sendable {
        let frequencyBits = Atomic<UInt64>(1000.0.bitPattern)
        let amplitudeBits = Atomic<UInt32>(Float(0).bitPattern)
        /// 0 = left, 1 = right.
        let channel = Atomic<Int>(0)
        let pulsing = Atomic<Bool>(false)
    }

    /// Touched only by the render thread once playing.
    private final class RenderState: @unchecked Sendable {
        var phase = 0.0
        var position = 0
        var active = false
        var increment = 0.0
        var amplitude: Float = 0
        var channel = 0
    }

    /// Pulses: 230 ms on (with 25 ms raised-cosine ramps), 270 ms off.
    nonisolated static let pulseOn = 0.23
    nonisolated static let pulsePeriod = 0.5
    nonisolated static let ramp = 0.025
    /// Nothing the player plays is louder than this, in dBFS (peak), whatever it is asked.
    nonisolated static let ceilingDB = -20.0

    private let request = Request()
    private var engine: AVAudioEngine?
    private(set) var isRunning = false

    /// Opens `device` and starts the (silent) render loop.
    func start(on device: AudioDevice) throws {
        stop()
        let engine = AVAudioEngine()
        do {
            try ObjCException.catching { try engine.outputNode.auAudioUnit.setDeviceID(device.id) }
        } catch {
            throw TonePlayerError.audio(String(localized: "Could not open the audio device: \(error.localizedDescription)"))
        }
        let hardwareRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let rate = hardwareRate > 0 ? hardwareRate : device.sampleRate
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else {
            throw TonePlayerError.audio(String(localized: "Could not prepare the test tone."))
        }

        let source = Self.makeSource(format: format, rate: rate, request: request)

        do {
            try ObjCException.catching {
                engine.attach(source)
                engine.connect(source, to: engine.mainMixerNode, format: format)
                engine.mainMixerNode.outputVolume = 1
                engine.prepare()
                try engine.start()
            }
        } catch {
            try? ObjCException.catching { engine.stop() }
            throw TonePlayerError.audio(String(localized: "Could not start the audio device: \(error.localizedDescription)"))
        }
        self.engine = engine
        isRunning = true
    }

    /// Nonisolated, so the render block is not tied to the main actor (Swift would check
    /// that on the render thread and stop the app).
    private nonisolated static func makeSource(format: AVAudioFormat, rate: Double, request: Request) -> AVAudioSourceNode {
        let state = RenderState()
        let periodFrames = Int(Self.pulsePeriod * rate)
        let onFrames = Int(Self.pulseOn * rate)
        let rampFrames = max(1, Int(Self.ramp * rate))
        let twoPi = 2 * Double.pi

        return AVAudioSourceNode(format: format) { isSilence, _, frameCount, bufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            let frames = Int(frameCount)
            guard buffers.count >= 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            var silent = true
            for i in 0..<frames {
                if state.position == 0 {
                    // A pulse starts: take over what is asked now.
                    state.active = request.pulsing.load(ordering: .relaxed)
                    let f = Double(bitPattern: request.frequencyBits.load(ordering: .relaxed))
                    state.increment = twoPi * min(max(f, 20), rate * 0.45) / rate
                    state.amplitude = Float(bitPattern: request.amplitudeBits.load(ordering: .relaxed))
                    state.channel = request.channel.load(ordering: .relaxed)
                    state.phase = 0
                }
                var sample: Float = 0
                if state.active, state.position < onFrames {
                    let p = state.position
                    var gate = 1.0
                    if p < rampFrames {
                        gate = 0.5 - 0.5 * cos(Double.pi * Double(p) / Double(rampFrames))
                    } else if p > onFrames - rampFrames {
                        gate = 0.5 - 0.5 * cos(Double.pi * Double(onFrames - p) / Double(rampFrames))
                    }
                    sample = state.amplitude * Float(gate * sin(state.phase))
                    state.phase += state.increment
                    if state.phase > twoPi { state.phase -= twoPi }
                    silent = false
                }
                left[i] = state.channel == 0 ? sample : 0
                right[i] = state.channel == 1 ? sample : 0
                // Idle: wait at the start of a period so the next pulse begins right away.
                state.position = state.active ? (state.position + 1) % periodFrames : 0
            }
            isSilence.pointee = ObjCBool(silent)
            return noErr
        }
    }

    /// Pulses `frequency` on `ear` at `levelDB` dBFS (peak), from the next pulse on.
    func play(frequency: Double, levelDB: Double, ear: HearingTest.Ear) {
        let db = min(levelDB, Self.ceilingDB)
        request.frequencyBits.store(frequency.bitPattern, ordering: .relaxed)
        request.amplitudeBits.store(Float(pow(10, db / 20)).bitPattern, ordering: .relaxed)
        request.channel.store(ear == .left ? 0 : 1, ordering: .relaxed)
        request.pulsing.store(true, ordering: .relaxed)
    }

    /// Silent after the pulse playing now.
    func pause() {
        request.pulsing.store(false, ordering: .relaxed)
    }

    func stop() {
        request.pulsing.store(false, ordering: .relaxed)
        if let engine { try? ObjCException.catching { engine.stop() } }
        engine = nil
        isRunning = false
    }
}

enum TonePlayerError: LocalizedError {
    case audio(String)
    var errorDescription: String? {
        switch self { case .audio(let m): m }
    }
}
