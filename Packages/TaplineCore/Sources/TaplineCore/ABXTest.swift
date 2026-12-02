import Foundation

/// A blind ABX test between two EQ states. On each trial X is A or B at random; the listener
/// switches between A, B and X as often as they like and then says which one X is.
/// After all trials, `ABXResult` says how likely that score is by guessing alone.
public struct ABXTest: Sendable, Equatable {
    public enum Choice: String, Sendable, Codable, CaseIterable {
        case a, b
    }

    public struct Trial: Sendable, Equatable {
        /// What X was.
        public let x: Choice
        /// What the listener answered.
        public let answer: Choice
        public var isCorrect: Bool { x == answer }
    }

    public static let trialCountChoices = [5, 10, 16, 20, 25]
    public static let defaultTrialCount = 10

    public let trialCount: Int
    /// X of every trial, drawn up front so the order cannot depend on the answers.
    private let xs: [Choice]
    public private(set) var trials: [Trial] = []

    public init(trialCount: Int = ABXTest.defaultTrialCount) {
        var rng = SystemRandomNumberGenerator()
        self.init(trialCount: trialCount, using: &rng)
    }

    public init<G: RandomNumberGenerator>(trialCount: Int, using generator: inout G) {
        let n = max(1, trialCount)
        self.trialCount = n
        xs = (0..<n).map { _ in Bool.random(using: &generator) ? .a : .b }
    }

    /// For tests: X of each trial given in advance.
    init(xs: [Choice]) {
        precondition(!xs.isEmpty)
        trialCount = xs.count
        self.xs = xs
    }

    public var isFinished: Bool { trials.count >= trialCount }
    /// 0-based index of the trial being played, or `trialCount` when finished.
    public var currentIndex: Int { trials.count }
    /// What X is on the current trial (nil when finished). Only the player should read it.
    public var currentX: Choice? { isFinished ? nil : xs[trials.count] }
    public var correctCount: Int { trials.filter(\.isCorrect).count }

    /// Records the answer for the current trial. Ignored once the test is finished.
    @discardableResult
    public mutating func answer(_ choice: Choice) -> Bool? {
        guard let x = currentX else { return nil }
        let trial = Trial(x: x, answer: choice)
        trials.append(trial)
        return trial.isCorrect
    }

    public var result: ABXResult? {
        isFinished ? ABXResult(correct: correctCount, trials: trialCount) : nil
    }
}

/// The score of an ABX test and what it means.
public struct ABXResult: Sendable, Equatable {
    public let correct: Int
    public let trials: Int

    /// Below this, the score is unlikely enough by guessing to say the difference is audible.
    public static let significance = 0.05

    public init(correct: Int, trials: Int) {
        self.trials = max(0, trials)
        self.correct = min(max(0, correct), self.trials)
    }

    /// Probability of getting at least `correct` of `trials` right by guessing
    /// (one-sided binomial test, p = 1/2).
    public var pValue: Double { Self.pValue(correct: correct, trials: trials) }

    public var canHearIt: Bool { pValue < Self.significance }

    public static func pValue(correct k: Int, trials n: Int) -> Double {
        guard n > 0 else { return 1 }
        let k = min(max(0, k), n)
        guard k > 0 else { return 1 }
        // Sum of C(n, i) / 2^n for i ≥ k, in log space so large n cannot overflow.
        let logHalfN = Double(n) * log(0.5)
        var total = 0.0
        for i in k...n {
            total += exp(logChoose(n, i) + logHalfN)
        }
        return min(1, total)
    }

    /// The fewest correct answers out of `trials` that reach significance (nil if none can).
    public static func correctNeeded(trials n: Int, significance: Double = ABXResult.significance) -> Int? {
        guard n > 0 else { return nil }
        return (0...n).first { pValue(correct: $0, trials: n) < significance }
    }

    private static func logChoose(_ n: Int, _ k: Int) -> Double {
        lgamma(Double(n + 1)) - lgamma(Double(k + 1)) - lgamma(Double(n - k + 1))
    }
}

extension DSPSettings {
    /// A and B made equally loud for an ABX test, so loudness cannot give X away. The louder
    /// one is turned down with its preamp to the loudness of the quieter one (never up, so
    /// neither can clip more than it does now). A bypassed state plays as a flat EQ, so it
    /// gets a gain of its own and goes through the same processing (and latency) as the other.
    /// Loudness is pink-noise loudness as for the level-matched bypass, plus the output gain.
    public static func levelMatchedForABX(_ a: DSPSettings, _ b: DSPSettings, sampleRate: Double = 48_000) -> (DSPSettings, DSPSettings) {
        let a = a.flattenedIfBypassed, b = b.flattenedIfBypassed
        let la = a.abxLoudnessDB(sampleRate: sampleRate), lb = b.abxLoudnessDB(sampleRate: sampleRate)
        let target = min(la, lb)
        return (a.lowered(by: la - target, sampleRate: sampleRate), b.lowered(by: lb - target, sampleRate: sampleRate))
    }

    /// Loudness change of the whole state for the ABX level match, in dB.
    public func abxLoudnessDB(sampleRate: Double = 48_000) -> Double {
        let s = flattenedIfBypassed
        return s.eqLoudnessDB(sampleRate: sampleRate) + s.effects.outputGainDB.clamped(to: EffectsSettings.outputGainRange)
    }

    private var flattenedIfBypassed: DSPSettings {
        guard !eqEnabled else { return self }
        var s = self
        s.eqEnabled = true
        s.bands = []
        s.tone = ToneSettings()
        s.autoPreamp = false
        s.preampDB = 0
        return s
    }

    private func lowered(by db: Double, sampleRate: Double) -> DSPSettings {
        guard db > 1e-6 else { return self }
        var s = self
        let preamp = effectivePreampDB(sampleRate: sampleRate) - db
        s.autoPreamp = false
        s.preampDB = preamp
        // Out of the preamp's range, the output gain takes the rest.
        if preamp < Self.preampRange.lowerBound {
            s.preampDB = Self.preampRange.lowerBound
            s.effects.outputGainDB = (effects.outputGainDB + preamp - Self.preampRange.lowerBound)
                .clamped(to: EffectsSettings.outputGainRange)
        }
        return s
    }
}
