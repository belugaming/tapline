import Foundation

/// The normal equal-loudness-level contours of ISO 226:2023: the sound pressure level a pure
/// tone needs to sound as loud as a 1 kHz tone at a given loudness level (phon). Formula (1) of
/// the standard with its Table 1 parameters, for the third-octave frequencies 20 Hz ... 12.5 kHz.
public enum EqualLoudness {
    public static let frequencies: [Double] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800,
        1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10_000, 12_500,
    ]
    /// Exponent for loudness perception.
    static let alpha: [Double] = [
        0.635, 0.602, 0.569, 0.537, 0.509, 0.482, 0.456, 0.433, 0.412, 0.391, 0.373, 0.357, 0.343, 0.330, 0.320, 0.311, 0.303,
        0.300, 0.295, 0.292, 0.290, 0.290, 0.289, 0.289, 0.289, 0.293, 0.303, 0.323, 0.354,
    ]
    /// Magnitude of the linear transfer function normalized at 1 kHz, dB.
    static let transfer: [Double] = [
        -31.5, -27.2, -23.1, -19.3, -16.1, -13.1, -10.4, -8.2, -6.3, -4.6, -3.2, -2.1, -1.2, -0.5, 0.0, 0.4, 0.5,
        0.0, -2.7, -4.2, -1.2, 1.4, 2.3, 1.0, -2.3, -7.2, -11.2, -10.9, -3.5,
    ]
    /// Threshold of hearing, dB.
    static let threshold: [Double] = [
        78.1, 68.7, 59.5, 51.1, 44.0, 37.5, 31.5, 26.5, 22.1, 17.9, 14.4, 11.4, 8.6, 6.2, 4.4, 3.0, 2.2,
        2.4, 3.5, 1.7, -1.3, -4.2, -6.0, -5.4, -1.5, 6.0, 12.6, 13.9, 12.3,
    ]

    /// The range the standard's formula is normative for (90 phon only up to 4 kHz; the
    /// contours are used a little beyond it).
    public static let phonRange: ClosedRange<Double> = 20...100

    /// Sound pressure level in dB of the contour `phon` at the table frequency `index`.
    static func level(phon: Double, index i: Int) -> Double {
        let a = alpha[i], lu = transfer[i], tf = threshold[i]
        let inner = pow(4e-10, 0.3 - a) * (pow(10, 0.03 * phon) - pow(10, 0.072)) + pow(10, a * (tf + lu) / 10)
        return 10 / a * log10(inner) - lu
    }

    /// Sound pressure level in dB of the contour `phon` at `frequency`: interpolated on a log
    /// frequency axis between the table's frequencies and held beyond its ends.
    public static func soundPressureLevel(phon: Double, frequency: Double) -> Double {
        let f = frequencies
        if frequency <= f[0] { return level(phon: phon, index: 0) }
        if frequency >= f[f.count - 1] { return level(phon: phon, index: f.count - 1) }
        let upper = f.firstIndex { $0 >= frequency } ?? f.count - 1
        if f[upper] == frequency { return level(phon: phon, index: upper) }
        let lower = upper - 1
        let t = log(frequency / f[lower]) / log(f[upper] / f[lower])
        let a = level(phon: phon, index: lower), b = level(phon: phon, index: upper)
        return a + (b - a) * t
    }

    /// The boost at `frequency` that makes playback turned down from `reference` to `listening`
    /// phon keep the tonal balance it had at the reference: the difference between the two
    /// contours, less the turn-down. 0 at 1 kHz, and nothing when not turned down.
    public static func compensationDB(frequency: Double, listening: Double, reference: Double) -> Double {
        let reference = reference.clamped(to: phonRange)
        let listening = listening.clamped(to: phonRange.lowerBound...reference)
        guard listening < reference else { return 0 }
        return soundPressureLevel(phon: listening, frequency: frequency)
            - soundPressureLevel(phon: reference, frequency: frequency)
            + (reference - listening)
    }
}

/// Where loudness compensation takes the listening level from.
public enum LoudnessLevelSource: String, Codable, Hashable, Sendable, CaseIterable {
    /// The output's own volume control in macOS, when it has one; else the manual level.
    case automatic
    /// The manual listening level: for outputs whose volume is a knob on the device.
    case manual
}

/// Loudness compensation at one listening level: a low shelf and a gentle high shelf fitted to
/// the equal-loudness contour difference (see `EqualLoudness.compensationDB`).
public struct LoudnessCompensation: Hashable, Sendable {
    public static let lowShelfFrequency = 150.0
    public static let lowShelfQ = 0.5
    public static let highShelfFrequency = 10_000.0
    public static let highShelfQ = 0.5
    public static let maxBassDB = 12.0
    public static let maxTrebleDB = 6.0

    public var listeningPhon: Double
    public var referencePhon: Double
    public var lowGainDB: Double
    public var highGainDB: Double

    /// Fits the shelves to the contour difference (capped at `maxBassDB`) by least squares on a
    /// sixth-octave grid from 20 Hz to 16 kHz, then caps them.
    public init(listeningPhon: Double, referencePhon: Double) {
        let reference = referencePhon.clamped(to: EqualLoudness.phonRange)
        let listening = listeningPhon.clamped(to: EqualLoudness.phonRange.lowerBound...reference)
        self.listeningPhon = listening
        self.referencePhon = reference
        guard listening < reference - 0.01 else {
            lowGainDB = 0
            highGainDB = 0
            return
        }
        let grid = Self.grid
        let target = grid.map { min(EqualLoudness.compensationDB(frequency: $0, listening: listening, reference: reference), Self.maxBassDB) }
        let low = Self.lowShape, high = Self.highShape
        var a11 = 0.0, a12 = 0.0, a22 = 0.0, b1 = 0.0, b2 = 0.0
        for i in grid.indices {
            a11 += low[i] * low[i]
            a12 += low[i] * high[i]
            a22 += high[i] * high[i]
            b1 += low[i] * target[i]
            b2 += high[i] * target[i]
        }
        let det = a11 * a22 - a12 * a12
        var gl = (b1 * a22 - b2 * a12) / det
        var gh = (a11 * b2 - a12 * b1) / det
        let clampedLow = gl.clamped(to: 0...Self.maxBassDB)
        if clampedLow != gl {
            // Refit the treble around the capped bass.
            gl = clampedLow
            gh = grid.indices.reduce(0) { $0 + high[$1] * (target[$1] - gl * low[$1]) } / a22
        }
        lowGainDB = gl.isFinite ? gl : 0
        highGainDB = gh.isFinite ? gh.clamped(to: 0...Self.maxTrebleDB) : 0
    }

    public var isNeutral: Bool { lowGainDB < 0.01 && highGainDB < 0.01 }

    /// The two shelves as bands (both channels).
    public var bands: [EQBand] {
        [EQBand(type: .lowShelf, frequency: Self.lowShelfFrequency, gain: lowGainDB, q: Self.lowShelfQ),
         EQBand(type: .highShelf, frequency: Self.highShelfFrequency, gain: highGainDB, q: Self.highShelfQ)]
    }

    /// What the shelves do at `frequency`, dB.
    public func responseDB(at frequency: Double, sampleRate: Double = 48_000) -> Double {
        bands.reduce(0) { $0 + BiquadCoefficients(band: $1, sampleRate: sampleRate).magnitudeDB(at: frequency, sampleRate: sampleRate) }
    }

    static let grid: [Double] = (0..<60).map { 20 * pow(2, Double($0) / 6) }.filter { $0 <= 16_000 }
    // The shelves' response per dB of gain (designed at 6 dB): close to linear in the gain.
    static let lowShape: [Double] = shape(.lowShelf, lowShelfFrequency, lowShelfQ)
    static let highShape: [Double] = shape(.highShelf, highShelfFrequency, highShelfQ)
    private static func shape(_ type: FilterType, _ f: Double, _ q: Double) -> [Double] {
        let c = BiquadCoefficients.design(type: type, frequency: f, gainDB: 6, q: q, sampleRate: 48_000)
        return grid.map { c.magnitudeDB(at: $0, sampleRate: 48_000) / 6 }
    }
}

extension EffectsSettings {
    /// The listening level loudness compensation follows: the reference plus the output's
    /// volume (`outputVolumeDB`, 0 at full volume) in automatic mode when the output has a
    /// volume control in macOS, else the manual level.
    public func loudnessListeningPhon(outputVolumeDB: Double?) -> Double {
        let reference = loudnessReferencePhon.clamped(to: Self.loudnessReferenceRange)
        if loudnessLevelSource == .automatic, let db = outputVolumeDB, db.isFinite {
            return (reference + min(db, 0)).clamped(to: EqualLoudness.phonRange.lowerBound...reference)
        }
        return loudnessManualPhon.clamped(to: EqualLoudness.phonRange.lowerBound...reference)
    }

    /// The compensation that plays with the output's volume at `outputVolumeDB` (nil: the
    /// output has no volume control Tapline can read); nil while it is switched off.
    public func loudnessCompensation(outputVolumeDB: Double?) -> LoudnessCompensation? {
        guard loudnessEnabled else { return nil }
        return LoudnessCompensation(listeningPhon: loudnessListeningPhon(outputVolumeDB: outputVolumeDB),
                                    referencePhon: loudnessReferencePhon.clamped(to: Self.loudnessReferenceRange))
    }
}
