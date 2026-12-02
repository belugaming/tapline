import CoreAudio
import SwiftUI
import TaplineCore

/// Hearing protection on the Effects page: the calibration, the estimated level and daily dose,
/// the ceiling, the sustained-level guard, the treble guard and the notifications.
struct HearingProtectionCard: View {
    @Environment(AppModel.self) private var model
    @State private var draft = SPLCalibration()
    @State private var editing = false
    @State private var showNotifications = false

    var body: some View {
        let hp = model.hearingSettings
        let hearing = model.hearing
        let knob = model.outputVolumeDB == nil
        Card(title: "Hearing Protection", subtitle: "Estimates how loud your headphones play, keeps a daily dose, and turns sudden or sustained loud sound down.", systemImage: "ear.trianglebadge.exclamationmark") {
            Label("An estimate from the digital level and your calibration, not a measurement and not a medical device.", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Level and dose.
            if let cal = hp.calibration, cal.fullScaleSPL != nil {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hearing.levelDBA.map { String(format: String(localized: "≈ %.0f dB(A)"), $0) } ?? "—")
                            .font(.title3.monospacedDigit().weight(.semibold))
                        Text(String(format: String(localized: "last second, ±%.0f dB"), cal.uncertaintyDB))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(String(format: "%.0f %%", hearing.dosePercent))
                            .font(.title3.monospacedDigit().weight(.semibold))
                            .foregroundStyle(hearing.dosePercent >= 100 ? .red : (hearing.dosePercent >= 50 ? .orange : .primary))
                        Text("of today's allowance (85 dB(A) for 8 h)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if knob {
                    Label("macOS cannot see this output's volume: it is on the device itself. The estimate and the ceiling only hold at the knob position you calibrated with.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Label("Not calibrated: Tapline cannot estimate the level of this output, so the ceiling and the sustained-level guard are off. The treble guard works without calibration.", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            DisclosureGroup(isExpanded: $editing) {
                calibrationEditor(hp)
            } label: {
                Text(hp.isCalibrated ? LocalizedStringKey("SPL calibration") : LocalizedStringKey("Calibrate…"))
            }

            Divider()

            // Ceiling.
            Toggle("Level ceiling", isOn: Binding(get: { hp.ceilingEnabled }, set: { v in model.updateHearing { $0.ceilingEnabled = v } }))
                .toggleStyle(.switch)
                .disabled(!hp.isCalibrated)
            LabeledSlider(title: "Ceiling", value: Binding(get: { hp.ceilingSPL }, set: { v in model.updateHearing { $0.ceilingSPL = v.rounded() } }),
                          range: HearingProtectionSettings.ceilingRange, format: { String(format: String(localized: "%.0f dB SPL"), $0) })
                .disabled(!hp.isCalibrated || !hp.ceilingEnabled)
            if hp.isCalibrated, hp.ceilingEnabled, let c = hp.calibration?.digitalCeiling(spl: hp.ceilingSPL, volumeDB: model.outputVolumeDB) {
                Text(String(format: String(localized: "The limiter holds peaks at %.1f dBFS at the current volume: sudden loud sound is caught within milliseconds."), 20 * log10(c)))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Sustained level.
            Toggle("Turn down sustained loud listening", isOn: Binding(get: { hp.sustainedEnabled }, set: { v in model.updateHearing { $0.sustainedEnabled = v } }))
                .toggleStyle(.switch)
                .disabled(!hp.isCalibrated)
            LabeledSlider(title: "Above", value: Binding(get: { hp.sustainedDBA }, set: { v in model.updateHearing { $0.sustainedDBA = v.rounded() } }),
                          range: HearingProtectionSettings.sustainedRange, format: { String(format: String(localized: "%.0f dB(A)"), $0) })
                .disabled(!hp.isCalibrated || !hp.sustainedEnabled)
            if hp.sustainedEnabled, hp.isCalibrated {
                Text(hearing.attenuationDB < -0.05
                     ? String(format: String(localized: "The last minute averaged %.0f dB(A): turned down by %.1f dB."), hearing.minuteDBA ?? 0, -hearing.attenuationDB)
                     : String(localized: "When the average over a minute stays above this, Tapline turns down slowly (at most 12 dB) and lets you know."))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            // Treble guard.
            Toggle("Treble guard", isOn: Binding(get: { hp.trebleGuardEnabled }, set: { v in model.updateHearing { $0.trebleGuardEnabled = v } }))
                .toggleStyle(.switch)
                .disabled(model.speakerLayout != nil)
            Text("Ducks 2–12 kHz, where the ear is most easily hurt, when it jumps far above the music around it (a squeal, feedback, a glitch) or a single steady tone takes over. Needs no calibration, so it also works with a volume knob. Ordinary bright music passes untouched.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Sensitivity", selection: Binding(get: { hp.trebleSensitivity }, set: { v in model.updateHearing { $0.trebleSensitivity = v } })) {
                Text("Low").tag(TrebleGuardSensitivity.low)
                Text("Medium").tag(TrebleGuardSensitivity.medium)
                Text("High").tag(TrebleGuardSensitivity.high)
            }
            .pickerStyle(.segmented)
            .disabled(!hp.trebleGuardEnabled)
            Toggle("Also cap the treble band", isOn: Binding(get: { hp.trebleCapEnabled }, set: { v in model.updateHearing { $0.trebleCapEnabled = v } }))
                .disabled(!hp.trebleGuardEnabled)
            LabeledSlider(title: "Cap", value: Binding(get: { hp.trebleCapDBFS }, set: { v in model.updateHearing { $0.trebleCapDBFS = v.rounded() } }),
                          range: HearingProtectionSettings.capRange, format: { String(format: String(localized: "%.0f dBFS"), $0) })
                .disabled(!hp.trebleGuardEnabled || !hp.trebleCapEnabled)
            HStack {
                Text("Treble guard").font(.caption).foregroundStyle(.secondary)
                GainReductionBar(db: Float(max(hearing.trebleCutDB, -hearing.tonalCutDB)))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 8, height: 120)
                    .frame(width: 120, height: 8)
                Text(String(format: "%.1f dB", max(hearing.trebleCutDB, -hearing.tonalCutDB)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if model.speakerLayout != nil {
                Text("The treble guard is for headphones and stays off on a speaker layout.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            DisclosureGroup("Notifications", isExpanded: $showNotifications) {
                ForEach(HearingMonitor.EventKind.allCases, id: \.self) { kind in
                    Toggle(kind.title, isOn: Binding(get: { hearing.notifies(kind) }, set: { hearing.setNotifies(kind, $0) }))
                }
                if hearing.notificationsUnavailable {
                    Text("macOS did not allow notifications for Tapline, so they show in the menu bar panel instead.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear { draft = hp.calibration ?? Self.defaultDraft(for: model.currentOutput) }
        .onChange(of: model.currentDeviceUID) { draft = model.hearingSettings.calibration ?? Self.defaultDraft(for: model.currentOutput) }
        .onDisappear { model.hearing.stopCalibrationTone() }
    }

    static func defaultDraft(for output: AudioDevice?) -> SPLCalibration {
        var c = SPLCalibration()
        if output?.transportType == kAudioDeviceTransportTypeBuiltIn { c.outputVolts = OutputVoltagePreset.macHeadphoneJack[0].volts }
        return c
    }

    @ViewBuilder
    private func calibrationEditor(_ hp: HearingProtectionSettings) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Method", selection: $draft.method) {
                Text("Headphone specs").tag(SPLCalibration.Method.specs)
                Text("Measure with an SPL meter").tag(SPLCalibration.Method.measured)
            }
            .pickerStyle(.segmented)
            if draft.method == .specs {
                HStack {
                    Text("Sensitivity").frame(width: 110, alignment: .leading)
                    TextField("", value: $draft.sensitivity, format: .number.precision(.fractionLength(0...1)))
                        .frame(width: 60)
                    Picker("", selection: $draft.sensitivityUnit) {
                        Text("dB SPL/mW").tag(SPLCalibration.SensitivityUnit.perMilliwatt)
                        Text("dB SPL/V").tag(SPLCalibration.SensitivityUnit.perVolt)
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }
                if draft.sensitivityUnit == .perMilliwatt {
                    HStack {
                        Text("Impedance").frame(width: 110, alignment: .leading)
                        TextField("", value: $draft.impedanceOhms, format: .number.precision(.fractionLength(0...1)))
                            .frame(width: 60)
                        Text("Ω")
                    }
                }
                HStack {
                    Text("Output at 0 dBFS").frame(width: 110, alignment: .leading)
                    TextField("", value: $draft.outputVolts, format: .number.precision(.fractionLength(0...3)))
                        .frame(width: 60)
                    Text("V rms")
                    if model.currentOutput?.transportType == kAudioDeviceTransportTypeBuiltIn {
                        Menu("Mac") {
                            ForEach(OutputVoltagePreset.macHeadphoneJack) { p in
                                Button(p.name) { draft.outputVolts = p.volts }
                            }
                        }
                        .fixedSize()
                    }
                }
                Text("From the headphones' data sheet, and the output's voltage for a full-scale sine at full volume (a DAC's or amplifier's spec sheet; with a volume knob, at the knob position you listen at).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Hold a phone's SPL meter app (or a sound level meter) against the ear cup, play the tone, and enter what it shows. Rough: expect ±5 dB.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(model.hearing.playingTone ? "Stop Tone" : "Play 1 kHz Tone") {
                        if model.hearing.playingTone { model.hearing.stopCalibrationTone() }
                        else if let output = model.currentOutput { model.hearing.playCalibrationTone(on: output) }
                    }
                    Text(String(format: String(localized: "%.0f dBFS, at the current volume"), HearingMonitor.toneDBFS))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Meter shows").frame(width: 110, alignment: .leading)
                    TextField("", value: $draft.measuredSPL, format: .number.precision(.fractionLength(0...1)))
                        .frame(width: 60)
                    Text("dB SPL")
                }
            }
            HStack {
                Button("Use This Calibration") {
                    var c = draft
                    if c.method == .measured {
                        c.toneDBFS = HearingMonitor.toneDBFS
                        c.volumeDBAtCalibration = model.outputVolumeDB
                    }
                    model.hearing.stopCalibrationTone()
                    model.updateHearing { $0.calibration = c }
                }
                .disabled(!draftIsValid)
                if hp.calibration != nil {
                    Button("Remove", role: .destructive) { model.updateHearing { $0.calibration = nil } }
                }
                Spacer()
                if let fs = draftForCheck.fullScaleSPL {
                    Text(String(format: String(localized: "Full scale ≈ %.0f dB SPL"), fs))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.top, 4)
    }

    private var draftForCheck: SPLCalibration {
        var c = draft
        if c.method == .measured {
            c.toneDBFS = HearingMonitor.toneDBFS
            c.volumeDBAtCalibration = model.outputVolumeDB
        }
        return c
    }

    private var draftIsValid: Bool { draftForCheck.isValid }
}

/// One line for the menu bar panel: the level estimate and today's dose, and a banner for
/// guard events that could not be posted as notifications.
struct HearingStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let hp = model.hearingSettings
        let hearing = model.hearing
        VStack(alignment: .leading, spacing: 4) {
            if hp.isCalibrated || hp.trebleGuardEnabled {
                HStack(spacing: 6) {
                    Image(systemName: "ear").foregroundStyle(.secondary).frame(width: 18)
                    if hp.isCalibrated {
                        Text(hearing.levelDBA.map { String(format: String(localized: "≈ %.0f dB(A)"), $0) } ?? "—")
                            .monospacedDigit()
                        Text(String(format: String(localized: "today %.0f %%"), hearing.dosePercent))
                            .monospacedDigit()
                            .foregroundStyle(hearing.dosePercent >= 100 ? .red : .secondary)
                    } else {
                        Text("Not calibrated").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if hearing.trebleCutDB > 0.5 || hearing.tonalCutDB < -0.5 || hearing.attenuationDB < -0.5 {
                        Image(systemName: "shield.lefthalf.filled").foregroundStyle(.orange)
                            .help("A hearing guard is turning the sound down.")
                    }
                }
                .font(.caption)
            }
            if let banner = hearing.banner {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(banner.text).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { hearing.dismissBanner() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                }
                .font(.caption)
                .padding(6)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}
