import Foundation

/// A simple per-ear threshold test on headphones: pulsed tones, one frequency and ear at a time,
/// with an up/down staircase. Levels are in dBFS of the test tone (a sine's peak at 0 dBFS),
/// not dB HL or SPL: nothing is calibrated, so the result is a relative curve for these
/// headphones at this volume, not a medical hearing test.
public enum HearingTest {
    public enum Ear: String, Codable, CaseIterable, Sendable, Identifiable {
        case left, right
        public var id: String { rawValue }
        public var other: Ear { self == .left ? .right : .left }
        public var channels: EQChannels { self == .left ? .left : .right }
    }

    /// The test frequencies, in Hz.
    public static let frequencies: [Double] = [125, 250, 500, 1000, 2000, 3000, 4000, 6000, 8000]

    /// The order the tones come in for each ear: 1 kHz first (easiest to hear and judge),
    /// then up, then down, as audiometry does.
    public static let testOrder: [Double] = [1000, 2000, 3000, 4000, 6000, 8000, 500, 250, 125]

    /// The loudest tone the test ever plays, in dBFS. Kept low: with the volume turned down
    /// first, it stays comfortable even on sensitive in-ear monitors.
    public static let maxLevelDB = -24.0
    public static let minLevelDB = -110.0
    public static let startLevelDB = -50.0
}

/// A 1-up/1-down staircase for one tone: down after "I hear it", up after "I don't". The step
/// halves at each reversal (8 → 4 → 2 dB); the threshold is the mean of the last reversals,
/// the level where the listener hears the tone about half the time.
public struct HearingStaircase: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        /// Found between the limits.
        case threshold(Double)
        /// Not heard even at the loudest level.
        case notHeard
        /// Still heard at the quietest level.
        case belowRange
    }

    public let steps: [Double]
    public let range: ClosedRange<Double>
    public let reversalsNeeded: Int
    public let maxTrials: Int

    public private(set) var level: Double
    public private(set) var reversals: [Double] = []
    public private(set) var trials = 0
    public private(set) var outcome: Outcome?
    private var lastDirection: Int = 0  // -1 down, +1 up
    private var stepIndex = 0
    private var missesAtTop = 0
    private var hitsAtBottom = 0

    public init(start: Double = HearingTest.startLevelDB, steps: [Double] = [8, 4, 2],
                range: ClosedRange<Double> = HearingTest.minLevelDB...HearingTest.maxLevelDB,
                reversalsNeeded: Int = 6, maxTrials: Int = 40) {
        precondition(!steps.isEmpty)
        self.steps = steps
        self.range = range
        self.reversalsNeeded = max(2, reversalsNeeded)
        self.maxTrials = max(4, maxTrials)
        level = min(max(start, range.lowerBound), range.upperBound)
    }

    public var isFinished: Bool { outcome != nil }

    /// The current step size in dB.
    public var step: Double { steps[min(stepIndex, steps.count - 1)] }

    /// Records the answer for the tone at `level` and moves to the next level.
    public mutating func respond(heard: Bool) {
        guard outcome == nil else { return }
        trials += 1

        if heard {
            missesAtTop = 0
            hitsAtBottom = level <= range.lowerBound ? hitsAtBottom + 1 : 0
        } else {
            hitsAtBottom = 0
            missesAtTop = level >= range.upperBound ? missesAtTop + 1 : 0
        }
        if missesAtTop >= 2 { outcome = .notHeard; return }
        if hitsAtBottom >= 2 { outcome = .belowRange; return }

        let direction = heard ? -1 : 1
        if lastDirection != 0, direction != lastDirection {
            reversals.append(level)
            // The first reversals only find the region; the rest pin it down.
            if reversals.count <= steps.count - 1 { stepIndex += 1 }
        }
        lastDirection = direction

        if reversals.count >= reversalsNeeded {
            outcome = .threshold(Self.estimate(reversals))
            return
        }
        if trials >= maxTrials {
            // Inconsistent answers: the best guess from what there is.
            outcome = reversals.isEmpty ? (heard ? .belowRange : .notHeard) : .threshold(Self.estimate(reversals))
            return
        }
        level = min(max(level + Double(direction) * step, range.lowerBound), range.upperBound)
    }

    /// The mean of the last four reversals (or all, if fewer).
    static func estimate(_ reversals: [Double]) -> Double {
        let last = reversals.suffix(4)
        return last.reduce(0, +) / Double(last.count)
    }
}

/// The relative thresholds of both ears, in dBFS of the test tone: higher is worse.
public struct HearingThresholds: Codable, Equatable, Sendable {
    /// Per ear: frequency (Hz) → threshold. A tone not heard at the loudest level counts as
    /// that level; one heard at the quietest, as that level.
    public var left: [Double: Double]
    public var right: [Double: Double]
    /// Tones not heard at the loudest level, per ear (their value is a lower bound).
    public var notHeard: [HearingTest.Ear: Set<Double>]

    public init(left: [Double: Double] = [:], right: [Double: Double] = [:], notHeard: [HearingTest.Ear: Set<Double>] = [:]) {
        self.left = left
        self.right = right
        self.notHeard = notHeard
    }

    public subscript(ear: HearingTest.Ear) -> [Double: Double] {
        get { ear == .left ? left : right }
        set { if ear == .left { left = newValue } else { right = newValue } }
    }

    /// The frequencies measured on both ears, ascending.
    public var commonFrequencies: [Double] {
        Set(left.keys).intersection(right.keys).sorted()
    }

    public var isComplete: Bool {
        HearingTest.frequencies.allSatisfy { left[$0] != nil && right[$0] != nil }
    }
}

/// A whole test: every frequency of `HearingTest.testOrder` on one ear, then on the other.
public struct HearingTestSession: Sendable, Equatable {
    public struct Step: Sendable, Equatable {
        public let ear: HearingTest.Ear
        public let frequency: Double
    }

    public let plan: [Step]
    public private(set) var index = 0
    public private(set) var staircase: HearingStaircase
    public private(set) var thresholds = HearingThresholds()

    public init(ears: [HearingTest.Ear] = [.left, .right], frequencies: [Double] = HearingTest.testOrder,
                start: Double = HearingTest.startLevelDB) {
        plan = ears.flatMap { ear in frequencies.map { Step(ear: ear, frequency: $0) } }
        precondition(!plan.isEmpty)
        staircase = HearingStaircase(start: start)
    }

    public var isFinished: Bool { index >= plan.count }
    public var current: Step? { isFinished ? nil : plan[index] }
    /// The level to play the current tone at, in dBFS.
    public var level: Double { staircase.level }
    public var progress: Double { (Double(index) + min(0.9, Double(staircase.trials) / 14)) / Double(plan.count) }

    public mutating func respond(heard: Bool) {
        guard let step = current else { return }
        staircase.respond(heard: heard)
        guard let outcome = staircase.outcome else { return }
        switch outcome {
        case .threshold(let t):
            thresholds[step.ear][step.frequency] = t
        case .notHeard:
            thresholds[step.ear][step.frequency] = staircase.range.upperBound
            thresholds.notHeard[step.ear, default: []].insert(step.frequency)
        case .belowRange:
            thresholds[step.ear][step.frequency] = staircase.range.lowerBound
        }
        index += 1
        guard let next = current else { return }
        // The next tone starts a bit above the threshold just found on this ear: quicker,
        // and never startlingly loud.
        let found = thresholds[next.ear].values
        let start = found.isEmpty ? HearingTest.startLevelDB : min(HearingTest.startLevelDB, (found.max() ?? HearingTest.startLevelDB) + 10)
        staircase = HearingStaircase(start: start)
    }

    /// Skips the current tone without a result (for instance when a tone is unpleasant).
    public mutating func skip() {
        guard !isFinished else { return }
        index += 1
        if !isFinished { staircase = HearingStaircase(start: staircase.level) }
    }
}

/// A gentle compensation EQ from relative thresholds. Since nothing is calibrated, the
/// absolute shape of the curve (the ear's natural sensitivity, the headphones' response) is
/// left alone; only two things are corrected, by half (the half-gain rule) and at most
/// `maxBoostDB`:
/// - the difference between the ears: the weaker ear is brought towards the better one;
/// - narrow dips: a frequency clearly worse than its neighbours on the better ear (such as a
///   notch around 4 kHz), measured against the median of it and its two neighbours.
///   125 Hz and 8 kHz have only one neighbour and are only balanced between the ears.
/// Losses up to `deadZoneDB` are left alone: repeating a test moves thresholds by about that.
public enum HearingCompensation {
    public struct Options: Sendable, Equatable {
        public var maxBoostDB = 6.0
        public var ratio = 0.5
        public var deadZoneDB = 3.0
        public init() {}
    }

    /// The boost per ear and frequency, in dB (0 where nothing is corrected).
    public static func gains(for thresholds: HearingThresholds, options: Options = Options()) -> [HearingTest.Ear: [Double: Double]] {
        let freqs = thresholds.commonFrequencies
        var result: [HearingTest.Ear: [Double: Double]] = [.left: [:], .right: [:]]
        guard !freqs.isEmpty else { return result }
        let better = freqs.map { min(thresholds.left[$0]!, thresholds.right[$0]!) }
        for (i, f) in freqs.enumerated() {
            // The reference: the better ear, or the local baseline of the better ear where
            // this frequency is a dip on both.
            var reference = better[i]
            if i > 0, i < freqs.count - 1 {
                let local = [better[i - 1], better[i], better[i + 1]].sorted()[1]
                reference = min(reference, local)
            }
            for ear in HearingTest.Ear.allCases {
                let loss = thresholds[ear][f]! - reference
                let gain = min(options.maxBoostDB, max(0, loss - options.deadZoneDB) * options.ratio)
                result[ear]![f] = gain
            }
        }
        return result
    }

    /// The compensation as peaking bands on the left and right channel, one per frequency that
    /// needs a boost. Gains are scaled down where neighbouring bands would add up past
    /// `maxBoostDB`.
    public static func bands(for thresholds: HearingThresholds, options: Options = Options(), sampleRate: Double = 48_000) -> [EQBand] {
        let gains = gains(for: thresholds, options: options)
        let freqs = thresholds.commonFrequencies
        var bands: [EQBand] = []
        for ear in HearingTest.Ear.allCases {
            var earBands: [EQBand] = []
            for (i, f) in freqs.enumerated() {
                let g = gains[ear]?[f] ?? 0
                guard g >= 0.25 else { continue }
                earBands.append(EQBand(type: .peak, frequency: f, gain: (g * 10).rounded() / 10, q: q(at: i, in: freqs), channels: ear.channels))
            }
            // Neighbouring boosts overlap: keep the sum within the limit.
            let peak = ResponseCurve.responseDB(bands: earBands, frequencies: probe, sampleRate: sampleRate).max() ?? 0
            if peak > options.maxBoostDB + 0.25 {
                let scale = options.maxBoostDB / peak
                earBands = earBands.map { var b = $0; b.gain = (b.gain * scale * 10).rounded() / 10; return b }
            }
            bands += earBands
        }
        return bands
    }

    /// About as wide as the distance to the nearest test frequency (an octave at most, half
    /// an octave at least), so the bands cover the gaps without piling up.
    static func q(at i: Int, in freqs: [Double]) -> Double {
        var gaps: [Double] = []
        if i > 0 { gaps.append(log2(freqs[i] / freqs[i - 1])) }
        if i < freqs.count - 1 { gaps.append(log2(freqs[i + 1] / freqs[i])) }
        let octaves = (gaps.min() ?? 1).clamped(to: 0.5...1)
        let r = pow(2, octaves)
        return ((r.squareRoot() / (r - 1)) * 100).rounded() / 100
    }

    private static let probe: [Double] = (0..<200).map { 60 * pow(16_000 / 60, Double($0) / 199) }
}
