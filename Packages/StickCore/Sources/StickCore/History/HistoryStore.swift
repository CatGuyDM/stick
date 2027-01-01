import Foundation

/// One finished run, as the history keeps it.
public struct RunRecord: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    /// The host the block ran on.
    public let host: String
    /// The block, as pasted.
    public let block: String
    /// What the block printed, standard output and errors together.
    public let output: String
    /// The block's exit status, or `nil` when it ended without one.
    public let exitStatus: Int?
    /// When the run started.
    public let startedAt: Date
    /// When the run ended.
    public let endedAt: Date

    public init(
        id: UUID = UUID(),
        host: String,
        block: String,
        output: String,
        exitStatus: Int?,
        startedAt: Date,
        endedAt: Date
    ) {
        self.id = id
        self.host = host
        self.block = block
        self.output = output
        self.exitStatus = exitStatus
        self.startedAt = startedAt
        self.endedAt = endedAt
    }
}

/// Keeps recent runs on this phone: one JSON file per run, newest first.
///
/// On iOS each file is written with complete file protection, so it stays encrypted
/// while the phone is locked, and the folder is left out of device backups. Only the
/// newest `limit` runs are kept. An output longer than `maximumOutputSize` keeps its
/// end, where results and errors usually are.
public actor HistoryStore {
    /// How many runs the app keeps.
    public static let defaultLimit = 200
    /// The most output one saved run keeps, in bytes of UTF-8.
    public static let maximumOutputSize = 1_000_000

    /// The app's folder, in Application Support.
    public static var defaultFolder: URL {
        URL.applicationSupportDirectory.appending(path: "History")
    }

    private let folder: URL
    private let limit: Int

    /// - Parameters:
    ///   - folder: where the runs are saved. Tests pass a temporary folder.
    ///   - limit: how many runs to keep.
    public init(folder: URL = HistoryStore.defaultFolder, limit: Int = HistoryStore.defaultLimit) {
        self.folder = folder
        self.limit = limit
    }

    /// Saves a run, then deletes the oldest runs beyond the limit.
    public func save(_ record: RunRecord) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folderURL = folder
        try folderURL.setResourceValues(values)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(Self.capped(record))
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtection]
        #else
        let options: Data.WritingOptions = [.atomic]
        #endif
        try data.write(to: folder.appending(path: Self.fileName(for: record)), options: options)

        for old in try files().dropFirst(limit) {
            try FileManager.default.removeItem(at: old)
        }
    }

    /// Every saved run, newest first. A file that can't be read is left out.
    public func records() throws -> [RunRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try files().compactMap { url in
            guard let data = try? Data(contentsOf: url) else {
                return nil
            }
            return try? decoder.decode(RunRecord.self, from: data)
        }
    }

    /// Deletes one saved run.
    public func delete(id: UUID) throws {
        for url in try files() where url.lastPathComponent.hasSuffix("-\(id.uuidString).json") {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Deletes every saved run.
    public func deleteAll() throws {
        for url in try files() {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// The saved files, newest first. Each name starts with the run's end time, so the
    /// names sort by it.
    private func files() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else {
            return []
        }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// The file name for a run, such as `20261231T224105.123Z-<id>.json`: the end time in
    /// UTC, then the run's id.
    static func fileName(for record: RunRecord) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        return "\(formatter.string(from: record.endedAt))-\(record.id.uuidString).json"
    }

    /// `record` with its output cut to its last `maximumOutputSize` bytes, if it's longer.
    static func capped(_ record: RunRecord) -> RunRecord {
        let bytes = record.output.utf8
        guard bytes.count > maximumOutputSize else {
            return record
        }
        let kept = String(decoding: bytes.suffix(maximumOutputSize), as: UTF8.self)
        return RunRecord(
            id: record.id,
            host: record.host,
            block: record.block,
            output: "[Only the last 1 MB of the output was kept.]\n" + kept,
            exitStatus: record.exitStatus,
            startedAt: record.startedAt,
            endedAt: record.endedAt
        )
    }
}
