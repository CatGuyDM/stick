import Foundation

/// A job's exit code as Slurm prints it: the exit status, a colon, and the number of the
/// signal that ended it, such as `0:0`, `1:0` or `0:9`.
public struct ExitCode: Hashable, Sendable {
    /// The exit status of the job's script.
    public let status: Int
    /// The signal that ended it, or 0.
    public let signal: Int

    /// Reads `status:signal`; `nil` for anything else.
    public init?(_ text: String) {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let status = Int(parts[0]), let signal = Int(parts[1]) else {
            return nil
        }
        self.status = status
        self.signal = signal
    }

    public init(status: Int, signal: Int) {
        self.status = status
        self.signal = signal
    }

    /// The exit code as Slurm prints it.
    public var text: String {
        "\(status):\(signal)"
    }
}

/// One of the user's recent jobs, from one line of sacct's output with the fields
/// `Sacct.fields`.
public struct AccountingJob: Hashable, Sendable, Identifiable {
    /// The job's ID, as in `QueueJob.id`.
    public let id: String
    /// The job's name, in full.
    public let name: String
    /// The partition it ran in.
    public let partition: String
    /// Its state, such as `COMPLETED` or `TIMEOUT`.
    public let state: JobState
    /// Who cancelled it, as the user ID sacct prints after `CANCELLED by`, or `nil`.
    public let cancelledBy: String?
    /// How long it ran, as sacct prints it, such as `00:50:59`.
    public let elapsed: String
    /// Its exit code, or `nil` when sacct printed none.
    public let exitCode: ExitCode?
    /// When it ended, or `nil` while it waits or runs.
    public let end: Date?

    public init(
        id: String,
        name: String,
        partition: String,
        state: JobState,
        cancelledBy: String?,
        elapsed: String,
        exitCode: ExitCode?,
        end: Date?
    ) {
        self.id = id
        self.name = name
        self.partition = partition
        self.state = state
        self.cancelledBy = cancelledBy
        self.elapsed = elapsed
        self.exitCode = exitCode
        self.end = end
    }
}

/// Slurm's sacct as Stick runs it: the fields it asks for, and how it reads them.
public enum Sacct {
    /// The fields Stick asks sacct for. Stick runs sacct with `-P`, which separates them
    /// with `|` and cuts none short, and with `SLURM_TIME_FORMAT=%s`, which prints `End`
    /// as Unix time, so the phone needn't know the cluster's time zone.
    public static let fields = "JobID,JobName,Partition,State,Elapsed,ExitCode,End"

    /// The jobs in sacct's output, one per line, in sacct's order. Lines without every
    /// field are skipped. An `End` in sacct's standard form, such as
    /// `2027-01-01T19:49:20`, is read in `timeZone`.
    public static func parse(_ output: String, timeZone: TimeZone = .current) -> [AccountingJob] {
        output.split(whereSeparator: \.isNewline).compactMap { job(fromLine: $0, timeZone: timeZone) }
    }

    /// The job on one line, or `nil` when the line lacks a field. As in squeue's output,
    /// a name may hold `|`, so the name is what lies between the first field and the last five.
    static func job(fromLine line: Substring, timeZone: TimeZone) -> AccountingJob? {
        let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 7 else { return nil }
        let id = fields[0].trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { return nil }
        let rest = Array(fields.suffix(5))
        let name = fields[1..<(fields.count - 5)].joined(separator: "|")
        var stateText = rest[1].trimmingCharacters(in: .whitespaces)
        var cancelledBy: String?
        if let by = stateText.range(of: " by ") {
            cancelledBy = String(stateText[by.upperBound...]).trimmingCharacters(in: .whitespaces)
            stateText = String(stateText[..<by.lowerBound])
        }
        return AccountingJob(
            id: id,
            name: name,
            partition: rest[0],
            state: JobState(stateText),
            cancelledBy: cancelledBy,
            elapsed: rest[2],
            exitCode: ExitCode(rest[3]),
            end: date(rest[4], timeZone: timeZone)
        )
    }

    /// A time from sacct: Unix time, or sacct's standard `2027-01-01T19:49:20` read in
    /// `timeZone`. `nil` for `Unknown`, `None` and anything else.
    static func date(_ text: String, timeZone: TimeZone) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, trimmed.allSatisfy({ ("0"..."9").contains($0) }), let seconds = Int(trimmed) {
            return Date(timeIntervalSince1970: TimeInterval(seconds))
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.date(from: trimmed)
    }
}
