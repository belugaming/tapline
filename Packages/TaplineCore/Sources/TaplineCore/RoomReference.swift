import Foundation

/// A room measurement and the correction's predicted result, kept so that a later
/// measurement taken with the correction playing (in a hardware EQ such as the RME
/// ADI-2's) can be checked against what was expected.
public struct RoomReference: Codable, Sendable, Equatable {
    public struct Curves: Codable, Sendable, Equatable {
        /// The room before correction, level-matched to the target.
        public var measured: [Double]
        /// What the correction was expected to make of it.
        public var predicted: [Double]
        public var errorBeforeDB: Double
        public var errorAfterDB: Double

        public init(_ result: EQFitter.Result) {
            measured = result.measurement
            predicted = result.predicted
            errorBeforeDB = result.errorBeforeDB
            errorAfterDB = result.errorAfterDB
        }
    }

    public var date: Date
    public var frequencies: [Double]
    public var combined: Curves
    public var left: Curves?
    public var right: Curves?

    public init(date: Date = Date(), combined: EQFitter.Result, left: EQFitter.Result? = nil, right: EQFitter.Result? = nil) {
        self.date = date
        frequencies = combined.frequencies
        self.combined = Curves(combined)
        self.left = left.map(Curves.init)
        self.right = right.map(Curves.init)
    }

    /// The curves of one channel when they were kept per channel, else of both.
    public func curves(for channel: EQChannels) -> Curves {
        switch channel {
        case .left: left ?? combined
        case .right: right ?? combined
        default: combined
        }
    }

    public struct Check: Sendable, Equatable {
        /// Deviation from the target before the correction, as expected, and as measured now.
        public var beforeDB: Double
        public var predictedDB: Double
        public var nowDB: Double
        /// RMS difference between the new measurement and the prediction, 30 Hz up to `upTo`.
        public var offPredictionDB: Double
    }

    /// Compares a new measurement (fitted on the same grid) with the saved prediction.
    /// `upTo` is where the correction stopped working; nil if the grids differ.
    public func check(_ current: EQFitter.Result, channel: EQChannels = .both, upTo: Double = 10_000) -> Check? {
        let c = curves(for: channel)
        guard current.frequencies == frequencies, current.measurement.count == c.predicted.count else { return nil }
        let top = min(max(upTo, 100), 10_000)
        var sum = 0.0, n = 0.0
        for (i, f) in frequencies.enumerated() where f >= 30 && f <= top {
            let d = current.measurement[i] - c.predicted[i]
            sum += d * d
            n += 1
        }
        guard n > 0 else { return nil }
        return Check(beforeDB: c.errorBeforeDB, predictedDB: c.errorAfterDB, nowDB: current.errorBeforeDB, offPredictionDB: sqrt(sum / n))
    }
}
