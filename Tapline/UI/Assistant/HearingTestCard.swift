import SwiftUI
import TaplineCore

/// The last hearing test, kept across launches.
struct SavedHearingTest: Codable, Equatable {
    var thresholds: HearingThresholds
    var date: Date
    var deviceName: String
    /// Whether the tones went through the EQ of the time (then the compensation adds to it).
    var throughEQ: Bool
}

/// Hearing test on headphones and a gentle per-ear compensation EQ.
struct HearingTestCard: View {
    @Environment(AppModel.self) private var model
    @AppStorage("hearingTest") private var stored = Data()
    @State private var testing = false
    @State private var message: String?

    private var saved: SavedHearingTest? {
        stored.isEmpty ? nil : try? JSONDecoder().decode(SavedHearingTest.self, from: stored)
    }

    var body: some View {
        Card(title: "Hearing Test", subtitle: "Compare how your two ears hear across the frequencies on your headphones, and get a gentle compensation EQ.", systemImage: "ear.and.waveform") {
            Label("Not a medical hearing test. Tapline cannot calibrate how loud your headphones play, so the result is relative: it compares your ears and frequencies with each other, on these headphones at this volume. If you notice changes in your hearing, see an audiologist.",
                  systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let saved {
                resultView(saved)
            } else {
                Button("Start Hearing Test…") { testing = true }
                    .disabled(model.currentOutput == nil)
            }
        }
        .sheet(isPresented: $testing) {
            HearingTestSheet { result in
                stored = (try? JSONEncoder().encode(result)) ?? Data()
                message = nil
            }
            .environment(model)
        }
    }

    @ViewBuilder
    private func resultView(_ saved: SavedHearingTest) -> some View {
        let bands = HearingCompensation.bands(for: saved.thresholds)
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Relative thresholds")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ThresholdChart(thresholds: saved.thresholds)
                    .frame(height: 150)
                legend
                Text("Higher is better. Measured on \(saved.deviceName), \(saved.date.formatted(date: .abbreviated, time: .omitted)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !(saved.thresholds.notHeard[.left] ?? []).isEmpty || !(saved.thresholds.notHeard[.right] ?? []).isEmpty {
                    Text("Tones marked with a ring were not heard even at the loudest test level.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                Text("Compensation")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                ChannelCurves(bands: bands)
                    .frame(height: 150)
                legend
                Text(bands.isEmpty
                     ? String(localized: "Your ears are close to each other and show no clear dips: no compensation needed.")
                     : String(localized: "\(bands.count) bands, up to +\(Self.maxGain(bands).formatted(.number.precision(.fractionLength(1)))) dB. Only the difference between your ears and narrow dips are corrected, by half and at most +6 dB."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if saved.throughEQ {
                    Text("The tones played through the EQ you had then, so the compensation is made to add to it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        HStack(spacing: 10) {
            Button("Add to Current EQ") {
                let added = model.addHearingCompensation(bands)
                message = added == bands.count
                    ? String(localized: "Added to the current EQ.")
                    : String(localized: "Added the \(added) largest of \(bands.count) bands: the EQ has no room for more.")
            }
            .disabled(bands.isEmpty || model.freeBandSlots == 0)
            .help(Text("Adds the left and right bands to the EQ as it is, for instance on top of your headphone correction"))

            Button("Save as Preset") {
                let preset = model.saveHearingCompensationPreset(bands, name: String(localized: "Hearing Compensation"))
                message = String(localized: "Saved as \u{201C}\(preset.name)\u{201D}.")
            }
            .disabled(bands.isEmpty)
            .help(Text("Saves the compensation on its own as a preset"))

            Spacer()
            Button("Test Again…") { testing = true }
                .disabled(model.currentOutput == nil)
            Button("Delete Result", role: .destructive) {
                stored = Data()
                message = nil
            }
        }
        if let message {
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var legend: some View {
        HStack(spacing: 12) {
            Label { Text("Left") } icon: { Circle().fill(HearingColors.left).frame(width: 8, height: 8) }
            Label { Text("Right") } icon: { Circle().fill(HearingColors.right).frame(width: 8, height: 8) }
        }
        .font(.caption)
    }

    private static func maxGain(_ bands: [EQBand]) -> Double {
        let probe = ResponseCurve.logFrequencies(count: 160)
        return [EQChannels.left, .right].map {
            ResponseCurve.responseDB(bands: bands, frequencies: probe, sampleRate: 48_000, channel: $0).max() ?? 0
        }.max() ?? 0
    }
}

enum HearingColors {
    // As on an audiogram: left blue, right red.
    static let left = Color.blue
    static let right = Color.red
}

// MARK: - Charts

/// Both ears' thresholds, relative to the best one, on a log frequency axis. Upwards is better.
private struct ThresholdChart: View {
    let thresholds: HearingThresholds

    var body: some View {
        Canvas { ctx, size in
            let freqs = HearingTest.frequencies
            let all = Array(thresholds.left.values) + Array(thresholds.right.values)
            guard let best = all.min(), let worst = all.max() else { return }
            let span = max(20, (worst - best + 5).rounded(.up))
            func x(_ f: Double) -> CGFloat { size.width * CGFloat(log(f / freqs[0]) / log(freqs.last! / freqs[0])) * 0.92 + size.width * 0.04 }
            func y(_ t: Double) -> CGFloat { 6 + (size.height - 22) * CGFloat((t - best) / span) }
            drawGrid(ctx, size: size, x: x)
            for (ear, color) in [(HearingTest.Ear.left, HearingColors.left), (.right, HearingColors.right)] {
                let points = freqs.compactMap { f in thresholds[ear][f].map { (f, $0) } }
                var path = Path()
                for (i, (f, t)) in points.enumerated() {
                    let p = CGPoint(x: x(f), y: y(t))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                ctx.stroke(path, with: .color(color.opacity(0.85)), lineWidth: 1.5)
                for (f, t) in points {
                    let r: CGFloat = 3.5
                    let rect = CGRect(x: x(f) - r, y: y(t) - r, width: 2 * r, height: 2 * r)
                    if thresholds.notHeard[ear]?.contains(f) == true {
                        ctx.stroke(Path(ellipseIn: rect.insetBy(dx: -1.5, dy: -1.5)), with: .color(color), lineWidth: 1.5)
                    } else {
                        ctx.fill(Path(ellipseIn: rect), with: .color(color))
                    }
                }
            }
            let scale = Text(verbatim: "\(Int(span)) dB").font(.system(size: 9)).foregroundStyle(.secondary)
            ctx.draw(scale, at: CGPoint(x: 2, y: size.height - 18), anchor: .bottomLeading)
        }
        .padding(4)
        .instrumentPanel(radius: 8)
        .accessibilityLabel(Text("Relative thresholds of both ears"))
    }
}

/// The compensation's response on the left and the right channel.
private struct ChannelCurves: View {
    let bands: [EQBand]
    private static let frequencies = (0..<160).map { 100 * pow(100, Double($0) / 159) }
    private static let range = 8.0

    var body: some View {
        Canvas { ctx, size in
            let f0 = Self.frequencies.first!, f1 = Self.frequencies.last!
            func x(_ f: Double) -> CGFloat { size.width * CGFloat(log(f / f0) / log(f1 / f0)) }
            let base = size.height - 16
            func y(_ db: Double) -> CGFloat { base - CGFloat(db.clamped(to: -1...Self.range) / Self.range) * (base - 6) }
            drawGrid(ctx, size: size, x: { x($0) })
            var zero = Path()
            zero.move(to: CGPoint(x: 0, y: y(0)))
            zero.addLine(to: CGPoint(x: size.width, y: y(0)))
            ctx.stroke(zero, with: .color(.secondary.opacity(0.4)), lineWidth: 0.5)
            for (channel, color) in [(EQChannels.left, HearingColors.left), (.right, HearingColors.right)] {
                let response = ResponseCurve.responseDB(bands: bands, frequencies: Self.frequencies, sampleRate: 48_000, channel: channel)
                var path = Path()
                for (i, db) in response.enumerated() {
                    let p = CGPoint(x: x(Self.frequencies[i]), y: y(db))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                ctx.stroke(path, with: .color(color.opacity(0.85)), lineWidth: 1.5)
            }
            let scale = Text(verbatim: "+\(Int(Self.range)) dB").font(.system(size: 9)).foregroundStyle(.secondary)
            ctx.draw(scale, at: CGPoint(x: 2, y: 2), anchor: .topLeading)
        }
        .padding(4)
        .instrumentPanel(radius: 8)
        .accessibilityLabel(Text("Compensation EQ for the left and the right ear"))
    }
}

/// Vertical lines and labels at the test frequencies.
private func drawGrid(_ ctx: GraphicsContext, size: CGSize, x: (Double) -> CGFloat) {
    for f in HearingTest.frequencies {
        var line = Path()
        line.move(to: CGPoint(x: x(f), y: 0))
        line.addLine(to: CGPoint(x: x(f), y: size.height - 14))
        ctx.stroke(line, with: .color(.secondary.opacity(0.15)), lineWidth: 0.5)
        let label = f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))"
        ctx.draw(Text(verbatim: label).font(.system(size: 9)).foregroundStyle(.secondary),
                 at: CGPoint(x: x(f), y: size.height), anchor: .bottom)
    }
}

// MARK: - Test

struct HearingTestSheet: View {
    private enum Phase { case intro, running }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let onFinish: (SavedHearingTest) -> Void

    @State private var phase: Phase = .intro
    @State private var volumeDown = false
    @State private var throughEQ = true
    @State private var sampling = false
    @State private var session = HearingTestSession()
    @State private var player = TonePlayer()
    @State private var nextTone: Task<Void, Never>?
    @State private var canAnswer = false
    @State private var problem: String?

    /// The sample tone: 1 kHz on the left, 10 dB above where the test starts.
    private static let sampleLevelDB = HearingTest.startLevelDB + 10

    private var eqApplies: Bool { model.settings.eqEnabled && !model.settings.activeBands.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "ear.and.waveform")
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
                Text("Hearing Test").font(.headline)
            }
            switch phase {
            case .intro: intro
            case .running: running
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
        .padding(20)
        .frame(width: 500)
        .onAppear { throughEQ = eqApplies }
        .onDisappear {
            nextTone?.cancel()
            player.stop()
        }
    }

    // MARK: Intro

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Turn the volume down first", systemImage: "speaker.wave.1.fill")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                Text("Set your Mac's volume low before you start, then play the sample tone and raise the volume only until it is soft but clear. Keep the volume there for the whole test. Tapline keeps every tone at a low level, but how loud that is depends on your volume and headphones.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text("Wear your headphones the right way round, in a quiet room. You hear short beeping tones in one ear at a time; say whether you hear them. The tones get quieter until you no longer hear them, then louder again. It takes about 5 to 10 minutes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let output = model.currentOutput {
                Text("Plays on \(output.name).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button(sampling ? LocalizedStringKey("Stop Sample Tone") : LocalizedStringKey("Play Sample Tone")) { toggleSample() }
                Spacer()
            }

            Toggle("Play the tones through the current EQ", isOn: $throughEQ)
                .disabled(!eqApplies)
                .help(Text("With your headphone correction on, test through it: the compensation then adds to it."))

            Toggle("I turned the volume down and set it with the sample tone", isOn: $volumeDown)

            Text("Not a medical hearing test: the result is relative and only meant to fine-tune your EQ.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Start Hearing Test") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!volumeDown || model.currentOutput == nil)
            }
        }
    }

    private func ensurePlayer() -> Bool {
        if player.isRunning { return true }
        guard let output = model.currentOutput else { return false }
        do {
            try player.start(on: output)
            problem = nil
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    private func toggleSample() {
        if sampling {
            player.pause()
            sampling = false
        } else if ensurePlayer() {
            player.play(frequency: 1000, levelDB: Self.sampleLevelDB + eqOffset(.left, 1000), ear: .left)
            sampling = true
        }
    }

    private func start() {
        sampling = false
        player.pause()
        guard ensurePlayer() else { return }
        session = HearingTestSession()
        phase = .running
        scheduleTone(after: .milliseconds(900))
    }

    // MARK: Running

    private var running: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let step = session.current {
                HStack(alignment: .firstTextBaseline) {
                    Text(step.ear == .left ? LocalizedStringKey("Left ear") : LocalizedStringKey("Right ear"))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(step.ear == .left ? HearingColors.left : HearingColors.right)
                    Text(Self.frequencyText(step.frequency))
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Spacer()
                    Text("Tone \(session.index + 1) of \(session.plan.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                ProgressView(value: session.progress)
            }

            Text("Listen for short beeps. Answer as soon as you are sure either way.")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button { respond(heard: true) } label: {
                    Label("I hear it", systemImage: "ear").frame(maxWidth: .infinity)
                }
                .keyboardShortcut("y", modifiers: [])
                Button { respond(heard: false) } label: {
                    Label("I don't hear it", systemImage: "ear.trianglebadge.exclamationmark").frame(maxWidth: .infinity)
                }
                .keyboardShortcut("n", modifiers: [])
            }
            .controlSize(.large)
            .disabled(!canAnswer)

            Text("Keys: Y = I hear it, N = I don't.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Stop Hearing Test") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Skip This Tone") {
                    session.skip()
                    afterAnswer()
                }
                .help(Text("Leaves this frequency out, for instance if the tone is unpleasant"))
                Spacer()
            }
        }
    }

    private func respond(heard: Bool) {
        guard canAnswer else { return }
        session.respond(heard: heard)
        afterAnswer()
    }

    private func afterAnswer() {
        canAnswer = false
        player.pause()
        if session.isFinished {
            finish()
        } else {
            // A pause of varying length, so the rhythm does not tell when the next tone comes.
            scheduleTone(after: .milliseconds(Int.random(in: 600...1200)))
        }
    }

    private func scheduleTone(after delay: Duration) {
        nextTone?.cancel()
        nextTone = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let step = session.current else { return }
            player.play(frequency: step.frequency, levelDB: session.level + eqOffset(step.ear, step.frequency), ear: step.ear)
            // Answers count once the first pulse has had time to play.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            canAnswer = true
        }
    }

    /// What the current EQ does at `frequency` on `ear`'s channel, when the tones go through it.
    private func eqOffset(_ ear: HearingTest.Ear, _ frequency: Double) -> Double {
        guard throughEQ, eqApplies else { return 0 }
        let s = model.settings
        return ResponseCurve.responseDB(bands: s.activeBands, frequencies: [frequency], sampleRate: 48_000, channel: ear.channels)[0]
    }

    private func finish() {
        nextTone?.cancel()
        player.stop()
        let thresholds = session.thresholds
        if !thresholds.commonFrequencies.isEmpty {
            onFinish(SavedHearingTest(thresholds: thresholds, date: Date(),
                                      deviceName: model.currentOutput?.name ?? "", throughEQ: throughEQ && eqApplies))
        }
        dismiss()
    }

    private static func frequencyText(_ f: Double) -> String {
        f >= 1000 ? "\((f / 1000).formatted()) kHz" : "\(Int(f)) Hz"
    }
}
