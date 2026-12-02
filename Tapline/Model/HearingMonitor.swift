import AVFoundation
import Foundation
import Observation
import os
import TaplineCore
@preconcurrency import UserNotifications

/// Hearing protection on the app's side: the per-output settings, the estimated level and the
/// daily dose, the sustained-level guard and the tonal detector (both off the realtime thread),
/// and the notifications. The kernel's own parts (limiter ceiling, treble guard, level meter)
/// get their parameters from `protectionParams`.
@MainActor
@Observable
final class HearingMonitor {
    enum EventKind: String, CaseIterable, Codable, Sendable {
        case trebleSpike, trebleTone, ceiling, sustained

        var title: String {
            switch self {
            case .trebleSpike: String(localized: "Sudden loud treble")
            case .trebleTone: String(localized: "Steady treble tone")
            case .ceiling: String(localized: "Level ceiling reached")
            case .sustained: String(localized: "Loud for over a minute")
            }
        }
    }

    /// Per output device (UID).
    private(set) var profiles: [String: HearingProtectionSettings] = [:]
    /// Which kinds of events notify. Global.
    private(set) var notify: [EventKind: Bool] = [:]
    private(set) var dose: NoiseDose

    // Live state for the UI.
    /// Short-term (about 1 s) A-weighted level estimate, dB SPL; nil when not calibrated or silent.
    private(set) var levelDBA: Double?
    private(set) var minuteDBA: Double?
    private(set) var attenuationDB = 0.0
    private(set) var trebleCutDB: Double = 0
    private(set) var tonalCutDB: Double = 0
    /// Shown in the menu bar panel when a notification could not be posted (or was not allowed).
    private(set) var banner: (text: String, date: Date)?
    private(set) var notificationsUnavailable = false
    private(set) var playingTone = false

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var shortTerm = ShortTermLevel(window: 1)
    @ObservationIgnored private var sustained = SustainedLevelGuard(thresholdDBA: 90)
    @ObservationIgnored private let tonal = TonalDetector()
    @ObservationIgnored private var throttle = NotificationThrottle(interval: 30)
    @ObservationIgnored private var lastSpikes: UInt32?
    @ObservationIgnored private var lastCaps: UInt32?
    @ObservationIgnored private var tonalBuffer = [Float](repeating: 0, count: TonalDetector.size)
    @ObservationIgnored private var lastDoseSave = Date()
    @ObservationIgnored private var lastUID = ""
    @ObservationIgnored private var tonePlayer: AVAudioEngine?
    @ObservationIgnored private var toneStop: DispatchWorkItem?
    @ObservationIgnored private let log = Logger(subsystem: "io.github.belugaming.Tapline", category: "hearing")

    private enum Keys {
        static let profiles = "hearingProtection"
        static let notify = "hearingNotifications"
        static let dose = "noiseDose"
        static let askedPermission = "hearingAskedNotificationPermission"
    }

    init() {
        dose = NoiseDose(date: Date())
        if let data = defaults.data(forKey: Keys.profiles),
           let p = try? JSONDecoder().decode([String: HearingProtectionSettings].self, from: data) {
            profiles = p
        }
        if let data = defaults.data(forKey: Keys.notify), let n = try? JSONDecoder().decode([EventKind: Bool].self, from: data) {
            notify = n
        }
        if let data = defaults.data(forKey: Keys.dose), let d = try? JSONDecoder().decode(NoiseDose.self, from: data) {
            dose = d
        }
    }

    // MARK: - Settings

    func settings(for uid: String) -> HearingProtectionSettings { profiles[uid] ?? HearingProtectionSettings() }

    func update(_ uid: String, _ change: (inout HearingProtectionSettings) -> Void) {
        var s = settings(for: uid)
        let before = s
        change(&s)
        guard s != before else { return }
        profiles[uid] = s
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: Keys.profiles) }
        let guards = { (x: HearingProtectionSettings) in x.trebleGuardEnabled || x.ceilingEnabled || x.sustainedEnabled }
        if guards(s) && !guards(before) { requestNotificationPermission() }
        if s.sustainedDBA != before.sustainedDBA || s.sustainedEnabled != before.sustainedEnabled || s.calibration != before.calibration {
            sustained = SustainedLevelGuard(thresholdDBA: s.sustainedDBA)
            attenuationDB = 0
        }
        if !s.trebleGuardEnabled { tonal.reset(); tonalCutDB = 0 }
        if s.calibration != before.calibration { shortTerm.reset(); levelDBA = nil }
    }

    func notifies(_ kind: EventKind) -> Bool { notify[kind] ?? true }

    func setNotifies(_ kind: EventKind, _ on: Bool) {
        notify[kind] = on
        if let data = try? JSONEncoder().encode(notify) { defaults.set(data, forKey: Keys.notify) }
    }

    func dismissBanner() { banner = nil }

    /// What the kernel needs for the output `uid` with its volume at `volumeDB`.
    func protectionParams(uid: String, volumeDB: Double?) -> ProtectionParams {
        ProtectionParams(settings(for: uid), volumeDB: volumeDB, attenuationDB: attenuationDB)
    }

    var dosePercent: Double { dose.percent(at: Date()) }

    func saveDose() {
        if let data = try? JSONEncoder().encode(dose) { defaults.set(data, forKey: Keys.dose) }
        lastDoseSave = Date()
    }

    // MARK: - Metering (main thread, from the meter timer)

    struct Source {
        var name: String?
        var peak: Float
    }

    /// One meter tick. Returns true when the kernel's parameters must be pushed again (the
    /// sustained-level guard moved).
    func tick(_ m: KernelMeters, kernel: DSPKernel, sampleRate: Double, volumeDB: Double?, uid: String,
              sources: [Source], seconds dt: Double) -> Bool {
        let s = settings(for: uid)
        if uid != lastUID {
            lastUID = uid
            shortTerm.reset()
            sustained = SustainedLevelGuard(thresholdDBA: s.sustainedDBA)
            attenuationDB = 0
            tonal.reset()
            tonalCutDB = 0
            kernel.setTrebleGuardTonalCut(0)
        }
        var push = false
        let now = Date()
        // Estimated level and dose.
        let ms = shortTerm.ingest(energyL: m.levelEnergyL, energyR: m.levelEnergyR, samples: m.levelSamples, sampleRate: sampleRate)
        if let cal = s.calibration, let ms, ms > 1e-14 {
            let level = cal.spl(levelDBFS: DigitalLevel.dbfs(meanSquare: ms), volumeDB: volumeDB)
            levelDBA = level
            if let level, dt > 0 {
                dose.add(levelDBA: level, seconds: dt, at: now)
                if s.sustainedEnabled {
                    if sustained.update(levelDBA: level, seconds: dt) {
                        post(.sustained, detail: String(format: String(localized: "About %.0f dB(A) on average over the last minute: turning the volume down gently."), sustained.minuteLevelDBA ?? level))
                    }
                    if abs(sustained.attenuationDB - attenuationDB) >= 0.1 || (sustained.attenuationDB == 0 && attenuationDB != 0) {
                        attenuationDB = sustained.attenuationDB
                        push = true
                    }
                    minuteDBA = sustained.minuteLevelDBA
                }
            }
        } else {
            levelDBA = nil
        }
        if now.timeIntervalSince(lastDoseSave) > 30 { saveDose() }

        // Ceiling: the limiter working hard while the protection's ceiling is the lower one.
        if s.isCalibrated, s.ceilingEnabled, m.gainReductionDB > 3 {
            post(.ceiling, source: loudest(sources), detail: String(format: String(localized: "Held at %.0f dB SPL: turned down by %.0f dB."), s.ceilingSPL, m.gainReductionDB))
        }

        // Treble guard: spikes and caps from the kernel, the tonal detector here.
        trebleCutDB = Double(m.trebleGuardReductionDB)
        if s.trebleGuardEnabled {
            let spikes = m.trebleGuardSpikes, caps = m.trebleGuardCaps
            if let ls = lastSpikes, let lc = lastCaps, spikes != ls || caps != lc {
                kernel.copyAnalyzer(post: false, into: &tonalBuffer)
                let f = tonal.analyze(tonalBuffer, sampleRate: sampleRate)?.frequency
                let what = f.map { String(format: String(localized: "Sudden loud treble (≈%@)"), Self.frequency($0)) } ?? EventKind.trebleSpike.title
                post(.trebleSpike, source: loudest(sources), detail: String(format: String(localized: "%@: turned down by %.0f dB."), what, max(1, m.trebleGuardReductionDB)))
            }
            lastSpikes = spikes
            lastCaps = caps
            kernel.copyAnalyzer(post: false, into: &tonalBuffer)
            let before = tonalCutDB
            tonalCutDB = tonal.update(tonal.analyze(tonalBuffer, sampleRate: sampleRate), seconds: dt, sensitivity: s.trebleSensitivity)
            if tonalCutDB != before { kernel.setTrebleGuardTonalCut(tonalCutDB) }
            if before == 0, tonalCutDB < 0, let tone = tonal.tone {
                post(.trebleTone, source: loudest(sources), detail: String(format: String(localized: "A steady tone at ≈%@ stands out: turned the treble down by %.0f dB."), Self.frequency(tone.frequency), -tonalCutDB))
            }
        } else {
            lastSpikes = nil
            lastCaps = nil
            if tonalCutDB != 0 {
                tonalCutDB = 0
                kernel.setTrebleGuardTonalCut(0)
            }
        }
        for held in throttle.due(at: now) {
            guard let kind = EventKind(rawValue: held.kind), notifies(kind) else { continue }
            deliver(kind, body: String(format: String(localized: "%lld more times since %@."), held.count, held.since.formatted(date: .omitted, time: .shortened)))
        }
        return push
    }

    private func loudest(_ sources: [Source]) -> String? {
        guard let top = sources.max(by: { $0.peak < $1.peak }), top.peak > 0.01 else { return nil }
        return top.name
    }

    static func frequency(_ hz: Double) -> String {
        hz >= 1000 ? String(format: String(localized: "%.1f kHz"), hz / 1000) : String(format: "%.0f Hz", hz)
    }

    // MARK: - Notifications

    private func post(_ kind: EventKind, source: String? = nil, detail: String) {
        log.info("\(kind.rawValue, privacy: .public): \(detail, privacy: .public)")
        guard notifies(kind), let repeats = throttle.event(kind.rawValue, at: Date()) else { return }
        var body = source.map { String(format: String(localized: "From %@. "), $0) + detail } ?? detail
        if repeats > 0 { body += " " + String(format: String(localized: "%lld more times in the last minute."), repeats) }
        deliver(kind, body: body)
    }

    private func deliver(_ kind: EventKind, body: String) {
        guard !notificationsUnavailable else {
            banner = (kind.title + " — " + body, Date())
            return
        }
        let content = UNMutableNotificationContent()
        content.title = kind.title
        content.body = body
        content.threadIdentifier = "hearing." + kind.rawValue
        let request = UNNotificationRequest(identifier: "hearing.\(kind.rawValue).\(UUID().uuidString)", content: content, trigger: nil)
        let text = kind.title + " — " + body
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            guard allowed else {
                DispatchQueue.main.async { MainActor.assumeIsolated { self.fallBack(text, reason: "not authorized") } }
                return
            }
            UNUserNotificationCenter.current().add(request) { error in
                guard let error else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self.fallBack(text, reason: error.localizedDescription) } }
            }
        }
    }

    private func fallBack(_ text: String, reason: String) {
        log.error("notification not posted (\(reason, privacy: .public)); showing it in the menu bar panel")
        banner = (text, Date())
    }

    /// Asked the first time a guard is switched on, never at launch.
    private func requestNotificationPermission() {
        guard !defaults.bool(forKey: Keys.askedPermission) else { return }
        defaults.set(true, forKey: Keys.askedPermission)
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if !granted || error != nil {
                        // Ad-hoc signed builds may be refused: the panel's banner takes over.
                        self.notificationsUnavailable = true
                        self.log.error("notifications refused: \(error?.localizedDescription ?? "denied", privacy: .public)")
                    }
                }
            }
        }
    }

    // MARK: - Calibration tone

    static let toneDBFS = -20.0

    /// Plays a 1 kHz sine at `toneDBFS` (AES17: a full-scale sine is 0 dBFS) straight to
    /// `output`, past Tapline's own processing, for `seconds`.
    func playCalibrationTone(on output: AudioDevice, seconds: Double = 20) {
        stopCalibrationTone()
        let engine = AVAudioEngine()
        do {
            try ObjCException.catching { try engine.outputNode.auAudioUnit.setDeviceID(output.id) }
            let rate = engine.outputNode.outputFormat(forBus: 0).sampleRate > 0 ? engine.outputNode.outputFormat(forBus: 0).sampleRate : 48_000
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate)) else { return }
            buffer.frameLength = AVAudioFrameCount(rate)
            let a = Float(pow(10, Self.toneDBFS / 20))
            for ch in 0..<2 {
                let p = buffer.floatChannelData![ch]
                for i in 0..<Int(rate) { p[i] = a * Float(sin(2 * Double.pi * 1000 * Double(i) / rate)) }
            }
            let node = AVAudioPlayerNode()
            try ObjCException.catching {
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: format)
                engine.mainMixerNode.outputVolume = 1
                engine.prepare()
                try engine.start()
                node.scheduleBuffer(buffer, at: nil, options: .loops)
                node.play()
            }
        } catch {
            log.error("calibration tone: \(error.localizedDescription, privacy: .public)")
            return
        }
        tonePlayer = engine
        playingTone = true
        let stop = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.stopCalibrationTone() } }
        toneStop = stop
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: stop)
    }

    func stopCalibrationTone() {
        toneStop?.cancel()
        toneStop = nil
        if let engine = tonePlayer { try? ObjCException.catching { engine.stop() } }
        tonePlayer = nil
        playingTone = false
    }
}
