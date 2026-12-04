import Foundation
import Observation
import OSLog
import TaplineCore

/// A FIR filter imported for the convolution filter (Effects).
struct ConvolutionFilterInfo: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    /// One response for both channels, or one for each.
    var isStereo: Bool
    var sampleRate: Double
    /// Samples at `sampleRate`.
    var length: Int
    /// Samples before the filter's main peak: the delay it adds by itself.
    var delay: Int
    /// Its highest gain at any frequency, dB.
    var peakGainDB: Double

    var duration: Double { sampleRate > 0 ? Double(length) / sampleRate : 0 }
    var delaySeconds: Double { sampleRate > 0 ? Double(delay) / sampleRate : 0 }
}

/// The imported filters. They are stored as mono or stereo float WAV files in Application
/// Support, with their names in the user defaults.
@MainActor
@Observable
final class ConvolutionLibrary {
    private static let indexKey = "convolutionFilters"

    private(set) var filters: [ConvolutionFilterInfo] = []

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var loaded: [String: ConvolutionFilter] = [:]
    @ObservationIgnored private var lastPrepared: (key: String, filter: ConvolutionFilter)?
    @ObservationIgnored private let log = Logger(subsystem: "io.github.belugaming.Tapline", category: "convolution")

    init() {
        if let data = defaults.data(forKey: DebugSnapshot.key(Self.indexKey)),
           let saved = try? JSONDecoder().decode([ConvolutionFilterInfo].self, from: data) {
            filters = saved
        }
    }

    /// The filter an id from the settings stands for; nil for none or one that was removed.
    func resolve(_ id: String) -> ConvolutionFilterInfo? {
        filters.first { $0.id == id }
    }

    /// Identifies a filter prepared for one sample rate.
    static func key(_ id: String, sampleRate: Double) -> String { "\(id)@\(sampleRate)" }

    /// The filter resampled to `sampleRate`.
    func prepared(_ info: ConvolutionFilterInfo, sampleRate: Double) throws -> (filter: ConvolutionFilter, key: String) {
        let key = Self.key(info.id, sampleRate: sampleRate)
        if let lastPrepared, lastPrepared.key == key { return (lastPrepared.filter, key) }
        let filter = try load(info).prepared(sampleRate: sampleRate)
        lastPrepared = (key, filter)
        log.info("prepared \(info.name, privacy: .public): \(filter.length) taps at \(Int(sampleRate)) Hz")
        return (filter, key)
    }

    private func load(_ info: ConvolutionFilterInfo) throws -> ConvolutionFilter {
        if let filter = loaded[info.id] { return filter }
        let url = Self.directory.appendingPathComponent("\(info.id).wav")
        let filter = try ConvolutionFilter(wav: WAVFile.parse(Data(contentsOf: url))).trimmed()
        loaded[info.id] = filter
        return filter
    }

    /// Reads one mono or stereo file, or two mono files (the left channel's and the right
    /// one's, in the order of their names: "… L" before "… R"), and adds them as a new filter.
    func importFiles(_ urls: [URL]) throws -> ConvolutionFilterInfo {
        let sorted = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let files = try sorted.map { try WAVFile.parse(Data(contentsOf: $0)) }
        let filter = try ConvolutionFilter(wavFiles: files).trimmed()
        let id = UUID().uuidString
        let info = ConvolutionFilterInfo(id: id, name: Self.name(for: sorted), isStereo: filter.isStereo, sampleRate: filter.sampleRate,
                                         length: filter.length, delay: filter.delay, peakGainDB: filter.peakGainDB)
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        try filter.wav.encoded().write(to: Self.directory.appendingPathComponent("\(id).wav"), options: .atomic)
        loaded[id] = filter
        filters.append(info)
        saveIndex()
        return info
    }

    func remove(_ id: String) {
        guard let i = filters.firstIndex(where: { $0.id == id }) else { return }
        filters.remove(at: i)
        loaded[id] = nil
        if lastPrepared?.key.hasPrefix(id + "@") == true { lastPrepared = nil }
        try? FileManager.default.removeItem(at: Self.directory.appendingPathComponent("\(id).wav"))
        saveIndex()
    }

    private func saveIndex() {
        guard !DebugSnapshot.isActive, let data = try? JSONEncoder().encode(filters) else { return }
        defaults.set(data, forKey: Self.indexKey)
    }

    private static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Tapline/Convolution Filters", isDirectory: true)
    }

    /// The file name, or for two files their common start ("Room L" + "Room R" → "Room").
    private static func name(for urls: [URL]) -> String {
        let names = urls.map { $0.deletingPathExtension().lastPathComponent }
        guard names.count == 2 else { return names.first ?? String(localized: "Imported filter") }
        let common = String(zip(names[0], names[1]).prefix(while: { $0.0 == $0.1 }).map { $0.0 })
            .trimmingCharacters(in: CharacterSet(charactersIn: " -_.(").union(.whitespaces))
        return common.count >= 3 ? common : names[0]
    }

    /// What went wrong with an import, for the user.
    static func message(for error: Error) -> String {
        switch error {
        case ConvolutionFilter.ImportError.unsupportedChannelCount(let n):
            return String(localized: "That file has \(n) channels. Tapline reads a mono filter (played on both channels), a stereo filter (left and right), or two mono files (left, then right).")
        case ConvolutionFilter.ImportError.silent:
            return String(localized: "That filter is silent, on one channel at least.")
        case ConvolutionFilter.ImportError.sampleRateMismatch:
            return String(localized: "The two files have different sample rates.")
        case ConvolutionFilter.ImportError.wrongFileCount:
            return String(localized: "Choose one file, or two mono files (left and right).")
        case is WAVFile.ParseError:
            return String(localized: "That is not a WAV file Tapline can read (PCM or 32/64-bit float).")
        default:
            return error.localizedDescription
        }
    }
}
