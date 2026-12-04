import AppKit
import SwiftUI
import TaplineCore
import UniformTypeIdentifiers

struct EffectsPage: View {
    @Environment(AppModel.self) private var model
    @State private var importMessage: String?
    @State private var filterImportMessage: String?

    var body: some View {
        let fx = model.settings.effects
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Effects apply to everything playing through \(model.currentOutput?.name ?? String(localized: "this device")) and are saved per device.")
                    .foregroundStyle(.secondary)

                if let layout = model.speakerLayout {
                    speakersCard(layout)
                }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 16, alignment: .top)], spacing: 16) {
                    Card(title: "Limiter", subtitle: "Catches peaks so boosts never clip. Leave it on unless you are measuring.", systemImage: "waveform.path.badge.minus") {
                        Toggle("Enabled", isOn: binding(\.limiterEnabled, fx.limiterEnabled))
                            .toggleStyle(.switch)
                        LabeledSlider(title: "Ceiling", value: binding(\.limiterCeilingDB, fx.limiterCeilingDB), range: -12...0, format: { Format.gain($0) })
                            .disabled(!fx.limiterEnabled)
                        HStack {
                            Text("Gain reduction").font(.caption).foregroundStyle(.secondary)
                            GainReductionBar(db: model.meters.gainReductionDB)
                                .rotationEffect(.degrees(-90))
                                .frame(width: 8, height: 120)
                                .frame(width: 120, height: 8)
                            Text(String(format: "%.1f dB", model.meters.gainReductionDB))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Card(title: "Output Gain", subtitle: "Overall level after the EQ and effects.", systemImage: "speaker.plus") {
                        LabeledSlider(title: "Gain", value: binding(\.outputGainDB, fx.outputGainDB), range: -24...12, format: { Format.gain($0) })
                    }

                    Card(title: "Balance", subtitle: "Shift the stereo image left or right.", systemImage: "arrow.left.and.right") {
                        LabeledSlider(title: "Balance", value: binding(\.balance, fx.balance), range: -1...1, format: { v in
                            abs(v) < 0.01 ? String(localized: "Center") : (v < 0 ? String(format: "L %.0f", -v * 100) : String(format: "R %.0f", v * 100))
                        })
                    }

                    Card(title: "Stereo Width", subtitle: "Narrow or widen the stereo image. 0% is mono.", systemImage: "arrow.left.and.right.square") {
                        LabeledSlider(title: "Width", value: binding(\.width, fx.width), range: 0...2, format: { Format.percent($0) })
                            .disabled(fx.mono)
                        Toggle("Mono", isOn: binding(\.mono, fx.mono))
                        Toggle("Swap left and right", isOn: binding(\.swapChannels, fx.swapChannels))
                    }

                    Card(title: "Headphone Crossfeed", subtitle: "Blends a little of each channel into the other, like listening to speakers. Reduces fatigue on hard-panned recordings.", systemImage: "headphones") {
                        Toggle("Enabled", isOn: Binding(get: { fx.crossfeedEnabled }, set: { model.setCrossfeed($0) }))
                            .toggleStyle(.switch)
                            .disabled(model.speakerLayout != nil)
                        LabeledSlider(title: "Amount", value: binding(\.crossfeed, fx.crossfeed), range: 0...1, format: { Format.percent($0) })
                            .disabled(!fx.crossfeedEnabled)
                    }

                    virtualSpeakersCard(fx)

                    convolutionCard(fx)

                    loudnessCard(fx)

                    HearingProtectionCard()
                }

                HStack {
                    Spacer()
                    Button("Reset Effects") {
                        model.mutate { $0.effects = EffectsSettings() }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
    }

    private func virtualSpeakersCard(_ fx: EffectsSettings) -> some View {
        let current = model.currentVirtualSpeakers
        return Card(title: "Virtual Speakers", subtitle: "Puts the sound in front of you, like a pair of speakers at ±30°, with binaural impulse responses. For headphones; replaces crossfeed.", systemImage: "hifispeaker.2") {
            Toggle("Enabled", isOn: Binding(get: { fx.virtualSpeakersEnabled }, set: { model.setVirtualSpeakers($0) }))
                .toggleStyle(.switch)
                .disabled(model.speakerLayout != nil)
            HStack {
                Picker("Speakers", selection: Binding(get: { current.id }, set: { importMessage = nil; model.chooseVirtualSpeakers($0) })) {
                    Section("Built in") {
                        ForEach(VirtualSpeakerLibrary.builtIn) { Text($0.name).tag($0.id) }
                    }
                    if !model.speakers.imported.isEmpty {
                        Section("Imported") {
                            ForEach(model.speakers.imported) { Text($0.name).tag($0.id) }
                        }
                    }
                }
                .frame(maxWidth: 320, alignment: .leading)
                Spacer()
                Button("Import…") { importSpeakers() }
                    .help("A HeSuVi or Impulcifer WAV file, a 4-channel file, or two stereo files (one per speaker)")
            }
            Text(Self.detail(current))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if !current.isBuiltIn {
                    Button("Remove “\(current.name)”", role: .destructive) { model.removeVirtualSpeakers(current.id) }
                }
                Spacer()
                Link("Where to find HRIR files", destination: URL(string: "https://github.com/belugaming/tapline#virtual-speakers")!)
                    .font(.caption)
            }
            if let problem = importMessage ?? (fx.virtualSpeakersEnabled ? model.virtualSpeakersProblem : nil) {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func convolutionCard(_ fx: EffectsSettings) -> some View {
        let current = model.currentConvolution
        let filters = model.filters.filters
        return Card(title: "Convolution Filter", subtitle: "Plays everything through a FIR filter from a WAV file: a room or headphone correction made in REW, rePhase, DRC-FIR or another tool. It comes after the EQ.", systemImage: "waveform.path") {
            Toggle("Enabled", isOn: Binding(get: { fx.convolutionEnabled && current != nil }, set: { model.setConvolution($0) }))
                .toggleStyle(.switch)
                .disabled(current == nil || model.speakerLayout != nil)
            HStack {
                Picker("Filter", selection: Binding(get: { current?.id ?? "" }, set: { filterImportMessage = nil; model.chooseConvolution($0) })) {
                    if current == nil {
                        Text("None").tag("")
                    }
                    ForEach(filters) { Text($0.name).tag($0.id) }
                }
                .frame(maxWidth: 320, alignment: .leading)
                .disabled(filters.isEmpty)
                Spacer()
                Button("Import…") { importFilter() }
                    .help("A mono WAV file (played on both channels), a stereo file (left and right), or two mono files (left and right)")
            }
            Text(current.map { Self.detail($0, deviceRate: model.engine.sampleRate) } ?? String(localized: "Import a filter as a WAV file: mono for both channels, stereo for left and right, or two mono files named like “… L” and “… R”. Tapline converts it to the output's sample rate."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let current {
                if current.peakGainDB > 0.05 {
                    Label("This filter boosts some frequencies by up to \(Format.gain(current.peakGainDB)). Keep the limiter on, or lower Output Gain by as much, so loud music cannot clip.", systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Remove “\(current.name)”", role: .destructive) { model.removeConvolution(current.id) }
                    Spacer()
                }
            }
            if model.speakerLayout != nil {
                Label("The filter covers a stereo pair and stays off on this speaker layout.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = filterImportMessage ?? (fx.convolutionEnabled ? model.convolutionProblem : nil) {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static func detail(_ filter: ConvolutionFilterInfo, deviceRate: Double) -> String {
        let channels = filter.isStereo ? String(localized: "Stereo (left and right)") : String(localized: "Mono (both channels)")
        let rate = Format.sampleRate(filter.sampleRate)
        let taps = String(format: String(localized: "%@ taps"), filter.length.formatted())
        // The filter's own delay, plus the block its convolution adds.
        let seconds = filter.delaySeconds + Double(DSPKernel.convolutionLatency) / max(deviceRate, 8000)
        let latency = String(format: String(localized: "%.0f ms latency"), seconds * 1000)
        return "\(channels) · \(rate) · \(taps) · \(latency)"
    }

    private func importFilter() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav]
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose a mono or stereo filter, or two mono files (left and right).")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        do {
            try model.importConvolution(from: panel.urls)
            filterImportMessage = nil
        } catch {
            filterImportMessage = ConvolutionLibrary.message(for: error)
        }
    }

    private func loudnessCard(_ fx: EffectsSettings) -> some View {
        let follows = model.loudnessFollowsVolume
        let needsManual = fx.loudnessLevelSource == .manual || !follows
        let reference = fx.loudnessReferencePhon.clamped(to: EffectsSettings.loudnessReferenceRange)
        let listening = fx.loudnessListeningPhon(outputVolumeDB: model.outputVolumeDB)
        let current = LoudnessCompensation(listeningPhon: listening, referencePhon: reference)
        return Card(title: "Loudness Compensation", subtitle: "At low volume the ear hears less bass and a little less treble. This adds them back as you turn down, following the ISO 226 equal-loudness contours.", systemImage: "ear") {
            Toggle("Enabled", isOn: binding(\.loudnessEnabled, fx.loudnessEnabled))
                .toggleStyle(.switch)
            LabeledSlider(title: "Reference", value: binding(\.loudnessReferencePhon, reference), range: EffectsSettings.loudnessReferenceRange, format: { Self.phon($0) })
            Text("How loud this output plays at full volume: your loudest listening level, where the sound needs no compensation. 80 phon is a loud level, as in a mixing studio.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Listening level", selection: binding(\.loudnessLevelSource, fx.loudnessLevelSource)) {
                Text("From the output volume").tag(LoudnessLevelSource.automatic)
                Text("Set by hand").tag(LoudnessLevelSource.manual)
            }
            .pickerStyle(.segmented)
            if fx.loudnessLevelSource == .automatic, let db = model.outputVolumeDB {
                Text("Output volume \(Format.gain(db)): listening at about \(Self.phon(listening)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if fx.loudnessLevelSource == .automatic {
                Label("macOS has no volume control for \(model.currentOutput?.name ?? String(localized: "this device")): its level is set on the device itself, e.g. a DAC's volume knob. Set the listening level by hand below.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if needsManual {
                LabeledSlider(title: "Listening", value: binding(\.loudnessManualPhon, min(fx.loudnessManualPhon, reference)), range: EqualLoudness.phonRange.lowerBound...reference, format: { Self.phon($0) })
            }
            HStack(spacing: 12) {
                Text("Bass \(Format.gain(current.lowGainDB))")
                Text("Treble \(Format.gain(current.highGainDB))")
                if fx.loudnessEnabled, model.loudnessHeadroomDB < -0.05 {
                    Text("Headroom \(Format.gain(model.loudnessHeadroomDB))")
                        .help("Taken off the whole signal so the added bass cannot clip; the limiter catches the rest.")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(fx.loudnessEnabled ? .primary : .secondary)
        }
    }

    private static func phon(_ value: Double) -> String {
        String(format: String(localized: "%.0f phon"), value)
    }

    /// A multichannel output: which effects reach which speakers, and the speaker corrections.
    private func speakersCard(_ layout: SpeakerLayout) -> some View {
        let setup = model.settings.speakers
        let corrected = setup.layout == layout && !setup.corrections.isEmpty
        return Card(title: "Speakers", subtitle: "\(model.currentOutput?.name ?? "") is a \(layout.name) speaker layout. Tapline processes each of its \(layout.speakerChannels.count) speakers.", systemImage: "hifispeaker.2") {
            Toggle("Play the EQ on every speaker", isOn: Binding(get: { setup.eqOnAllSpeakers }, set: { model.setEQOnAllSpeakers($0) }))
                .toggleStyle(.switch)
            Text("Off: the EQ plays on the front left and right only. On the subwoofer (LFE) channel it never boosts above 120 Hz.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Speaker correction", isOn: Binding(get: { corrected && setup.correctionEnabled }, set: { model.setSpeakerCorrection($0) }))
                .toggleStyle(.switch)
                .disabled(!corrected)
            Text(corrected ? "Each speaker's room correction, trim and delay from the Room page." : "Measure the speakers on the Room page to correct each one.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Label("Balance, width, mono and swap act on the front left and right speakers. Crossfeed, Virtual Speakers and Listen As are for headphones and stay off on this output.", systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func detail(_ set: VirtualSpeakerSet) -> String {
        switch set.id {
        case EffectsSettings.defaultVirtualSpeakers:
            return String(localized: "Neumann KU100 dummy head from the SADIE II database, with the reflections of a treated studio room. Bass and lower mids stay dry.")
        case "sadie-ku100":
            return String(localized: "Neumann KU100 dummy head from the SADIE II database, anechoic: the speakers without a room. The cleanest sound, but it may seem closer to your head.")
        default:
            let layout: String = switch set.layout {
            case .hesuvi14: String(localized: "HeSuVi, 14 channels")
            case .hesuvi7: String(localized: "HeSuVi, 7 channels")
            case .impulcifer16: String(localized: "Impulcifer hrir.wav")
            case .fourChannel: String(localized: "4 channels")
            case .stereoPair: String(localized: "Two stereo files")
            case .mirroredStereo: String(localized: "One speaker, mirrored")
            }
            let rate = Format.sampleRate(set.sampleRate)
            let length = String(format: "%.0f ms", set.duration * 1000)
            return "\(layout) · \(rate) · \(length)"
        }
    }

    private func importSpeakers() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav]
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose a HeSuVi or Impulcifer file, or two stereo files (one per speaker).")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        do {
            try model.importVirtualSpeakers(from: panel.urls)
            importMessage = nil
        } catch {
            importMessage = VirtualSpeakerLibrary.message(for: error)
        }
    }

    private func binding<T: Equatable>(_ key: WritableKeyPath<EffectsSettings, T>, _ current: T) -> Binding<T> {
        Binding(get: { current }, set: { v in model.mutate { $0.effects[keyPath: key] = v } })
    }
}

struct LabeledSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        HStack {
            Text(title)
                .frame(width: 80, alignment: .leading)
            Slider(value: $value, in: range)
            Text(format(value))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .trailing)
        }
    }
}
