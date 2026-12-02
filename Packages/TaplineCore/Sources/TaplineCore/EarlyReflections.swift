import Foundation

/// The strongest reflections arriving shortly after the direct sound, found in the
/// energy-time curve (ETC: the envelope of the impulse response above 300 Hz).
public struct EarlyReflections: Sendable, Equatable {
    public struct Reflection: Sendable, Equatable {
        /// After the direct sound, seconds.
        public var delay: Double
        /// Relative to the direct sound, dB.
        public var levelDB: Double
        /// How much farther the reflected sound travels than the direct sound, metres.
        public var extraPath: Double { delay * EarlyReflections.speedOfSound }
        /// Strong enough to be worth treating (within `strongDB` of the direct sound).
        public var isStrong: Bool { levelDB >= EarlyReflections.strongDB }
    }

    public static let speedOfSound = 343.0
    public static let strongDB = -10.0

    /// Up to five, earliest first.
    public var reflections: [Reflection]
    /// The ETC from 1 ms before the direct sound to 25 ms after it: seconds after the direct sound…
    public var times: [Double]
    /// …and dB relative to the direct sound.
    public var levels: [Double]

    public var strong: [Reflection] { reflections.filter(\.isStrong) }

    /// `window`: how long after the direct sound to look; `minimumDelay`: earlier peaks belong to
    /// the direct sound itself (the speaker's drivers and its own cabinet).
    public static func analyze(_ impulse: RoomImpulse, window: Double = 0.02, minimumDelay: Double = 0.0005,
                               highPass: Double = 300) -> EarlyReflections? {
        let fs = impulse.sampleRate
        let p = impulse.peakIndex
        let lo = max(0, p - Int(0.05 * fs)), hi = min(impulse.samples.count, p + Int(0.1 * fs))
        guard hi - lo > Int(0.03 * fs) else { return nil }
        let segment = impulse.samples[lo..<hi].map(Double.init)
        let filtered = ImpulseDSP.bandFiltered(segment, sampleRate: fs, low: highPass, high: nil)
        let env = ImpulseDSP.envelope(filtered)

        // The direct sound: the envelope's peak near the impulse response's own.
        let reach = Int(0.001 * fs)
        let around = max(0, p - lo - reach)...min(env.count - 1, p - lo + reach)
        guard let d = around.max(by: { env[$0] < env[$1] }), env[d] > 0 else { return nil }
        let db = env.map { 20 * log10(max($0 / env[d], 1e-10)) }

        let first = d + max(1, Int(minimumDelay * fs)), last = min(env.count - 2, d + Int(window * fs))
        let half = max(1, Int(0.00025 * fs)), side = max(2, Int(0.001 * fs))
        var found: [Reflection] = []
        if first <= last {
            for i in first...last where db[i] > -20 {
                let near = max(0, i - half)...min(env.count - 1, i + half)
                guard near.allSatisfy({ $0 == i || db[$0] < db[i] || ($0 > i && db[$0] == db[i]) }) else { continue }
                // Stands out from the envelope on either side: not just the direct sound's skirt.
                let left = db[max(d, i - side)...i].min() ?? db[i]
                let right = db[i...min(env.count - 1, i + side)].min() ?? db[i]
                guard db[i] - max(left, right) >= 3 else { continue }
                found.append(Reflection(delay: Double(i - d) / fs, levelDB: db[i]))
            }
        }
        let strongest = found.sorted { $0.levelDB > $1.levelDB }.prefix(5).sorted { $0.delay < $1.delay }

        let step = max(1, Int(0.00005 * fs))
        let from = max(0, d - Int(0.001 * fs)), to = min(env.count - 1, d + Int(0.025 * fs))
        let indices = Array(stride(from: from, through: to, by: step))
        return EarlyReflections(reflections: Array(strongest),
                                times: indices.map { Double($0 - d) / fs },
                                levels: indices.map { db[$0] })
    }

    /// What kind of surface a reflection with this extra path length usually comes from.
    public enum Surface: Sendable, Equatable {
        /// Up to about 0.7 m: the desk, a console or the speaker's stand.
        case nearby
        /// Up to about 2 m: a side wall, the floor or the ceiling.
        case wallFloorCeiling
        /// Farther: the wall behind the speakers or behind you.
        case farWall
    }

    public static func likelySurface(extraPath: Double) -> Surface {
        extraPath < 0.7 ? .nearby : (extraPath < 2 ? .wallFloorCeiling : .farWall)
    }
}
