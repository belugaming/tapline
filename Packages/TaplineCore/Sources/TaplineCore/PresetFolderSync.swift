import Foundation

// "Keep presets in a folder": each user preset is a JSON file in a folder the user picks, such
// as iCloud Drive or Dropbox, so several Macs share them. This is the merge, without any file
// access: the app lists the folder, calls `PresetFolderSync.plan`, then writes, removes and
// applies what the plan says.

/// One preset file: the preset and when it was last changed, on whichever Mac.
public struct PresetFile: Codable, Equatable, Sendable {
    public static let fileExtension = "json"
    public static let format = "tapline-preset"

    public var format: String = PresetFile.format
    public var version: Int = 1
    public var modified: Date
    public var preset: EQPreset

    public init(preset: EQPreset, modified: Date) {
        self.preset = preset
        self.modified = modified
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// Also reads a bare preset (as `EQPreset` encodes), dated `fallbackModified`.
    public static func decode(_ data: Data, fallbackModified: Date) throws -> PresetFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let file = try? decoder.decode(PresetFile.self, from: data) {
            guard file.format == format else { throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "not a Tapline preset")) }
            return file
        }
        var preset = try decoder.decode(EQPreset.self, from: data)
        preset.isBuiltIn = false
        return PresetFile(preset: preset, modified: fallbackModified)
    }
}

/// A preset file read from the folder.
public struct RemotePreset: Equatable, Sendable {
    public var fileName: String
    public var file: PresetFile

    public init(fileName: String, file: PresetFile) {
        self.fileName = fileName
        self.file = file
    }

    public init(fileName: String, preset: EQPreset, modified: Date) {
        self.init(fileName: fileName, file: PresetFile(preset: preset, modified: modified))
    }
}

/// What the last sync left on both sides, kept between syncs (in the app's preferences).
public struct PresetSyncState: Codable, Equatable, Sendable {
    /// Each synced preset as both sides had it after the last sync: a side whose preset still
    /// equals it has not changed it since.
    public var base: [UUID: EQPreset] = [:]
    /// When this Mac last changed each preset.
    public var localModified: [UUID: Date] = [:]

    public init(base: [UUID: EQPreset] = [:], localModified: [UUID: Date] = [:]) {
        self.base = base
        self.localModified = localModified
    }
}

public struct PresetSyncPlan: Equatable, Sendable {
    public struct Write: Equatable, Sendable {
        public var fileName: String
        public var file: PresetFile
    }

    /// The user presets after the sync, to keep locally.
    public var local: [EQPreset]
    /// Files to (over)write, before any of `removals`.
    public var writes: [Write]
    /// Files to remove (move to the Trash), only after every write succeeded.
    public var removals: [String]
    /// Names of the "(conflict)" copies made.
    public var conflicts: [String]
    /// The state to keep once the writes succeeded.
    public var state: PresetSyncState

    public var changesLocal: Bool = false
    public var isEmpty: Bool { writes.isEmpty && removals.isEmpty && !changesLocal }
}

public enum PresetFolderSync {
    /// Merges the local user presets with the folder's.
    ///
    /// A preset changed on one side only takes that side's version. Changed on both sides, the
    /// one changed last wins and the other is kept as a "(conflict)" copy: nothing is lost.
    /// A preset removed on one side is removed on the other, unless the other side changed it
    /// since; then it is kept. `remoteIncomplete` (files not downloaded yet, or unreadable)
    /// means a preset missing from `remote` may just not be readable yet: nothing is removed
    /// locally then. An empty folder never removes local presets either (an unmounted or
    /// emptied folder is restored from this Mac instead).
    public static func plan(
        local: [EQPreset],
        remote: [RemotePreset],
        state: PresetSyncState,
        remoteIncomplete: Bool = false,
        now: Date = Date(),
        conflictName: (String) -> String = { "\($0) (conflict)" },
        newID: () -> UUID = { UUID() }
    ) -> PresetSyncPlan {
        let local = local.filter { !$0.isBuiltIn }
        var result: [EQPreset] = []
        var writes: [PresetSyncPlan.Write] = []
        var removals: [String] = []
        var conflicts: [String] = []
        var base: [UUID: EQPreset] = [:]
        var localModified: [UUID: Date] = [:]
        var changesLocal = false
        let protectLocal = remoteIncomplete || (remote.isEmpty && !state.base.isEmpty)

        // Two files with one preset id (a copy made in the Finder, iCloud's "Name 2"): the newest
        // is the preset, the others become conflict copies.
        var remoteByID: [UUID: RemotePreset] = [:]
        var extraCopies: [RemotePreset] = []
        for r in remote.sorted(by: { ($0.file.modified, $0.fileName) > ($1.file.modified, $1.fileName) }) {
            if remoteByID[r.file.preset.id] == nil { remoteByID[r.file.preset.id] = r } else { extraCopies.append(r) }
        }

        // File names: kept while they still fit the preset's name, unique otherwise.
        var taken = Set(remote.map { $0.fileName.lowercased() })
        func write(_ preset: EQPreset, modified: Date, replacing existing: String?) {
            var name = existing
            if let existing, !fileName(existing, fits: preset.name) {
                name = nil
            }
            if name == nil {
                name = uniqueFileName(for: preset.name, taken: taken)
                taken.insert(name!.lowercased())
                if let existing { removals.append(existing) }
            }
            writes.append(.init(fileName: name!, file: PresetFile(preset: preset, modified: modified)))
        }
        func keep(_ preset: EQPreset, modified: Date?) {
            result.append(preset)
            base[preset.id] = preset
            if let modified { localModified[preset.id] = modified }
        }
        func conflictCopy(of preset: EQPreset, modified: Date) -> EQPreset {
            var copy = preset
            copy.id = newID()
            copy.name = conflictName(preset.name)
            conflicts.append(copy.name)
            write(copy, modified: modified, replacing: nil)
            changesLocal = true
            return copy
        }

        let localIDs = Set(local.map(\.id))
        // Presets new on both sides with the same name and curve (the same preset made or
        // imported on each Mac before syncing): one copy, the folder's.
        var adopted: [UUID: RemotePreset] = [:]
        for l in local where state.base[l.id] == nil && remoteByID[l.id] == nil {
            if let twin = remoteByID.values.first(where: { r in
                state.base[r.file.preset.id] == nil && !localIDs.contains(r.file.preset.id)
                    && adopted.values.allSatisfy { $0.file.preset.id != r.file.preset.id }
                    && r.file.preset.name == l.name && r.file.preset.hasSameCurve(as: l) && r.file.preset.effects == l.effects
            }) {
                adopted[l.id] = twin
            }
        }

        for l in local {
            let localStamp = state.localModified[l.id]
            if let twin = adopted[l.id] {
                keep(twin.file.preset, modified: twin.file.modified)
                changesLocal = true
                continue
            }
            let previous = state.base[l.id]
            let localChanged = previous != l
            guard let r = remoteByID[l.id] else {
                if previous == nil || localChanged {
                    // New here, or changed here since it was removed there: keep it, write it.
                    keep(l, modified: localStamp)
                    write(l, modified: localStamp ?? now, replacing: nil)
                } else if remoteIncomplete {
                    // Perhaps in a file not downloaded or not readable yet: wait.
                    keep(l, modified: localStamp)
                } else if protectLocal {
                    // The folder is empty: restore it from this Mac rather than lose the presets.
                    keep(l, modified: localStamp)
                    write(l, modified: localStamp ?? now, replacing: nil)
                } else {
                    changesLocal = true // removed on the other Mac
                }
                continue
            }
            let remotePreset = r.file.preset
            if remotePreset == l {
                keep(l, modified: localStamp)
                if !fileName(r.fileName, fits: l.name) { write(l, modified: r.file.modified, replacing: r.fileName) }
                continue
            }
            let remoteChanged = previous != remotePreset
            if !localChanged {
                keep(remotePreset, modified: r.file.modified)
                changesLocal = true
            } else if !remoteChanged {
                keep(l, modified: localStamp)
                write(l, modified: localStamp ?? now, replacing: r.fileName)
            } else {
                // Changed on both Macs: the last change wins, the other is kept as a copy.
                let localDate = localStamp ?? .distantPast
                if localDate > r.file.modified {
                    keep(l, modified: localStamp)
                    write(l, modified: localDate, replacing: r.fileName)
                    keep(conflictCopy(of: remotePreset, modified: r.file.modified), modified: r.file.modified)
                } else {
                    keep(remotePreset, modified: r.file.modified)
                    changesLocal = true
                    keep(conflictCopy(of: l, modified: localDate == .distantPast ? now : localDate), modified: localStamp ?? now)
                }
            }
        }

        let adoptedRemote = Set(adopted.values.map(\.file.preset.id))
        for r in remoteByID.values.sorted(by: { $0.file.preset.name.localizedStandardCompare($1.file.preset.name) == .orderedAscending }) {
            let id = r.file.preset.id
            guard !localIDs.contains(id), !adoptedRemote.contains(id) else { continue }
            if let previous = state.base[id], previous == r.file.preset {
                removals.append(r.fileName) // removed on this Mac
            } else {
                // New on the other Mac, or changed there since it was removed here.
                keep(r.file.preset, modified: r.file.modified)
                changesLocal = true
            }
        }

        for extra in extraCopies {
            keep(conflictCopy(of: extra.file.preset, modified: extra.file.modified), modified: extra.file.modified)
            removals.append(extra.fileName)
        }

        // A file both written and removed (renamed back and forth) stays.
        let written = Set(writes.map { $0.fileName.lowercased() })
        removals = removals.filter { !written.contains($0.lowercased()) }
        return PresetSyncPlan(local: result, writes: writes, removals: removals, conflicts: conflicts,
                              state: PresetSyncState(base: base, localModified: localModified), changesLocal: changesLocal || result != local)
    }

    /// "Warm.json", "Warm 2.json"…: the preset's name, made safe for any file system.
    public static func uniqueFileName(for presetName: String, taken: Set<String>) -> String {
        let stem = fileStem(presetName)
        var candidate = "\(stem).\(PresetFile.fileExtension)"
        var n = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(stem) \(n).\(PresetFile.fileExtension)"
            n += 1
        }
        return candidate
    }

    /// Whether `fileName` is the name `uniqueFileName` gives `presetName`, numbered or not.
    static func fileName(_ fileName: String, fits presetName: String) -> Bool {
        let ext = ".\(PresetFile.fileExtension)"
        guard fileName.lowercased().hasSuffix(ext) else { return false }
        let name = String(fileName.dropLast(ext.count))
        let stem = fileStem(presetName)
        if name.caseInsensitiveCompare(stem) == .orderedSame { return true }
        guard name.count > stem.count + 1, name.lowercased().hasPrefix(stem.lowercased() + " ") else { return false }
        return Int(name.dropFirst(stem.count + 1)) != nil
    }

    static func fileStem(_ presetName: String) -> String {
        let unsafe = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var stem = String(String.UnicodeScalarView(presetName.unicodeScalars.map { unsafe.contains($0) ? "-" : $0 }))
        stem = stem.trimmingCharacters(in: .whitespaces)
        while stem.hasPrefix(".") { stem.removeFirst() }
        if stem.count > 100 { stem = String(stem.prefix(100)).trimmingCharacters(in: .whitespaces) }
        return stem.isEmpty ? "Preset" : stem
    }
}
