import Accelerate
import Foundation

// Hearing protection: an estimate of the sound pressure level at the ears from the digital level
// and a per-output calibration, a daily noise dose, a ceiling, a sustained-level guard and the
// treble guard. An estimate, not a measurement and not a medical device.

/// Digital levels: dBFS where a full-scale sine is 0 dBFS (AES17), so a sine of peak `a` has a
/// mean square of a^2 / 2.
public enum DigitalLevel {
    public static func dbfs(meanSquare: Double) -> Double {
        10 * log10(max(2 * meanSquare, 1e-20))
    }

    public static func meanSquare(dbfs: Double) -> Double {
        pow(10, dbfs / 10) / 2
    }
}

/// The A-weighting of IEC 61672-1, as the analog curve.
public enum AWeighting {
    public static func gainDB(at frequency: Double) -> Double {
        let f2 = frequency * frequency
        let c1 = 20.598997 * 20.598997, c2 = 107.65265 * 107.65265, c3 = 737.86223 * 737.86223, c4 = 12194.217 * 12194.217
        let ra = c4 * f2 * f2 / ((f2 + c1) * sqrt((f2 + c2) * (f2 + c3)) * (f2 + c4))
        return 20 * log10(ra) + 2.0
    }
}

/// How the digital level of one output becomes dB SPL at the ears.
public struct SPLCalibration: Codable, Hashable, Sendable {
    public enum Method: String, Codable, Hashable, Sendable, CaseIterable {
        /// The headphones' sensitivity and the output's voltage at full scale.
        case specs
        /// A 1 kHz tone at a known level, read off an SPL meter (a phone app): rough.
        case measured
    }

    public enum SensitivityUnit: String, Codable, Hashable, Sendable, CaseIterable {
        case perMilliwatt
        case perVolt
    }

    public var method: Method
    /// dB SPL at 1 mW or at 1 V rms.
    public var sensitivity: Double
    public var sensitivityUnit: SensitivityUnit
    /// Needed for dB/mW.
    public var impedanceOhms: Double
    /// V rms of a full-scale sine at the output (at full software volume, or at the knob's
    /// position for outputs with their volume on the device).
    public var outputVolts: Double
    /// The calibration tone's level in dBFS and what the SPL meter showed.
    public var toneDBFS: Double
    public var measuredSPL: Double
    /// The output's volume in dB when measured; nil: macOS has no volume for it (a knob), and
    /// the estimate only holds at the knob position used when calibrating.
    public var volumeDBAtCalibration: Double?

    public init(method: Method = .specs, sensitivity: Double = 100, sensitivityUnit: SensitivityUnit = .perVolt,
                impedanceOhms: Double = 32, outputVolts: Double = 1, toneDBFS: Double = -20, measuredSPL: Double = 75,
                volumeDBAtCalibration: Double? = nil) {
        self.method = method
        self.sensitivity = sensitivity
        self.sensitivityUnit = sensitivityUnit
        self.impedanceOhms = impedanceOhms
        self.outputVolts = outputVolts
        self.toneDBFS = toneDBFS
        self.measuredSPL = measuredSPL
        self.volumeDBAtCalibration = volumeDBAtCalibration
    }

    public static let sensitivityRange: ClosedRange<Double> = 70...130
    public static let impedanceRange: ClosedRange<Double> = 1...1000
    public static let voltsRange: ClosedRange<Double> = 0.01...30
    public static let measuredRange: ClosedRange<Double> = 30...130
    public static let toneRange: ClosedRange<Double> = -60...0

    /// Whether the numbers are plausible enough to protect with.
    public var isValid: Bool {
        switch method {
        case .specs:
            return Self.sensitivityRange.contains(sensitivity) && Self.voltsRange.contains(outputVolts)
                && (sensitivityUnit == .perVolt || Self.impedanceRange.contains(impedanceOhms))
        case .measured:
            return Self.measuredRange.contains(measuredSPL) && Self.toneRange.contains(toneDBFS)
        }
    }

    /// dB SPL of a full-scale sine (0 dBFS) with the output's volume at 0 dB.
    public var fullScaleSPL: Double? {
        guard isValid else { return nil }
        switch method {
        case .specs:
            switch sensitivityUnit {
            case .perVolt: return sensitivity + 20 * log10(outputVolts)
            case .perMilliwatt: return sensitivity + 10 * log10(outputVolts * outputVolts / impedanceOhms * 1000)
            }
        case .measured:
            return measuredSPL - toneDBFS - (volumeDBAtCalibration ?? 0)
        }
    }

    /// The estimate at a digital level (`levelDBFS`, A-weighted for dB(A)) with the output's
    /// volume at `volumeDB` (nil: none in macOS).
    public func spl(levelDBFS: Double, volumeDB: Double?) -> Double? {
        guard let fs = fullScaleSPL else { return nil }
        return levelDBFS + fs + (volumeDB ?? 0)
    }

    /// The limiter ceiling (linear peak) that keeps a sine below `spl` dB SPL; at most full
    /// scale, at least -60 dBFS. nil without a valid calibration.
    public func digitalCeiling(spl: Double, volumeDB: Double?) -> Double? {
        guard let fs = fullScaleSPL else { return nil }
        let db = spl - fs - (volumeDB ?? 0)
        return pow(10, min(max(db, -60), 0) / 20)
    }

    /// How rough the estimate is, in dB either way.
    public var uncertaintyDB: Double { method == .measured ? 5 : 3 }
}

/// Typical output voltages Tapline can offer for outputs it knows. Approximate.
public struct OutputVoltagePreset: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let volts: Double

    public static let macHeadphoneJack = [
        OutputVoltagePreset(id: "mac-low", name: String(localized: "Mac headphone jack, headphones under 150 Ω (about 1.25 V)"), volts: 1.25),
        OutputVoltagePreset(id: "mac-high", name: String(localized: "Mac headphone jack, high-impedance headphones (about 3 V)"), volts: 3),
    ]
}

/// The daily noise dose, NIOSH style: 85 dB(A) for 8 hours is 100 %, every 3 dB more halves the
/// time. Levels below 80 dB(A) do not count. Resets at local midnight.
public struct NoiseDose: Codable, Hashable, Sendable {
    public static let criterionDBA = 85.0
    public static let exchangeDB = 3.0
    public static let criterionSeconds = 8.0 * 3600
    public static let thresholdDBA = 80.0

    /// The local day it counts, yyyy-MM-dd.
    public var day: String
    public var percent: Double = 0
    /// Seconds above the threshold.
    public var exposureSeconds: Double = 0

    public init(day: String) { self.day = day }

    public init(date: Date, calendar: Calendar = .current) {
        self.init(day: Self.dayKey(date, calendar: calendar))
    }

    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// How long `levelDBA` may last per day.
    public static func allowedSeconds(levelDBA: Double) -> Double {
        criterionSeconds / pow(2, (levelDBA - criterionDBA) / exchangeDB)
    }

    public mutating func add(levelDBA: Double, seconds: Double, at date: Date, calendar: Calendar = .current) {
        let key = Self.dayKey(date, calendar: calendar)
        if key != day { self = NoiseDose(day: key) }
        guard levelDBA.isFinite, seconds > 0, levelDBA >= Self.thresholdDBA else { return }
        percent += seconds / Self.allowedSeconds(levelDBA: levelDBA) * 100
        exposureSeconds += seconds
    }

    /// Today's dose as seen at `date`: 0 once the day is over.
    public func percent(at date: Date, calendar: Calendar = .current) -> Double {
        Self.dayKey(date, calendar: calendar) == day ? percent : 0
    }
}

/// Short-term level from the kernel's running energy totals: the energy-mean over the last
/// `window` seconds of readings.
public struct ShortTermLevel: Sendable {
    public var window: Double
    private var chunks: [(energy: Double, samples: Double)] = []
    private var last: (l: Double, r: Double, n: UInt64)?

    public init(window: Double = 1) { self.window = window }

    /// Feeds the kernel's totals; returns the A-weighted mean square of the louder channel over
    /// the window, or nil while nothing was measured.
    public mutating func ingest(energyL: Double, energyR: Double, samples: UInt64, sampleRate: Double) -> Double? {
        defer { last = (energyL, energyR, samples) }
        guard let last, samples > last.n, energyL >= last.l, energyR >= last.r else {
            if let last, samples < last.n { chunks.removeAll() }
            return meanSquare
        }
        let n = Double(samples - last.n)
        chunks.append((max(energyL - last.l, energyR - last.r), n))
        var total = chunks.reduce(0) { $0 + $1.samples }
        while chunks.count > 1, total - chunks[0].samples >= window * sampleRate {
            total -= chunks[0].samples
            chunks.removeFirst()
        }
        return meanSquare
    }

    public var meanSquare: Double? {
        let n = chunks.reduce(0) { $0 + $1.samples }
        guard n > 0 else { return nil }
        return chunks.reduce(0) { $0 + $1.energy } / n
    }

    public mutating func reset() {
        chunks.removeAll()
        last = nil
    }
}

/// Turns the output down gently while the average level over the last minute stays above a
/// threshold, and back up when it falls clearly below. Works on the level before its own
/// attenuation, so it settles where the minute's average meets the threshold.
public struct SustainedLevelGuard: Sendable {
    public static let window = 60.0
    public static let maxAttenuationDB = 12.0
    public static let downRateDBPerSecond = 0.5
    public static let upRateDBPerSecond = 0.25
    public static let minimumSeconds = 10.0

    public var thresholdDBA: Double
    public private(set) var attenuationDB = 0.0
    private var seconds: [(power: Double, seconds: Double)] = []
    private var engaged = false

    public init(thresholdDBA: Double) { self.thresholdDBA = thresholdDBA }

    /// The average over the last minute, before this guard's attenuation.
    public var minuteLevelDBA: Double? {
        let t = seconds.reduce(0) { $0 + $1.seconds }
        guard t >= Self.minimumSeconds else { return nil }
        return 10 * log10(max(seconds.reduce(0) { $0 + $1.power * $1.seconds } / t, 1e-20))
    }

    /// `levelDBA`: what was measured after the attenuation. Returns true when the guard starts
    /// turning down (for a notification).
    public mutating func update(levelDBA: Double, seconds dt: Double) -> Bool {
        guard dt > 0, levelDBA.isFinite else { return false }
        let before = levelDBA - attenuationDB
        seconds.append((pow(10, before / 10), dt))
        var total = seconds.reduce(0) { $0 + $1.seconds }
        while seconds.count > 1, total - seconds[0].seconds >= Self.window {
            total -= seconds[0].seconds
            seconds.removeFirst()
        }
        guard let minute = minuteLevelDBA else { return false }
        let target = max(min(0, thresholdDBA - minute), -Self.maxAttenuationDB)
        if target < attenuationDB {
            attenuationDB = max(target, attenuationDB - Self.downRateDBPerSecond * dt)
        } else if minute < thresholdDBA - 3 || target > attenuationDB + 3 {
            attenuationDB = min(target, attenuationDB + Self.upRateDBPerSecond * dt)
        }
        let started = !engaged && attenuationDB < -1
        if attenuationDB < -1 { engaged = true } else if attenuationDB > -0.1 { engaged = false }
        return started
    }

    public mutating func reset() {
        seconds.removeAll()
        attenuationDB = 0
        engaged = false
    }
}

/// At most one notification per kind per interval. Repeats in between are counted and either
/// merged into the next one or sent as a summary once the interval has passed.
public struct NotificationThrottle: Sendable {
    public var interval: TimeInterval
    private var lastSent: [String: Date] = [:]
    private var held: [String: (count: Int, since: Date)] = [:]

    public init(interval: TimeInterval = 30) { self.interval = interval }

    /// An event of `kind` at `date`: the number of earlier held repeats to mention if it should
    /// be sent now, or nil to hold it.
    public mutating func event(_ kind: String, at date: Date) -> Int? {
        if let last = lastSent[kind], date.timeIntervalSince(last) < interval {
            let h = held[kind]
            held[kind] = ((h?.count ?? 0) + 1, h?.since ?? date)
            return nil
        }
        let repeats = held.removeValue(forKey: kind)?.count ?? 0
        lastSent[kind] = date
        return repeats
    }

    /// Held repeats whose interval is over, to send as a summary: kind, how many, since when.
    public mutating func due(at date: Date) -> [(kind: String, count: Int, since: Date)] {
        var out: [(String, Int, Date)] = []
        for (kind, h) in held.sorted(by: { $0.key < $1.key }) {
            guard let last = lastSent[kind], date.timeIntervalSince(last) >= interval else { continue }
            out.append((kind, h.count, h.since))
            held[kind] = nil
            lastSent[kind] = date
        }
        return out
    }
}

/// How eagerly the treble guard reacts.
public enum TrebleGuardSensitivity: String, Codable, Hashable, Sendable, CaseIterable {
    case low, medium, high

    /// How far above its own recent level (and the rest of the music) the band must jump.
    public var spikeDB: Double {
        switch self {
        case .low: 18
        case .medium: 12
        case .high: 9
        }
    }

    /// How much of the whole signal's power a single treble tone must carry to count.
    public var tonalShareDB: Double {
        switch self {
        case .low: -4
        case .medium: -8
        case .high: -12
        }
    }

    /// How long a tone must hold steady.
    public var tonalSeconds: Double {
        switch self {
        case .low: 1.5
        case .medium: 1.0
        case .high: 0.6
        }
    }
}

/// Finds a single steady tone dominating 2 ... 12 kHz in the analyzer's samples, off the
/// realtime thread, and says how far to turn the band down.
public final class TonalDetector {
    public static let size = 4096
    public static let band: ClosedRange<Double> = 2000...12_000
    public static let maxCutDB = 18.0

    public struct Reading: Equatable, Sendable {
        public var frequency: Double
        /// The tone's power against the whole signal's, dB.
        public var shareDB: Double
        /// The tone's level, dBFS.
        public var levelDBFS: Double
    }

    private let setup: vDSP_DFT_Setup
    private let window: [Float]
    private var steady: (frequency: Double, since: Double, level: Double)?
    private var clock = 0.0
    private var quietSince: Double?
    public private(set) var cutDB = 0.0
    /// The tone being cut, if any.
    public private(set) var tone: Reading?

    public init() {
        setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(Self.size), .FORWARD)!
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: Self.size, isHalfWindow: false)
    }

    deinit { vDSP_DFT_DestroySetup(setup) }

    /// The strongest tone in the band of the last `size` samples.
    public func analyze(_ samples: [Float], sampleRate: Double) -> Reading? {
        guard samples.count >= Self.size, sampleRate > 0 else { return nil }
        let n = Self.size
        let x = vDSP.multiply(Array(samples.suffix(n)), window)
        var re = [Float](repeating: 0, count: n / 2), im = [Float](repeating: 0, count: n / 2)
        var outRe = [Float](repeating: 0, count: n / 2), outIm = [Float](repeating: 0, count: n / 2)
        for i in 0..<n / 2 {
            re[i] = x[2 * i]
            im[i] = x[2 * i + 1]
        }
        vDSP_DFT_Execute(setup, re, im, &outRe, &outIm)
        var power = [Double](repeating: 0, count: n / 2)
        for i in 1..<n / 2 { power[i] = Double(outRe[i] * outRe[i] + outIm[i] * outIm[i]) }
        let binHz = sampleRate / Double(n)
        let first = max(1, Int(20 / binHz)), lo = Int(Self.band.lowerBound / binHz), hi = min(Int(Self.band.upperBound / binHz), n / 2 - 4)
        guard hi > lo + 4 else { return nil }
        let total = power[first..<n / 2].reduce(0, +)
        guard total > 0 else { return nil }
        var peak = lo
        for i in lo...hi where power[i] > power[peak] { peak = i }
        let tonePower = power[(peak - 3)...(peak + 3)].reduce(0, +)
        let share = tonePower / total
        // The tone's level: its share of the signal's mean square.
        let meanSquare = Double(vDSP.meanSquare(Array(samples.suffix(n))))
        return Reading(frequency: Double(peak) * binHz, shareDB: 10 * log10(share),
                       levelDBFS: DigitalLevel.dbfs(meanSquare: meanSquare * share))
    }

    /// Feeds a reading taken `seconds` after the previous one; returns the cut the band
    /// should get (dB, 0 or less).
    @discardableResult
    public func update(_ reading: Reading?, seconds: Double, sensitivity: TrebleGuardSensitivity) -> Double {
        clock += seconds
        let candidate = reading.flatMap { r -> Reading? in
            r.shareDB >= sensitivity.tonalShareDB && r.levelDBFS > -45 ? r : nil
        }
        if let r = candidate {
            if let s = steady, abs(r.frequency - s.frequency) <= max(30, 0.03 * s.frequency), r.levelDBFS > s.level - 6 * (clock - s.since) - 3 {
                if clock - s.since >= sensitivity.tonalSeconds {
                    tone = r
                    cutDB = -min(Self.maxCutDB, 6 + (r.shareDB - sensitivity.tonalShareDB))
                }
            } else {
                steady = (r.frequency, clock, r.levelDBFS)
            }
            quietSince = nil
        } else {
            steady = nil
            if quietSince == nil { quietSince = clock }
            if let q = quietSince, clock - q >= 0.5 {
                cutDB = 0
                tone = nil
            }
        }
        return cutDB
    }

    public func reset() {
        steady = nil
        quietSince = nil
        cutDB = 0
        tone = nil
    }
}

/// One output's hearing protection.
public struct HearingProtectionSettings: Codable, Hashable, Sendable {
    public var calibration: SPLCalibration?
    public var ceilingEnabled = false
    public var ceilingSPL = 100.0
    public var sustainedEnabled = false
    public var sustainedDBA = 90.0
    public var trebleGuardEnabled = false
    public var trebleSensitivity: TrebleGuardSensitivity = .medium
    public var trebleCapEnabled = false
    public var trebleCapDBFS = -12.0

    public static let ceilingRange: ClosedRange<Double> = 70...120
    public static let sustainedRange: ClosedRange<Double> = 70...105
    public static let capRange: ClosedRange<Double> = -40...0

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HearingProtectionSettings()
        calibration = try? c.decodeIfPresent(SPLCalibration.self, forKey: .calibration)
        ceilingEnabled = try c.decodeIfPresent(Bool.self, forKey: .ceilingEnabled) ?? d.ceilingEnabled
        ceilingSPL = try c.decodeIfPresent(Double.self, forKey: .ceilingSPL) ?? d.ceilingSPL
        sustainedEnabled = try c.decodeIfPresent(Bool.self, forKey: .sustainedEnabled) ?? d.sustainedEnabled
        sustainedDBA = try c.decodeIfPresent(Double.self, forKey: .sustainedDBA) ?? d.sustainedDBA
        trebleGuardEnabled = try c.decodeIfPresent(Bool.self, forKey: .trebleGuardEnabled) ?? d.trebleGuardEnabled
        trebleSensitivity = (try? c.decodeIfPresent(TrebleGuardSensitivity.self, forKey: .trebleSensitivity)) ?? d.trebleSensitivity
        trebleCapEnabled = try c.decodeIfPresent(Bool.self, forKey: .trebleCapEnabled) ?? d.trebleCapEnabled
        trebleCapDBFS = try c.decodeIfPresent(Double.self, forKey: .trebleCapDBFS) ?? d.trebleCapDBFS
    }

    public var isCalibrated: Bool { calibration?.fullScaleSPL != nil }
}

/// What hearing protection adds to the kernel's parameters.
public struct ProtectionParams: Hashable, Sendable {
    /// Lowers the limiter's ceiling to this (linear peak) and switches it on.
    public var ceiling: Double?
    /// The sustained-level guard's attenuation, dB (0 or less).
    public var attenuationDB: Double = 0
    public var trebleGuard: TrebleGuardSensitivity?
    /// The treble band's absolute cap, dBFS (sine), or nil.
    public var trebleCapDBFS: Double?
    public var levelMeter = false

    public init(ceiling: Double? = nil, attenuationDB: Double = 0, trebleGuard: TrebleGuardSensitivity? = nil,
                trebleCapDBFS: Double? = nil, levelMeter: Bool = false) {
        self.ceiling = ceiling
        self.attenuationDB = attenuationDB
        self.trebleGuard = trebleGuard
        self.trebleCapDBFS = trebleCapDBFS
        self.levelMeter = levelMeter
    }

    /// From one output's settings, its volume (nil: none in macOS) and the guard's attenuation.
    public init(_ s: HearingProtectionSettings, volumeDB: Double?, attenuationDB: Double) {
        self.init()
        let calibrated = s.calibration.flatMap(\.fullScaleSPL) != nil
        if calibrated, s.ceilingEnabled {
            ceiling = s.calibration?.digitalCeiling(spl: s.ceilingSPL.clamped(to: HearingProtectionSettings.ceilingRange), volumeDB: volumeDB)
        }
        if calibrated, s.sustainedEnabled { self.attenuationDB = min(0, max(attenuationDB, -SustainedLevelGuard.maxAttenuationDB)) }
        if s.trebleGuardEnabled {
            trebleGuard = s.trebleSensitivity
            if s.trebleCapEnabled { trebleCapDBFS = s.trebleCapDBFS.clamped(to: HearingProtectionSettings.capRange) }
        }
        // The meter only means something with a calibration.
        levelMeter = calibrated
    }
}
