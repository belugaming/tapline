import SwiftUI
import TaplineCore

// MARK: - Decay and reflections

/// How long the bass rings, the room's reverberation time and the strongest early reflections,
/// from the impulse response of the measurement at the listening spot.
struct RoomAcousticsCard: View {
    @Environment(RoomMeasurementService.self) private var room

    @State private var channel: EQChannels = .left
    @State private var analysis: Analysis?

    struct Analysis {
        var decay: RoomDecay?
        var reflections: EarlyReflections?
    }

    /// The listening spot's measurement, else the first one with an impulse response.
    private var measurement: RoomMeasurementService.Measurement? {
        let kept = room.measurements.filter { $0.impulse != nil || $0.leftImpulse != nil || $0.rightImpulse != nil }
        return kept.first { $0.position == 0 } ?? kept.first
    }

    private var isStereo: Bool { measurement?.leftImpulse != nil && measurement?.rightImpulse != nil }

    private var impulse: RoomImpulse? {
        guard let measurement else { return nil }
        return isStereo ? measurement.impulse(for: channel) : measurement.impulse(for: .both)
    }

    private struct Key: Hashable {
        var measurement: UUID?
        var channel: EQChannels
    }

    var body: some View {
        Card(title: "Room Acoustics", subtitle: "How long the bass keeps ringing and which surfaces reflect strongly. Bass that rings on blurs low notes and pedalled passages. EQ cannot change these; placement and acoustic treatment can.", systemImage: "waveform.path.badge.minus") {
            if measurement == nil {
                Text("Measure to see how long the bass rings and where early reflections come from.")
                    .foregroundStyle(.secondary)
            } else {
                if isStereo {
                    Picker("Speaker", selection: $channel) {
                        Text("Left").tag(EQChannels.left)
                        Text("Right").tag(EQChannels.right)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 160)
                }
                if let analysis {
                    decaySection(analysis.decay)
                    Divider()
                    reflectionSection(analysis.reflections)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text("From the measurement at the listening spot, without the microphone calibration.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: Key(measurement: measurement?.id, channel: channel)) {
            guard let impulse else { analysis = nil; return }
            analysis = await Task.detached(priority: .userInitiated) {
                Analysis(decay: RoomDecay.analyze(impulse), reflections: EarlyReflections.analyze(impulse))
            }.value
        }
    }

    // MARK: Decay

    @ViewBuilder
    private func decaySection(_ decay: RoomDecay?) -> some View {
        Text("Bass decay").font(.callout.weight(.semibold))
        if let decay {
            DecayChart(waterfall: decay.waterfall, modes: decay.ringingModes().map(\.frequency))
                .frame(height: 170)
            HStack(spacing: 14) {
                RoomLegend(color: Theme.spectrumPost, text: "At the start")
                RoomLegend(color: Theme.spectrumPost.opacity(0.3), text: "Every 50 ms later")
                Spacer()
            }
            .font(.caption)
            modeList(decay)
            reverberation(decay)
        } else {
            Text("The measurement is too short or too noisy for a decay analysis.").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func modeList(_ decay: RoomDecay) -> some View {
        let ringing = decay.ringingModes()
        VStack(alignment: .leading, spacing: 4) {
            if let room = decay.roomDecayTime {
                if ringing.isEmpty {
                    Label(String(format: String(localized: "No resonance rings much longer than the room as a whole (%.0f ms)."), room * 1000),
                          systemImage: "checkmark.circle")
                        .foregroundStyle(Theme.accent)
                } else {
                    ForEach(Array(ringing.prefix(3).enumerated()), id: \.offset) { _, mode in
                        Label(String(format: String(localized: "%@ rings %.0f ms, much longer than the room's %.0f ms."),
                                     RoomPage.hz(mode.frequency), mode.decayTime * 1000, room * 1000),
                              systemImage: "exclamationmark.triangle.fill")
                    }
                }
            } else {
                ForEach(Array(decay.modes.prefix(3).enumerated()), id: \.offset) { _, mode in
                    Label(String(format: String(localized: "%@ rings %.0f ms."), RoomPage.hz(mode.frequency), mode.decayTime * 1000),
                          systemImage: "waveform")
                }
            }
            if !ringing.isEmpty || decay.roomDecayTime == nil {
                Text("EQ lowers a resonance's peak, but it keeps ringing almost as long. Moving the speakers or your seat, or bass traps, shorten the ringing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
    }

    private func reverberation(_ decay: RoomDecay) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 3) {
                GridRow {
                    Text("Band").foregroundStyle(.secondary).gridColumnAlignment(.leading)
                    ForEach(decay.bands, id: \.centre) { Text(Format.gridFrequency($0.centre)).foregroundStyle(.secondary) }
                }
                GridRow {
                    Text("RT60").gridColumnAlignment(.leading)
                    ForEach(decay.bands, id: \.centre) { band in
                        Text(band.rt60.map { String(format: "%.2f s", $0) } ?? "–")
                    }
                }
            }
            .font(.caption.monospacedDigit())
            Text("Reverberation time per octave (Hz): T30, or T20 where the noise allows; – where the measurement is too noisy. Listening rooms and home studios usually sit around 0.2 to 0.4 s.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Reflections

    @ViewBuilder
    private func reflectionSection(_ etc: EarlyReflections?) -> some View {
        Text("Early reflections").font(.callout.weight(.semibold))
        if let etc {
            ReflectionChart(etc: etc)
                .frame(height: 140)
            VStack(alignment: .leading, spacing: 6) {
                if etc.reflections.isEmpty {
                    Label("No strong reflection in the first 20 ms.", systemImage: "checkmark.circle")
                        .foregroundStyle(Theme.accent)
                }
                ForEach(Array(etc.reflections.enumerated()), id: \.offset) { _, r in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(String(format: String(localized: "%.1f ms after the direct sound, %.0f dB, %.2f m farther"), r.delay * 1000, r.levelDB, r.extraPath))
                            .monospacedDigit()
                            .foregroundStyle(r.isStrong ? Theme.warning : .primary)
                        if r.isStrong {
                            Text(String(format: String(localized: "Worth treating: a surface about %.1f m farther than the speaker, e.g. %@."), r.extraPath, Self.surface(r.extraPath)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if !etc.strong.isEmpty {
                    Text("Reflections within 10 dB of the direct sound blur the stereo image and the attack of notes. An absorber where the sound bounces (find it with a mirror on the wall: where you see the speaker from your seat), angling the speakers, or moving them to the desk's front edge helps.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.callout)
        } else {
            Text("No clear direct sound in this measurement.").foregroundStyle(.secondary)
        }
    }

    static func surface(_ extraPath: Double) -> String {
        switch EarlyReflections.likelySurface(extraPath: extraPath) {
        case .nearby: String(localized: "the desk, a console or the speaker stand")
        case .wallFloorCeiling: String(localized: "a side wall, the floor or the ceiling")
        case .farWall: String(localized: "the wall behind the speakers or behind you")
        }
    }
}

/// Waterfall slices: the low-frequency response at the start and every 50 ms after it.
struct DecayChart: View {
    let waterfall: RoomDecay.Waterfall
    var modes: [Double] = []

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 30, dy: 10).offsetBy(dx: 12, dy: -4)
            let lo = -45.0, hi = 0.0
            func x(_ f: Double) -> CGFloat { rect.minX + CGFloat(log(f / 20) / log(300 / 20)) * rect.width }
            func y(_ db: Double) -> CGFloat { rect.maxY - CGFloat((min(max(db, lo), hi) - lo) / (hi - lo)) * rect.height }
            for f in [20.0, 30, 50, 70, 100, 150, 200, 300] {
                let px = x(f)
                ctx.stroke(Path { $0.move(to: CGPoint(x: px, y: rect.minY)); $0.addLine(to: CGPoint(x: px, y: rect.maxY)) }, with: .color(Theme.gridMinor), lineWidth: 0.5)
                ctx.draw(Text(Format.gridFrequency(f)).font(.system(size: 8)).foregroundStyle(Theme.gridLabel), at: CGPoint(x: px, y: rect.maxY + 7))
            }
            for db in stride(from: lo, through: hi, by: 15) {
                let py = y(db)
                ctx.stroke(Path { $0.move(to: CGPoint(x: rect.minX, y: py)); $0.addLine(to: CGPoint(x: rect.maxX, y: py)) }, with: .color(Theme.gridMinor), lineWidth: 0.5)
                ctx.draw(Text("\(Int(db))").font(.system(size: 8).monospacedDigit()).foregroundStyle(Theme.gridLabel), at: CGPoint(x: rect.minX - 4, y: py), anchor: .trailing)
            }
            for f in modes {
                let px = x(f)
                ctx.stroke(Path { $0.move(to: CGPoint(x: px, y: rect.minY)); $0.addLine(to: CGPoint(x: px, y: rect.maxY)) },
                           with: .color(Theme.warning.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
            var inside = ctx
            inside.clip(to: Path(rect))
            let count = waterfall.levels.count
            // Latest first, so the start is drawn on top.
            for (s, row) in waterfall.levels.enumerated().reversed() where row.count == waterfall.frequencies.count {
                var p = Path()
                for (i, v) in row.enumerated() {
                    let pt = CGPoint(x: x(waterfall.frequencies[i]), y: y(v))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                let age = count > 1 ? Double(s) / Double(count - 1) : 0
                inside.stroke(p, with: .color(Theme.spectrumPost.opacity(1 - 0.75 * age)), lineWidth: s == 0 ? 1.6 : 1)
            }
        }
        .instrumentPanel(radius: 8)
    }
}

/// The energy-time curve over the first 25 ms, with the reflections found marked.
struct ReflectionChart: View {
    let etc: EarlyReflections

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 30, dy: 10).offsetBy(dx: 12, dy: -4)
            let lo = -40.0, t0 = -0.001, t1 = 0.025
            func x(_ t: Double) -> CGFloat { rect.minX + CGFloat((t - t0) / (t1 - t0)) * rect.width }
            func y(_ db: Double) -> CGFloat { rect.maxY - CGFloat((min(max(db, lo), 0) - lo) / -lo) * rect.height }
            for ms in stride(from: 0, through: 25, by: 5) {
                let px = x(Double(ms) / 1000)
                ctx.stroke(Path { $0.move(to: CGPoint(x: px, y: rect.minY)); $0.addLine(to: CGPoint(x: px, y: rect.maxY)) }, with: .color(Theme.gridMinor), lineWidth: 0.5)
                ctx.draw(Text("\(ms) ms").font(.system(size: 8)).foregroundStyle(Theme.gridLabel), at: CGPoint(x: px, y: rect.maxY + 7))
            }
            for db in stride(from: lo, through: 0, by: 10) {
                let py = y(db)
                ctx.stroke(Path { $0.move(to: CGPoint(x: rect.minX, y: py)); $0.addLine(to: CGPoint(x: rect.maxX, y: py)) }, with: .color(Theme.gridMinor), lineWidth: 0.5)
                ctx.draw(Text("\(Int(db))").font(.system(size: 8).monospacedDigit()).foregroundStyle(Theme.gridLabel), at: CGPoint(x: rect.minX - 4, y: py), anchor: .trailing)
            }
            let limit = y(EarlyReflections.strongDB)
            ctx.stroke(Path { $0.move(to: CGPoint(x: rect.minX, y: limit)); $0.addLine(to: CGPoint(x: rect.maxX, y: limit)) },
                       with: .color(Theme.warning.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            var p = Path()
            for (i, t) in etc.times.enumerated() {
                let pt = CGPoint(x: x(t), y: y(etc.levels[i]))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            var inside = ctx
            inside.clip(to: Path(rect))
            inside.stroke(p, with: .color(Theme.curve.opacity(0.8)), lineWidth: 1)
            for r in etc.reflections {
                let c = CGPoint(x: x(r.delay), y: y(r.levelDB))
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)),
                         with: .color(r.isStrong ? Theme.warning : .gray))
            }
        }
        .instrumentPanel(radius: 8)
    }
}

// MARK: - Subwoofer check

/// Subwoofer alone, speakers alone, both together: do they add up around the crossover?
struct SubwooferCheckCard: View {
    @Environment(AppModel.self) private var model
    @Environment(RoomMeasurementService.self) private var room
    let input: AudioDevice?
    let inputChannel: Int

    @State private var result: SubwooferIntegration?

    private typealias Part = RoomMeasurementService.SubCheckPart

    private struct Key: Hashable {
        var dates: [Date?]
    }

    private var key: Key { Key(dates: Part.allCases.map { room.subCheck[$0]?.date }) }

    var body: some View {
        Card(title: "Subwoofer Check", subtitle: "With a subwoofer: measure it alone, the speakers alone and both together, without moving the microphone. Tapline checks whether they add up or cancel around the crossover.", systemImage: "speaker.wave.3") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Part.allCases) { part in row(part) }
            }
            .font(.callout)
            if let result {
                findings(result)
            } else if Part.allCases.allSatisfy({ room.subCheck[$0] != nil }) {
                Text("These measurements could not be compared. Measure all three again.").foregroundStyle(.secondary)
            }
        }
        .task(id: key) {
            guard let sub = room.subCheck[.subwoofer]?.impulse, let mains = room.subCheck[.speakers]?.impulse,
                  let together = room.subCheck[.together]?.impulse else { result = nil; return }
            result = await Task.detached(priority: .userInitiated) {
                SubwooferIntegration.analyze(sub: sub, mains: mains, together: together)
            }.value
        }
    }

    private func instructions(_ part: Part) -> LocalizedStringKey {
        switch part {
        case .subwoofer: "Switch the speakers off or turn them all the way down; leave the subwoofer on."
        case .speakers: "Switch the subwoofer off or turn its level all the way down."
        case .together: "Everything on, as you listen."
        }
    }

    private func row(_ part: Part) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: room.subCheck[part] == nil ? "circle" : "checkmark.circle.fill")
                .foregroundStyle(room.subCheck[part] == nil ? .secondary : Theme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(String(localized: part.title)).fontWeight(.medium)
                Text(instructions(part)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let run = room.subCheck[part] {
                Text(String(format: String(localized: "SNR %.0f dB · peak %.0f dB"), run.snrDB, run.peakDB))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(run.snrDB < 20 || run.peakDB > -1 ? Theme.warning : .secondary)
            }
            Button(room.subCheck[part] == nil ? LocalizedStringKey("Measure") : LocalizedStringKey("Again")) {
                guard let output = model.currentOutput, let input else { return }
                Task { await room.measureSubCheck(part, output: output, input: input, channel: inputChannel) }
            }
            .disabled(room.isBusy || input == nil || model.currentOutput == nil)
        }
    }

    @ViewBuilder
    private func findings(_ r: SubwooferIntegration) -> some View {
        SubwooferChart(result: r).frame(height: 170)
        HStack(spacing: 14) {
            RoomLegend(color: .orange, text: "Subwoofer")
            RoomLegend(color: Theme.curveRight, text: "Speakers")
            RoomLegend(color: .white, text: "Together")
            RoomLegend(color: .gray, dashed: true, text: "In phase")
            if r.needsChange { RoomLegend(color: Theme.accent, dashed: true, text: "Suggested") }
            Spacer()
            Button("Clear") { room.clearSubCheck() }
        }
        .font(.caption)
        VStack(alignment: .leading, spacing: 6) {
            if let dip = r.dip {
                Label(String(format: String(localized: "The subwoofer and the speakers cancel around %@ (−%.0f dB). Crossover around %@."),
                             RoomPage.hz(dip.frequency), dip.depthDB, RoomPage.hz(r.crossover)),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
            } else if r.lossDB >= 1.5 {
                Label(String(format: String(localized: "Around the crossover (%@) the two add up %.1f dB below what they could."), RoomPage.hz(r.crossover), r.lossDB),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
            } else {
                Label(String(format: String(localized: "The subwoofer and the speakers add up well around the crossover (%@)."), RoomPage.hz(r.crossover)),
                      systemImage: "checkmark.circle")
                    .foregroundStyle(Theme.accent)
            }
            if !r.consistent {
                Text("The together measurement does not match the other two, so Tapline cannot tell their timing. Check that nothing changed in between (volume, microphone, subwoofer settings) and measure all three again.")
                    .foregroundStyle(.secondary)
            } else if let lag = r.subLag, abs(lag) >= 0.0003 {
                Text(lag > 0
                     ? String(format: String(localized: "Around the crossover the subwoofer arrives about %.1f ms after the speakers."), lag * 1000)
                     : String(format: String(localized: "Around the crossover the subwoofer arrives about %.1f ms before the speakers."), -lag * 1000))
                    .foregroundStyle(.secondary)
            }
            if r.needsChange, let s = r.suggestion {
                Text(Self.advice(s, crossover: r.crossover))
                Text(String(format: String(localized: "Predicted loss around the crossover: %.1f → %.1f dB. Change one setting at a time and measure Together again."), r.lossDB, s.lossDB))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    static func advice(_ s: SubwooferIntegration.Suggestion, crossover: Double) -> String {
        let ms = abs(s.delay) * 1000, cm = abs(s.delay) * EarlyReflections.speedOfSound * 100
        var parts: [String] = []
        if ms < 0.1, s.invertPolarity {
            parts.append(String(localized: "Flip the subwoofer's polarity (often a switch marked Phase 0/180° or Polarity)."))
        } else if s.delay > 0 {
            parts.append(s.invertPolarity
                ? String(format: String(localized: "Flip the subwoofer's polarity and delay it by about %.1f ms (the same as moving it about %.0f cm farther away)."), ms, cm)
                : String(format: String(localized: "Delay the subwoofer by about %.1f ms (the same as moving it about %.0f cm farther away)."), ms, cm))
        } else {
            parts.append(s.invertPolarity
                ? String(format: String(localized: "Flip the subwoofer's polarity and move it about %.0f cm closer, or delay the speakers by about %.1f ms."), cm, ms)
                : String(format: String(localized: "Move the subwoofer about %.0f cm closer, or delay the speakers by about %.1f ms."), cm, ms))
        }
        if ms >= 0.1 || !s.invertPolarity {
            parts.append(String(format: String(localized: "With a continuous phase control instead, try about %.0f° and measure again."), s.phaseDegrees))
        }
        parts.append(String(localized: "Genelec and many other subwoofers have phase, polarity and delay settings on the back panel or in their setup software."))
        return parts.joined(separator: " ")
    }
}

struct SubwooferChart: View {
    let result: SubwooferIntegration

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 30, dy: 10).offsetBy(dx: 12, dy: -4)
            let f = result.frequencies
            let top = ((result.inPhase.max() ?? 0) / 5).rounded(.up) * 5 + 3
            let lo = top - 40
            func x(_ freq: Double) -> CGFloat { rect.minX + CGFloat(log(freq / 20) / log(300 / 20)) * rect.width }
            func y(_ db: Double) -> CGFloat { rect.maxY - CGFloat((min(max(db, lo), top) - lo) / (top - lo)) * rect.height }
            for freq in [20.0, 30, 50, 70, 100, 150, 200, 300] {
                let px = x(freq)
                ctx.stroke(Path { $0.move(to: CGPoint(x: px, y: rect.minY)); $0.addLine(to: CGPoint(x: px, y: rect.maxY)) }, with: .color(Theme.gridMinor), lineWidth: 0.5)
                ctx.draw(Text(Format.gridFrequency(freq)).font(.system(size: 8)).foregroundStyle(Theme.gridLabel), at: CGPoint(x: px, y: rect.maxY + 7))
            }
            for db in stride(from: lo, through: top, by: 10) {
                let py = y(db)
                ctx.stroke(Path { $0.move(to: CGPoint(x: rect.minX, y: py)); $0.addLine(to: CGPoint(x: rect.maxX, y: py)) }, with: .color(Theme.gridMinor), lineWidth: 0.5)
                ctx.draw(Text("\(Int((db - top).rounded()))").font(.system(size: 8).monospacedDigit()).foregroundStyle(Theme.gridLabel), at: CGPoint(x: rect.minX - 4, y: py), anchor: .trailing)
            }
            let cx = x(result.crossover)
            ctx.stroke(Path { $0.move(to: CGPoint(x: cx, y: rect.minY)); $0.addLine(to: CGPoint(x: cx, y: rect.maxY)) },
                       with: .color(.white.opacity(0.25)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            func line(_ values: [Double]) -> Path {
                var p = Path()
                for (i, v) in values.enumerated() where i < f.count {
                    let pt = CGPoint(x: x(f[i]), y: y(v))
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                return p
            }
            var inside = ctx
            inside.clip(to: Path(rect))
            inside.stroke(line(result.sub), with: .color(.orange.opacity(0.8)), lineWidth: 1)
            inside.stroke(line(result.mains), with: .color(Theme.curveRight.opacity(0.8)), lineWidth: 1)
            inside.stroke(line(result.inPhase), with: .color(.gray), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
            if result.needsChange, let s = result.suggestion {
                inside.stroke(line(s.predicted), with: .color(Theme.accent), style: StrokeStyle(lineWidth: 1.4, dash: [5, 3]))
            }
            inside.stroke(line(result.together), with: .color(.white), lineWidth: 1.6)
        }
        .instrumentPanel(radius: 8)
    }
}
