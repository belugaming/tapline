import Foundation
import Testing
@testable import TaplineCore

@Suite struct PresetFolderSyncTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func preset(_ name: String, gain: Double = 3, id: UUID = UUID()) -> EQPreset {
        EQPreset(id: id, name: name, bands: [EQBand(type: .peak, frequency: 1000, gain: gain, q: 1)])
    }

    /// A folder in memory, and one Mac's view of it.
    struct Mac {
        var local: [EQPreset] = []
        var state = PresetSyncState()

        /// Syncs with `folder` like the app does: writes, then removals, then the new state.
        @discardableResult
        mutating func sync(_ folder: inout [String: PresetFile], now: Date = PresetFolderSyncTests.t0, incomplete: Bool = false) -> PresetSyncPlan {
            let remote = folder.map { RemotePreset(fileName: $0.key, file: $0.value) }
            let plan = PresetFolderSync.plan(local: local, remote: remote, state: state, remoteIncomplete: incomplete, now: now)
            for w in plan.writes { folder[w.fileName] = w.file }
            for r in plan.removals { folder[r] = nil }
            local = plan.local
            state = plan.state
            return plan
        }

        /// The user edits a preset at `date` (AppModel stamps the change).
        mutating func edit(_ id: UUID, at date: Date, _ change: (inout EQPreset) -> Void) {
            let i = local.firstIndex { $0.id == id }!
            change(&local[i])
            state.localModified[id] = date
        }
    }

    @Test func firstSyncWritesEveryLocalPresetAndKeepsThem() {
        var folder: [String: PresetFile] = [:]
        var mac = Mac(local: [Self.preset("Warm"), Self.preset("Bright")])
        let plan = mac.sync(&folder)
        #expect(Set(folder.keys) == ["Warm.json", "Bright.json"])
        #expect(plan.removals.isEmpty)
        #expect(mac.local.map(\.name) == ["Warm", "Bright"])
        #expect(folder["Warm.json"]?.preset == mac.local[0])
        // Nothing left to do.
        #expect(mac.sync(&folder).isEmpty)
    }

    @Test func builtInPresetsAreNotSynced() {
        var folder: [String: PresetFile] = [:]
        var mac = Mac(local: [BuiltInPresets.all[0], Self.preset("Mine")])
        mac.sync(&folder)
        #expect(Array(folder.keys) == ["Mine.json"])
    }

    @Test func presetFromTheOtherMacArrives() {
        var folder: [String: PresetFile] = [:]
        var a = Mac(local: [Self.preset("Warm")])
        var b = Mac(local: [Self.preset("Studio")])
        a.sync(&folder)
        b.sync(&folder)
        a.sync(&folder)
        #expect(Set(a.local.map(\.name)) == ["Warm", "Studio"])
        #expect(Set(b.local.map(\.name)) == ["Warm", "Studio"])
        #expect(a.sync(&folder).isEmpty && b.sync(&folder).isEmpty)
    }

    @Test func editOnOneMacReachesTheOther() {
        var folder: [String: PresetFile] = [:]
        let warm = Self.preset("Warm")
        var a = Mac(local: [warm])
        var b = Mac()
        a.sync(&folder); b.sync(&folder)

        a.edit(warm.id, at: Self.t0 + 60) { $0.bands[0].gain = -2 }
        let write = a.sync(&folder, now: Self.t0 + 61)
        #expect(write.writes.map(\.fileName) == ["Warm.json"])
        #expect(folder["Warm.json"]?.modified == Self.t0 + 60)

        let read = b.sync(&folder, now: Self.t0 + 62)
        #expect(read.writes.isEmpty)
        #expect(b.local.first?.bands.first?.gain == -2)
    }

    @Test func editedOnBothMacsTheLaterWinsAndTheOtherBecomesAConflictCopy() {
        var folder: [String: PresetFile] = [:]
        let warm = Self.preset("Warm")
        var a = Mac(local: [warm])
        var b = Mac()
        a.sync(&folder); b.sync(&folder)

        a.edit(warm.id, at: Self.t0 + 10) { $0.bands[0].gain = 1 } // earlier
        b.edit(warm.id, at: Self.t0 + 20) { $0.bands[0].gain = 5 } // later
        a.sync(&folder, now: Self.t0 + 30)
        let plan = b.sync(&folder, now: Self.t0 + 40)
        #expect(plan.conflicts == ["Warm (conflict)"])
        // B's later edit keeps the preset; A's is a copy, on both Macs once A syncs.
        #expect(b.local.first { $0.id == warm.id }?.bands[0].gain == 5)
        #expect(b.local.first { $0.name == "Warm (conflict)" }?.bands[0].gain == 1)
        a.sync(&folder, now: Self.t0 + 50)
        #expect(Set(a.local.map(\.name)) == ["Warm", "Warm (conflict)"])
        #expect(a.local.first { $0.id == warm.id }?.bands[0].gain == 5)
        #expect(Set(folder.keys) == ["Warm.json", "Warm (conflict).json"])
    }

    @Test func remoteEditNewerThanLocalEditWinsLocally() {
        var folder: [String: PresetFile] = [:]
        let warm = Self.preset("Warm")
        var a = Mac(local: [warm])
        var b = Mac()
        a.sync(&folder); b.sync(&folder)

        b.edit(warm.id, at: Self.t0 + 10) { $0.bands[0].gain = 5 } // earlier
        b.sync(&folder, now: Self.t0 + 11)
        a.edit(warm.id, at: Self.t0 + 20) { $0.bands[0].gain = 1 } // later, before A saw B's
        let plan = a.sync(&folder, now: Self.t0 + 30)
        #expect(plan.conflicts == ["Warm (conflict)"])
        #expect(a.local.first { $0.id == warm.id }?.bands[0].gain == 1)
        #expect(a.local.first { $0.name == "Warm (conflict)" }?.bands[0].gain == 5)
        #expect(folder["Warm.json"]?.preset.bands[0].gain == 1)
    }

    @Test func deletingOnOneMacDeletesOnTheOther() {
        var folder: [String: PresetFile] = [:]
        let warm = Self.preset("Warm"), keep = Self.preset("Keep")
        var a = Mac(local: [warm, keep])
        var b = Mac()
        a.sync(&folder); b.sync(&folder)

        a.local.removeAll { $0.id == warm.id }
        let plan = a.sync(&folder)
        #expect(plan.removals == ["Warm.json"])
        b.sync(&folder)
        #expect(b.local.map(\.name) == ["Keep"])
    }

    @Test func aPresetChangedOnOneMacSurvivesItsDeletionOnTheOther() {
        var folder: [String: PresetFile] = [:]
        let warm = Self.preset("Warm")
        var a = Mac(local: [warm])
        var b = Mac()
        a.sync(&folder); b.sync(&folder)

        a.local = []
        a.sync(&folder)
        #expect(folder.isEmpty)
        b.edit(warm.id, at: Self.t0 + 5) { $0.bands[0].gain = 9 }
        b.sync(&folder)
        #expect(b.local.first?.bands[0].gain == 9)
        #expect(folder["Warm.json"] != nil)
        a.sync(&folder)
        #expect(a.local.first?.bands[0].gain == 9)

        // And the other way round: edited in the folder, deleted locally.
        b.edit(warm.id, at: Self.t0 + 6) { $0.bands[0].gain = 4 }
        b.sync(&folder)
        a.local = []
        a.sync(&folder)
        #expect(a.local.first?.bands[0].gain == 4)
    }

    @Test func filesNotDownloadedYetNeverDeleteLocalPresets() {
        var folder: [String: PresetFile] = [:]
        let warm = Self.preset("Warm")
        var a = Mac(local: [warm, Self.preset("Other")])
        a.sync(&folder)
        // iCloud evicted Warm.json: only its placeholder is in the folder.
        let hidden = folder.removeValue(forKey: "Warm.json")
        let plan = a.sync(&folder, incomplete: true)
        #expect(a.local.contains { $0.id == warm.id })
        #expect(!plan.writes.contains { $0.fileName == "Warm.json" })
        folder["Warm.json"] = hidden
        #expect(a.sync(&folder).isEmpty)
    }

    @Test func anEmptyFolderIsRestoredNotPropagated() {
        var folder: [String: PresetFile] = [:]
        var a = Mac(local: [Self.preset("Warm"), Self.preset("Bright")])
        a.sync(&folder)
        folder = [:] // e.g. Dropbox not running, or the folder was emptied
        let plan = a.sync(&folder)
        #expect(a.local.count == 2)
        #expect(Set(plan.writes.map(\.fileName)) == ["Warm.json", "Bright.json"])
    }

    @Test func renamingRenamesTheFile() {
        var folder: [String: PresetFile] = [:]
        let warm = Self.preset("Warm")
        var a = Mac(local: [warm])
        var b = Mac()
        a.sync(&folder); b.sync(&folder)
        a.edit(warm.id, at: Self.t0 + 1) { $0.name = "Warmer" }
        let plan = a.sync(&folder)
        #expect(plan.writes.map(\.fileName) == ["Warmer.json"])
        #expect(plan.removals == ["Warm.json"])
        #expect(Array(folder.keys) == ["Warmer.json"])
        b.sync(&folder)
        #expect(b.local.map(\.name) == ["Warmer"])
        #expect(b.local.first?.id == warm.id)
    }

    @Test func sameNamesGetNumberedFiles() {
        var folder: [String: PresetFile] = [:]
        var a = Mac(local: [Self.preset("A/B", gain: 1), Self.preset("A/B", gain: 2)])
        a.sync(&folder)
        #expect(Set(folder.keys) == ["A-B.json", "A-B 2.json"])
        #expect(a.sync(&folder).isEmpty)
    }

    @Test func aDuplicatedFileBecomesAConflictCopy() {
        var folder: [String: PresetFile] = [:]
        let warm = Self.preset("Warm")
        var a = Mac(local: [warm])
        a.sync(&folder)
        var copy = folder["Warm.json"]!
        copy.preset.bands[0].gain = 7
        copy.modified = Self.t0 - 100
        folder["Warm 2.json"] = copy // iCloud's or the Finder's duplicate, same id
        let plan = a.sync(&folder)
        #expect(plan.conflicts == ["Warm (conflict)"])
        #expect(plan.removals == ["Warm 2.json"])
        #expect(a.local.count == 2)
        #expect(Set(a.local.map(\.id)).count == 2)
        #expect(a.sync(&folder).isEmpty)
    }

    @Test func theSamePresetMadeOnBothMacsIsKeptOnce() {
        var folder: [String: PresetFile] = [:]
        var a = Mac(local: [Self.preset("HD 600 AutoEQ")])
        var b = Mac(local: [Self.preset("HD 600 AutoEQ")]) // same curve, another id
        a.sync(&folder)
        b.sync(&folder)
        #expect(b.local.count == 1)
        #expect(b.local.first?.id == a.local.first?.id)
        #expect(folder.count == 1)
    }

    @Test func sameNameDifferentCurveKeepsBoth() {
        var folder: [String: PresetFile] = [:]
        var a = Mac(local: [Self.preset("Mine", gain: 1)])
        var b = Mac(local: [Self.preset("Mine", gain: 2)])
        a.sync(&folder)
        b.sync(&folder)
        #expect(b.local.count == 2)
        #expect(Set(folder.keys) == ["Mine.json", "Mine 2.json"])
    }

    @Test func fileNames() {
        #expect(PresetFolderSync.fileStem("..hidden") == "hidden")
        #expect(PresetFolderSync.fileStem("  ") == "Preset")
        #expect(PresetFolderSync.fileStem("a:b\nc") == "a-b-c")
        #expect(PresetFolderSync.fileName("Warm 3.json", fits: "Warm"))
        #expect(PresetFolderSync.fileName("warm.JSON", fits: "Warm"))
        #expect(!PresetFolderSync.fileName("Warmer.json", fits: "Warm"))
        #expect(!PresetFolderSync.fileName("Warm x.json", fits: "Warm"))
        #expect(PresetFolderSync.uniqueFileName(for: "Warm", taken: ["warm.json", "warm 2.json"]) == "Warm 3.json")
    }

    @Test func presetFileFormat() throws {
        let p = Self.preset("Warm")
        let file = PresetFile(preset: p, modified: Self.t0)
        #expect(try PresetFile.decode(file.encoded(), fallbackModified: .distantPast) == file)
        // A bare preset (EQPreset's own JSON) reads too.
        let bare = try JSONEncoder().encode(p)
        let read = try PresetFile.decode(bare, fallbackModified: Self.t0)
        #expect(read.preset == p && read.modified == Self.t0)
        // Other JSON does not.
        #expect(throws: (any Error).self) { try PresetFile.decode(Data(#"{"name":"x"}"#.utf8), fallbackModified: Self.t0) }
        #expect(throws: (any Error).self) { try PresetFile.decode(Data(#"{"format":"other","version":1,"modified":"2027-01-15T08:00:00Z","preset":{}}"#.utf8), fallbackModified: Self.t0) }
    }
}
