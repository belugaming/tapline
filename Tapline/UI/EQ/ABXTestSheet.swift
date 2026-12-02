import SwiftUI
import TaplineCore

/// A blind ABX test between two EQ states, opened from the A/B control on the EQ page.
/// A, B and X play through Tapline itself, level-matched, so loudness gives nothing away;
/// the EQ page and the saved settings stay as they are.
struct ABXTestSheet: View {
    private enum Playing: Hashable { case a, b, x }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var sourceA: AppModel.ABXSource = .current
    @State private var sourceB: AppModel.ABXSource = .bypass
    @State private var trialCount = ABXTest.defaultTrialCount
    @State private var test: ABXTest?
    @State private var stateA: DSPSettings?
    @State private var stateB: DSPSettings?
    @State private var playing: Playing = .x

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "questionmark.square.dashed")
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Blind Test (ABX)").font(.headline)
                    Text("Can you really hear the difference? X is A or B at random on each trial. Switch between A, B and X as often as you like while music plays, then say which one X is.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if model.status != .running {
                Label("Turn Tapline on and play some music to hear the test.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            if let test {
                if let result = test.result {
                    resultView(result, test: test)
                } else {
                    trialView(test)
                }
            } else {
                setupView
            }
        }
        .padding(20)
        .frame(width: 480)
        .onDisappear { model.playForABX(nil) }
    }

    // MARK: Setup

    private var setupView: some View {
        let a = model.abxSettings(for: sourceA)
        let b = model.abxSettings(for: sourceB)
        let same = sourceA == sourceB || (a != nil && a == b)
        return VStack(alignment: .leading, spacing: 12) {
            Form {
                sourcePicker("A", selection: $sourceA)
                sourcePicker("B", selection: $sourceB)
                Picker("Trials", selection: $trialCount) {
                    ForEach(ABXTest.trialCountChoices, id: \.self) { Text(verbatim: "\($0)").tag($0) }
                }
                .help(Text("More trials tell a small difference from luck more reliably."))
            }
            .formStyle(.columns)

            if let needed = ABXResult.correctNeeded(trials: trialCount) {
                Text("You need \(needed) of \(trialCount) right to show that you can hear a difference.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Both are played at the same loudness: the louder one is turned down, so a level difference cannot give X away.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if same {
                Label("A and B are the same.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Start Test") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(a == nil || b == nil || same)
            }
        }
    }

    private func sourcePicker(_ label: LocalizedStringKey, selection: Binding<AppModel.ABXSource>) -> some View {
        Picker(label, selection: selection) {
            Text(currentTitle).tag(AppModel.ABXSource.current)
            Text("EQ off (original sound)").tag(AppModel.ABXSource.bypass)
            if model.hasOtherCompareSlot {
                Text("Other A/B slot").tag(AppModel.ABXSource.otherSlot)
            }
            Divider()
            ForEach(model.allPresets) { preset in
                Text(verbatim: preset.name).tag(AppModel.ABXSource.preset(preset.id))
            }
        }
    }

    private var currentTitle: String {
        if let name = model.matchingPreset?.name {
            return String(localized: "Current EQ (\(name))")
        }
        return String(localized: "Current EQ")
    }

    private func start() {
        guard let a = model.abxSettings(for: sourceA), let b = model.abxSettings(for: sourceB) else { return }
        let (ma, mb) = DSPSettings.levelMatchedForABX(a, b, sampleRate: model.engine.sampleRate)
        stateA = ma
        stateB = mb
        test = ABXTest(trialCount: trialCount)
        play(.x)
    }

    // MARK: Trials

    private func trialView(_ test: ABXTest) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Trial \(test.currentIndex + 1) of \(test.trialCount)")
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                Spacer()
                ProgressView(value: Double(test.currentIndex), total: Double(test.trialCount))
                    .frame(width: 140)
            }

            Text("Listen")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                playButton(.a, title: "A", key: "a")
                playButton(.b, title: "B", key: "b")
                playButton(.x, title: "X", key: "x")
            }

            Text("Which one is X?")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button { answer(.a) } label: {
                    Text("X is A").frame(maxWidth: .infinity)
                }
                .keyboardShortcut("1", modifiers: [])
                Button { answer(.b) } label: {
                    Text("X is B").frame(maxWidth: .infinity)
                }
                .keyboardShortcut("2", modifiers: [])
            }
            .controlSize(.large)

            Text("Keys: A, B and X switch; 1 and 2 answer.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Stop Test") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
            }
        }
    }

    private func playButton(_ which: Playing, title: String, key: KeyEquivalent) -> some View {
        Button { play(which) } label: {
            Text(verbatim: title)
                .font(.title2.weight(.bold).monospaced())
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(playing == which ? Color.white : Color.primary)
                .background(playing == which ? Theme.accent : Color.secondary.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(key, modifiers: [])
        .accessibilityAddTraits(playing == which ? .isSelected : [])
    }

    private func play(_ which: Playing) {
        guard let stateA, let stateB, let x = test?.currentX else { return }
        playing = which
        switch which {
        case .a: model.playForABX(stateA)
        case .b: model.playForABX(stateB)
        case .x: model.playForABX(x == .a ? stateA : stateB)
        }
    }

    private func answer(_ choice: ABXTest.Choice) {
        test?.answer(choice)
        if test?.isFinished == true {
            model.playForABX(nil)
        } else {
            play(.x)
        }
    }

    // MARK: Result

    private func resultView(_ result: ABXResult, test: ABXTest) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(result.correct) of \(result.trials) correct")
                .font(.title2.weight(.semibold))
                .monospacedDigit()
            HStack(spacing: 4) {
                ForEach(Array(test.trials.enumerated()), id: \.offset) { _, trial in
                    Image(systemName: trial.isCorrect ? "checkmark.circle.fill" : "xmark.circle")
                        .foregroundStyle(trial.isCorrect ? Color.green : Color.secondary)
                }
            }
            Text("Chance of doing at least this well by guessing: \(Self.percent(result.pValue))")
                .font(.callout)
                .monospacedDigit()
            Label {
                Text(result.canHearIt
                     ? LocalizedStringKey("You can hear it: a score this good is very unlikely by luck (less than 1 in 20).")
                     : LocalizedStringKey("Not shown: a score like this can easily happen by guessing. There may be no audible difference, or it is too small to hear reliably."))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: result.canHearIt ? "ear.fill" : "questionmark.circle")
                    .foregroundStyle(result.canHearIt ? Theme.accent : .secondary)
            }
            .font(.callout.weight(.medium))

            HStack {
                Button("Test Again") {
                    self.test = nil
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private static func percent(_ p: Double) -> String {
        p.formatted(.percent.precision(.significantDigits(1...2)))
    }
}
