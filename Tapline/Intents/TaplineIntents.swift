import AppIntents
import Foundation
import TaplineCore

// Shortcuts and Siri actions. They run in the Tapline process (there is no extension), so they
// act on the running app's AppModel: Shortcuts starts Tapline first if it is not running.

/// The AppModel the actions act on, set when the app starts.
@MainActor
enum IntentTarget {
    static weak var model: AppModel?

    /// The running model. Right after Shortcuts launched Tapline, the SwiftUI app may still be
    /// setting up, so wait a moment for it.
    static func current() async throws -> AppModel {
        for _ in 0..<50 {
            if let model { return model }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw TaplineIntentError.notReady
    }

    static func presets() async throws -> [PresetEntity] {
        try await current().allPresets.map(PresetEntity.init)
    }

    /// Siri phrases name presets ("Apply Warm in Tapline"): refresh them when presets change.
    static func presetsChanged() {
        TaplineShortcuts.updateAppShortcutParameters()
    }
}

enum TaplineIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notReady
    case presetNotFound
    case noRoomCorrection
    case noListenAs

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: "Tapline is not ready yet. Try again in a moment."
        case .presetNotFound: "That preset no longer exists."
        case .noRoomCorrection: "This output has no room correction. Measure your speakers on the Room page first."
        case .noListenAs: "Choose a device to listen as in Tapline first."
        }
    }
}

// MARK: - Types

enum SwitchState: String, AppEnum {
    case on, off, toggle

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "State"
    static let caseDisplayRepresentations: [SwitchState: DisplayRepresentation] = [
        .on: "On",
        .off: "Off",
        .toggle: "Toggle",
    ]

    func resolve(current: Bool) -> Bool {
        switch self {
        case .on: true
        case .off: false
        case .toggle: !current
        }
    }
}

/// The processing a "Set Correction" action switches, on the current output.
enum CorrectionKind: String, AppEnum {
    case roomCorrection, crossfeed, virtualSpeakers, listenAs

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Correction"
    static let caseDisplayRepresentations: [CorrectionKind: DisplayRepresentation] = [
        .roomCorrection: "Room correction",
        .crossfeed: "Crossfeed",
        .virtualSpeakers: "Virtual Speakers",
        .listenAs: "Listen as",
    ]
}

struct PresetEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Preset"
    static let defaultQuery = PresetQuery()

    let id: UUID
    let name: String
    let isBuiltIn: Bool

    init(_ preset: EQPreset) {
        id = preset.id
        name = preset.name
        isBuiltIn = preset.isBuiltIn
    }

    var displayRepresentation: DisplayRepresentation {
        isBuiltIn ? DisplayRepresentation(title: "\(name)", subtitle: "Built-in") : DisplayRepresentation(title: "\(name)")
    }
}

/// The built-in presets and the user's own, as in the preset menu.
struct PresetQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [PresetEntity] {
        let all = try await IntentTarget.presets()
        return identifiers.compactMap { id in all.first { $0.id == id } }
    }

    func entities(matching string: String) async throws -> [PresetEntity] {
        let all = try await IntentTarget.presets()
        let query = string.trimmingCharacters(in: .whitespaces)
        let exact = all.filter { $0.name.localizedCaseInsensitiveCompare(query) == .orderedSame }
        return exact.isEmpty ? all.filter { $0.name.localizedStandardContains(query) } : exact
    }

    func suggestedEntities() async throws -> [PresetEntity] {
        try await IntentTarget.presets()
    }
}

// MARK: - Actions

struct SetEQIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn EQ On or Off"
    static let description = IntentDescription("Switches the EQ of the current output on or off, like the EQ switch in Tapline. Effects such as the limiter keep playing.")

    @Parameter(title: "State", default: .toggle)
    var state: SwitchState

    static var parameterSummary: some ParameterSummary {
        Summary("Turn EQ \(\.$state)")
    }

    init() {}
    init(state: SwitchState) { self.state = state }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let model = try await IntentTarget.current()
        let on = state.resolve(current: model.settings.eqEnabled)
        model.setEQEnabled(on)
        return .result(value: on)
    }
}

struct SetProcessingIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Tapline On or Off"
    static let description = IntentDescription("Starts or stops all of Tapline's processing, like the power switch in the menu bar. When it is off, apps play directly to your output.")

    @Parameter(title: "State", default: .toggle)
    var state: SwitchState

    static var parameterSummary: some ParameterSummary {
        Summary("Turn Tapline \(\.$state)")
    }

    init() {}
    init(state: SwitchState) { self.state = state }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let model = try await IntentTarget.current()
        let on = state.resolve(current: model.powerOn)
        await model.setPower(on)
        return .result(value: on)
    }
}

struct ApplyPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply Preset"
    static let description = IntentDescription("Applies an EQ preset to the current output and switches the EQ on.")

    @Parameter(title: "Preset")
    var preset: PresetEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Apply \(\.$preset)")
    }

    init() {}
    init(preset: PresetEntity) { self.preset = preset }

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = try await IntentTarget.current()
        guard let found = model.allPresets.first(where: { $0.id == preset.id }) else {
            throw TaplineIntentError.presetNotFound
        }
        model.apply(found)
        return .result()
    }
}

struct GetCurrentPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Current Preset"
    static let description = IntentDescription("Gives the preset whose curve the current output plays, or nothing when the curve was edited since.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<PresetEntity?> & ProvidesDialog {
        let model = try await IntentTarget.current()
        guard let preset = model.matchingPreset else {
            return .result(value: nil, dialog: "Tapline plays a custom curve, not a saved preset.")
        }
        let name = preset.name
        return .result(value: PresetEntity(preset), dialog: "Tapline plays \(name).")
    }
}

struct SetOutputGainIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Output Gain"
    static let description = IntentDescription("Sets the output gain of the current output (Effects page), from -24 to +12 dB.")

    @Parameter(title: "Gain (dB)", default: 0, controlStyle: .field, inclusiveRange: (-24, 12))
    var gain: Double

    static var parameterSummary: some ParameterSummary {
        Summary("Set output gain to \(\.$gain) dB")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = try await IntentTarget.current()
        let value = gain.clamped(to: EffectsSettings.outputGainRange)
        model.mutate { $0.effects.outputGainDB = value }
        return .result()
    }
}

struct SetCorrectionIntent: AppIntent {
    static let title: LocalizedStringResource = "Turn Correction On or Off"
    static let description = IntentDescription("Switches room correction, crossfeed, Virtual Speakers or Listen as on or off for the current output.")

    @Parameter(title: "Correction")
    var correction: CorrectionKind

    @Parameter(title: "State", default: .toggle)
    var state: SwitchState

    static var parameterSummary: some ParameterSummary {
        Summary("Turn \(\.$correction) \(\.$state)")
    }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        let model = try await IntentTarget.current()
        let s = model.settings
        let on: Bool
        switch correction {
        case .roomCorrection:
            guard !s.speakers.corrections.isEmpty else { throw TaplineIntentError.noRoomCorrection }
            on = state.resolve(current: s.speakers.correctionEnabled)
            model.setSpeakerCorrection(on)
        case .crossfeed:
            on = state.resolve(current: s.effects.crossfeedEnabled)
            model.setCrossfeed(on)
        case .virtualSpeakers:
            on = state.resolve(current: s.effects.virtualSpeakersEnabled)
            model.setVirtualSpeakers(on)
        case .listenAs:
            guard model.simulation != nil else { throw TaplineIntentError.noListenAs }
            on = state.resolve(current: model.simulating)
            model.setSimulating(on)
        }
        return .result(value: on)
    }
}

// MARK: - Siri and Spotlight

struct TaplineShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SetEQIntent(state: .off),
            phrases: [
                "Turn off \(.applicationName) EQ",
                "Turn off the EQ in \(.applicationName)",
            ],
            shortTitle: "Turn EQ Off",
            systemImageName: "slider.horizontal.below.square.and.square.filled"
        )
        AppShortcut(
            intent: SetEQIntent(state: .on),
            phrases: [
                "Turn on \(.applicationName) EQ",
                "Turn on the EQ in \(.applicationName)",
            ],
            shortTitle: "Turn EQ On",
            systemImageName: "slider.vertical.3"
        )
        AppShortcut(
            intent: SetEQIntent(state: .toggle),
            phrases: [
                "Toggle \(.applicationName) EQ",
                "Bypass \(.applicationName)",
            ],
            shortTitle: "Toggle EQ",
            systemImageName: "power"
        )
        AppShortcut(
            intent: ApplyPresetIntent(),
            phrases: [
                "Apply \(\.$preset) in \(.applicationName)",
                "Switch \(.applicationName) to \(\.$preset)",
                "Apply a \(.applicationName) preset",
            ],
            shortTitle: "Apply Preset",
            systemImageName: "list.bullet"
        )
        AppShortcut(
            intent: GetCurrentPresetIntent(),
            phrases: [
                "Which \(.applicationName) preset is on",
                "What is the current \(.applicationName) preset",
            ],
            shortTitle: "Current Preset",
            systemImageName: "questionmark.circle"
        )
    }
}
