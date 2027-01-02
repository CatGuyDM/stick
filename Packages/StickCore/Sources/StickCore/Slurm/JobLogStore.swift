import Foundation

/// Remembers where the logs of jobs Stick has looked at are, on this phone.
///
/// Slurm 23.11 reports a job's log files only while it is in the queue, or for a few
/// minutes after it ends, and its sacct can't report them at all. So whenever Stick reads
/// a job's details, it keeps the log paths here, and can still show that job's log once
/// it has finished.
///
/// On iOS the file is written with complete file protection, so it stays encrypted while
/// the phone is locked, and its folder is left out of device backups. Only the newest
/// `limit` jobs are kept.
public actor JobLogStore {
    /// One job's log files.
    public struct Entry: Codable, Hashable, Sendable {
        /// Where the job's standard output goes.
        public let standardOutput: String
        /// Where its standard error goes, when that is another file.
        public let standardError: String?
        /// When Stick saw these paths.
        public let savedAt: Date

        public init(standardOutput: String, standardError: String?, savedAt: Date) {
            self.standardOutput = standardOutput
            self.standardError = standardError
            self.savedAt = savedAt
        }
    }

    /// How many jobs the app remembers.
    public static let defaultLimit = 500

    /// The app's file, in Application Support.
    public static var defaultFile: URL {
        URL.applicationSupportDirectory.appending(path: "Jobs").appending(path: "logs.json")
    }

    private let file: URL
    private let limit: Int
    private var entries: [String: Entry]?

    /// - Parameters:
    ///   - file: where the paths are saved. Tests pass a temporary file.
    ///   - limit: how many jobs to remember.
    public init(file: URL = JobLogStore.defaultFile, limit: Int = JobLogStore.defaultLimit) {
        self.file = file
        self.limit = limit
    }

    /// Remembers a job's log files, in place of any remembered before, then forgets the
    /// oldest jobs beyond the limit.
    ///
    /// - Parameters:
    ///   - jobID: the job's ID as squeue or sacct printed it.
    ///   - host: the login host the job belongs to, since job IDs repeat across clusters.
    public func remember(
        jobID: String,
        host: String,
        standardOutput: String,
        standardError: String?,
        at date: Date = .now
    ) throws {
        var all = loaded()
        let key = Self.key(jobID: jobID, host: host)
        let error = standardError == standardOutput ? nil : standardError
        if let old = all[key], old.standardOutput == standardOutput, old.standardError == error {
            return
        }
        all[key] = Entry(standardOutput: standardOutput, standardError: error, savedAt: date)
        if all.count > limit {
            let oldest = all.sorted { $0.value.savedAt > $1.value.savedAt }.dropFirst(limit).map(\.key)
            for old in oldest {
                all.removeValue(forKey: old)
            }
        }
        entries = all
        try save(all)
    }

    /// The log files remembered for a job, or `nil`.
    public func entry(jobID: String, host: String) -> Entry? {
        loaded()[Self.key(jobID: jobID, host: host)]
    }

    /// Forgets every job.
    public func forgetAll() throws {
        entries = [:]
        if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// One job's key: the host, as host keys are kept, and the job's ID.
    static func key(jobID: String, host: String) -> String {
        HostKeyStore.normalized(host) + " " + jobID
    }

    /// The remembered jobs, read from the file the first time. A file that can't be read
    /// counts as empty.
    private func loaded() -> [String: Entry] {
        if let entries {
            return entries
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let read = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([String: Entry].self, from: $0) } ?? [:]
        entries = read
        return read
    }

    private func save(_ all: [String: Entry]) throws {
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(all)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtection]
        #else
        let options: Data.WritingOptions = [.atomic]
        #endif
        try data.write(to: file, options: options)
    }
}
