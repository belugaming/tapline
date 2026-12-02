import AppKit
import CoreServices
import Foundation
import Observation
import OSLog
import TaplineCore

/// "Keep presets in a folder": the user presets, one JSON file each, in iCloud Drive or any
/// folder (Dropbox…), kept in sync with this Mac's presets both ways. The merge is
/// `PresetFolderSync` (TaplineCore); this does the file work and watches the folder.
///
/// The presets in the app's preferences stay the working copy (the Audio Unit reads them there);
/// the folder is synced with them whenever either side changes.
@MainActor
@Observable
final class PresetFolder {
    enum Status: Equatable {
        case off
        case syncing
        case synced(count: Int)
        /// Files iCloud has not downloaded yet (or that this version can't read).
        case waiting(files: Int)
        case failed(String)
    }

    private(set) var isEnabled: Bool
    private(set) var folder: URL
    private(set) var status: Status = .off
    /// The "(conflict)" copies the last syncs made, newest last.
    private(set) var conflicts: [String] = []

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var state: PresetSyncState
    @ObservationIgnored private var lastSeen: [UUID: EQPreset] = [:]
    @ObservationIgnored private var stream: FSEventStreamRef?
    @ObservationIgnored private var scheduled: DispatchWorkItem?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var runAgain = false
    @ObservationIgnored private let log = Logger(subsystem: "io.github.belugaming.Tapline", category: "preset-folder")

    private enum Keys {
        static let enabled = "presetFolderEnabled"
        static let path = "presetFolderPath"
        static let state = "presetFolderState"
    }

    /// iCloud Drive's own folder: on a Mac signed in to iCloud with iCloud Drive on.
    static var iCloudDrive: URL? {
        let url = URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue ? url : nil
    }

    /// iCloud Drive/Tapline, when iCloud Drive is on.
    static var defaultFolder: URL? { iCloudDrive?.appending(path: "Tapline", directoryHint: .isDirectory) }

    init() {
        isEnabled = defaults.bool(forKey: Keys.enabled)
        folder = defaults.string(forKey: Keys.path).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.defaultFolder
            ?? URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Documents/Tapline Presets", directoryHint: .isDirectory)
        state = defaults.data(forKey: Keys.state).flatMap { try? JSONDecoder().decode(PresetSyncState.self, from: $0) } ?? PresetSyncState()
    }

    /// Starts syncing if it is on (AppModel, once its presets are loaded).
    func attach(to model: AppModel) {
        self.model = model
        lastSeen = Dictionary(model.userPresets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if isEnabled { start() }
    }

    /// "iCloud Drive › Tapline" or "~/Dropbox/Presets".
    var folderDisplayName: String {
        let path = folder.standardizedFileURL.path
        if let cloud = Self.iCloudDrive?.standardizedFileURL.path, path.hasPrefix(cloud) {
            let rest = path.dropFirst(cloud.count).split(separator: "/")
            return ([String(localized: "iCloud Drive")] + rest.map(String.init)).joined(separator: " › ")
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: - Settings

    /// Turns syncing on with `folder`, or the current folder: this Mac's presets are copied
    /// into it (the local ones stay), and the folder's presets are added here.
    func enable(folder newFolder: URL? = nil) {
        if let newFolder, newFolder.standardizedFileURL != folder.standardizedFileURL {
            folder = newFolder
            // Another folder: start over, nothing in it was synced from here.
            state = PresetSyncState()
            defaults.set(folder.path, forKey: Keys.path)
        }
        isEnabled = true
        defaults.set(true, forKey: Keys.enabled)
        if let presets = model?.userPresets { lastSeen = Dictionary(presets.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
        start()
    }

    /// Stops syncing. The presets stay on this Mac and the files in the folder.
    func disable(forget: Bool = false) {
        isEnabled = false
        defaults.set(false, forKey: Keys.enabled)
        stopWatching()
        scheduled?.cancel()
        status = .off
        if forget {
            state = PresetSyncState()
            defaults.removeObject(forKey: Keys.state)
            conflicts = []
        }
    }

    // MARK: - Changes

    /// AppModel's presets changed: note what changed when (the merge's "last change wins"), then sync.
    func localPresetsChanged(_ presets: [EQPreset]) {
        guard isEnabled, model != nil else { return }
        let now = Date()
        var changed = false
        var seen: [UUID: EQPreset] = [:]
        for p in presets where !p.isBuiltIn {
            seen[p.id] = p
            if lastSeen[p.id] != p {
                state.localModified[p.id] = now
                changed = true
            }
        }
        if Set(seen.keys) != Set(lastSeen.keys) { changed = true }
        lastSeen = seen
        guard changed else { return }
        saveState()
        scheduleSync(after: 1)
    }

    func syncNow() { scheduleSync(after: 0) }

    private func start() {
        startWatching()
        scheduleSync(after: 0)
    }

    private func scheduleSync(after delay: TimeInterval) {
        guard isEnabled else { return }
        scheduled?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.runSync() }
        }
        scheduled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func runSync() {
        guard isEnabled, let model else { return }
        guard !running else { runAgain = true; return }
        running = true
        if case .synced = status {} else { status = .syncing }
        let local = model.userPresets
        let state = self.state
        let folder = self.folder
        let conflictFormat = String(localized: "%@ (conflict)")
        Task.detached(priority: .utility) {
            let outcome = Self.sync(folder: folder, local: local, state: state, conflictFormat: conflictFormat)
            await MainActor.run { self.finish(outcome, local: local) }
        }
    }

    private func finish(_ outcome: SyncOutcome, local: [EQPreset]) {
        running = false
        guard isEnabled, let model else { return }
        switch outcome {
        case .failed(let message):
            log.error("preset folder sync failed: \(message, privacy: .public)")
            status = .failed(message)
        case .done(let plan, let pending):
            if model.userPresets != local {
                // Edited meanwhile: keep the edit and the state from before this pass. The next
                // pass merges again with the folder as this one left it, which loses nothing.
                runAgain = true
            } else {
                if plan.changesLocal {
                    lastSeen = Dictionary(plan.local.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                    model.replaceUserPresets(plan.local)
                }
                state = plan.state
                saveState()
            }
            conflicts = Array((conflicts + plan.conflicts).suffix(10))
            if !plan.isEmpty {
                log.info("preset folder: wrote \(plan.writes.count), removed \(plan.removals.count), conflicts \(plan.conflicts.count)")
            }
            status = pending > 0 ? .waiting(files: pending) : .synced(count: plan.local.count)
            // iCloud downloads files in the background; look again once it may have.
            if pending > 0 { scheduleSync(after: 5) }
        }
        if runAgain {
            runAgain = false
            scheduleSync(after: 0.2)
        }
    }

    private func saveState() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Keys.state)
    }

    // MARK: - Files (off the main thread)

    enum SyncOutcome: Sendable {
        case done(PresetSyncPlan, pending: Int)
        case failed(String)
    }

    private nonisolated static func sync(folder: URL, local: [EQPreset], state: PresetSyncState, conflictFormat: String) -> SyncOutcome {
        let fm = FileManager.default
        do {
            if !fm.fileExists(atPath: folder.path) {
                // Create iCloud Drive/Tapline or a missing last folder, never a whole missing path
                // (a Dropbox folder of a Dropbox that is gone, an unmounted disk).
                guard fm.fileExists(atPath: folder.deletingLastPathComponent().path) else {
                    return .failed(String(format: String(localized: "The folder %@ is not available."), folder.path))
                }
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            }
            let scan = try scanFolder(folder)
            let plan = PresetFolderSync.plan(local: local, remote: scan.presets, state: state, remoteIncomplete: scan.pending > 0,
                                             conflictName: { String(format: conflictFormat, $0) })
            for write in plan.writes {
                try coordinatedWrite(write.file.encoded(), to: folder.appending(path: write.fileName, directoryHint: .notDirectory))
            }
            for name in plan.removals {
                coordinatedRemove(folder.appending(path: name, directoryHint: .notDirectory))
            }
            return .done(plan, pending: scan.pending)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private struct Scan {
        var presets: [RemotePreset] = []
        /// Not downloaded yet, or not readable by this version: never taken as deleted.
        var pending = 0
    }

    private nonisolated static func scanFolder(_ folder: URL) throws -> Scan {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .contentModificationDateKey, .isRegularFileKey]
        var scan = Scan()
        for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: []) {
            let name = url.lastPathComponent
            // Older iCloud Drive: ".Warm.json.icloud" stands for Warm.json until it is downloaded.
            if name.hasPrefix("."), name.hasSuffix(".icloud") {
                let real = String(name.dropFirst().dropLast(".icloud".count))
                if real.lowercased().hasSuffix("." + PresetFile.fileExtension) {
                    try? fm.startDownloadingUbiquitousItem(at: folder.appending(path: real, directoryHint: .notDirectory))
                    scan.pending += 1
                }
                continue
            }
            guard !name.hasPrefix("."), url.pathExtension.lowercased() == PresetFile.fileExtension else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile != false else { continue }
            // iCloud keeps evicted files under their own name, without their data: ask for it
            // and look again later rather than wait here.
            if values?.isUbiquitousItem == true, let downloading = values?.ubiquitousItemDownloadingStatus, downloading != .current {
                try? fm.startDownloadingUbiquitousItem(at: url)
                scan.pending += 1
                continue
            }
            do {
                let data = try coordinatedRead(url)
                let file = try PresetFile.decode(data, fallbackModified: values?.contentModificationDate ?? .distantPast)
                scan.presets.append(RemotePreset(fileName: name, file: file))
            } catch {
                scan.pending += 1
            }
        }
        return scan
    }

    private nonisolated static func coordinatedRead(_ url: URL) throws -> Data {
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { url in
            result = Result { try Data(contentsOf: url) }
        }
        if let coordinationError { throw coordinationError }
        return try result.get()
    }

    private nonisolated static func coordinatedWrite(_ data: Data, to url: URL) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error> = .success(())
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            result = Result { try data.write(to: url, options: .atomic) }
        }
        if let coordinationError { throw coordinationError }
        try result.get()
    }

    /// To the Trash (iCloud Drive's own, in iCloud Drive), so a removal can be undone by hand.
    private nonisolated static func coordinatedRemove(_ url: URL) {
        var coordinationError: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: .forDeleting, error: &coordinationError) { url in
            if (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) == nil {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    // MARK: - Watching the folder

    /// FSEvents on the folder: files that iCloud or Dropbox brought from another Mac, and edits
    /// in the Finder.
    private func startWatching() {
        stopWatching()
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            let folder = Unmanaged<PresetFolder>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { folder.scheduleSync(after: 0.5) }
        }
        let paths = [folder.path] as CFArray
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags) else {
            log.error("could not watch \(self.folder.path, privacy: .public)")
            return
        }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    private func stopWatching() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}
