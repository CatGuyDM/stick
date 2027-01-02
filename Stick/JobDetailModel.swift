import Foundation
import Observation
import StickCore

/// A job picked on the Jobs screen, with what the list knew about it.
enum JobSummary: Hashable, Identifiable {
    /// A job in the queue, as squeue listed it.
    case queued(QueueJob)
    /// A job that finished, as sacct listed it.
    case finished(AccountingJob)

    var id: String {
        switch self {
        case .queued(let job): job.id
        case .finished(let job): job.id
        }
    }

    var name: String {
        switch self {
        case .queued(let job): job.name
        case .finished(let job): job.name
        }
    }

    var state: JobState {
        switch self {
        case .queued(let job): job.state
        case .finished(let job): job.state
        }
    }

    var partition: String {
        switch self {
        case .queued(let job): job.partition
        case .finished(let job): job.partition
        }
    }
}

/// One job's screen: Slurm's details, where the job's log is, and the end of that log.
///
/// Like the Jobs screen, it asks the cluster when it opens and then only when the user
/// taps Refresh.
@Observable
final class JobDetailModel {
    /// Which of the job's log files the screen shows.
    enum Stream: Hashable {
        /// Standard output: the job's log.
        case output
        /// Standard error, for a job that keeps it in a file of its own.
        case errors
    }

    /// Where a job's log files are.
    struct LogPaths: Hashable {
        /// Where standard output goes.
        let output: String
        /// Where standard error goes, when that is another file.
        let errors: String?
    }

    /// The job, as the list knew it.
    let job: JobSummary

    /// The job as scontrol described it last, or `nil` once Slurm has let it go.
    private(set) var detail: JobDetail?
    /// Why Slurm's details aren't shown, such as a job that ended a while ago, or `nil`.
    private(set) var detailNote: String?
    /// Where the job's log files are, from Slurm or from what Stick remembered.
    private(set) var paths: LogPaths?
    /// The end of the log on show, or `nil`.
    private(set) var tail: LogTail?
    /// Why no log is on show, or `nil`.
    private(set) var logProblem: String?
    /// Why Stick couldn't reach Slurm at all, such as no network, or `nil`.
    private(set) var problem: String?
    /// When Stick last read the job, or `nil` before it first did.
    private(set) var updatedAt: Date?
    /// Whether a read is under way.
    private(set) var isLoading = false
    /// Which log file is on show.
    var stream = Stream.output

    init(job: JobSummary) {
        self.job = job
    }

    /// The job's state: Slurm's latest word, or else the list's.
    var state: JobState {
        detail?.state ?? job.state
    }

    /// The log file on show: standard output, or standard error when the job keeps it
    /// apart and the user picked it.
    var shownPath: String? {
        guard let paths else { return nil }
        if stream == .errors, let errors = paths.errors {
            return errors
        }
        return paths.output
    }

    /// Reads the job's details from scontrol, then the end of its log. A job's log paths
    /// are remembered in `logs`, keyed by `host`; a job Slurm has let go gets the paths
    /// remembered for it, if any.
    func load(from source: any SlurmSource, logs: JobLogStore?, host: String) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let detail = try await source.detail(jobID: job.id)
            self.detail = detail
            detailNote = nil
            if let output = detail.standardOutput {
                let errors = detail.standardError == output ? nil : detail.standardError
                paths = LogPaths(output: output, errors: errors)
                try? await logs?.remember(jobID: job.id, host: host, standardOutput: output, standardError: errors)
            } else {
                paths = nil
            }
        } catch let error as SlurmError {
            detail = nil
            detailNote = error.message
            if let entry = await logs?.entry(jobID: job.id, host: host) {
                paths = LogPaths(output: entry.standardOutput, errors: entry.standardError)
            }
        } catch is CancellationError {
            return
        } catch {
            problem = JobsModel.message(for: error)
            return
        }
        problem = nil
        await loadLog(from: source)
        updatedAt = .now
    }

    /// Reads the end of the log on show again, as after picking the other log file.
    func loadLog(from source: any SlurmSource) async {
        guard let path = shownPath else {
            tail = nil
            if detail == nil {
                logProblem = "Slurm no longer reports where this job’s log is, and Stick didn’t read the job "
                    + "while it was in the queue. Look for the log in Files."
            } else {
                logProblem = "Slurm lists no log file for this job, as for an interactive session."
            }
            return
        }
        do {
            tail = try await source.logTail(path: path)
            logProblem = nil
        } catch SlurmError.logMissing {
            tail = nil
            logProblem = state.kind == .pending
                ? "The log isn’t there yet. Slurm creates it when the job starts: \(path)"
                : SlurmError.logMissing(path: path).message
        } catch let error as SlurmError {
            tail = nil
            logProblem = error.message
        } catch is CancellationError {
            return
        } catch {
            problem = JobsModel.message(for: error)
        }
    }

    /// The log ready to paste into a chat: a line naming the job, its state and the file,
    /// then the log's lines in a Markdown code block. `nil` while no log is on show.
    func report(at date: Date = .now, timeZone: TimeZone = .current) -> String? {
        guard let tail else { return nil }
        let extent = tail.isPartial ? "Last \(tail.lines.count) lines" : "All \(tail.lines.count) lines"
        let title = "Job \(job.id) (\(job.name)), \(state.displayName). \(extent) of \(tail.path)"
        return Self.report(title: title, text: tail.text, at: date, timeZone: timeZone)
    }

    /// `text` in a Markdown code block, after `title` and the time. The fence is longer
    /// than any run of backticks in the text, so none can close it early.
    static func report(title: String, text: String, at date: Date, timeZone: TimeZone) -> String {
        let longestBackticks = text.split(omittingEmptySubsequences: true) { $0 != "`" }.map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(3, longestBackticks + 1))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss xxx"
        let body = text.isEmpty || text.hasSuffix("\n") ? text : text + "\n"
        return "\(title), read \(formatter.string(from: date))\n\(fence)\n\(body)\(fence)\n"
    }

    /// A time as scontrol prints it, in the cluster's own time, such as
    /// `2026-12-27 15:26`: the seconds and the `T` dropped.
    static func clusterTime(_ text: String) -> String {
        let shown = text.replacingOccurrences(of: "T", with: " ")
        return shown.count == 19 ? String(shown.dropLast(3)) : shown
    }

    /// GPUs as Slurm asks for them, such as `gres/gpu:h200:1`, in plain words: `1 × h200`.
    static func gpuText(_ value: String) -> String {
        guard value.hasPrefix("gres/gpu"), !value.contains(",") else { return value }
        let parts = value.split(separator: ":")
        switch parts.count {
        case 3:
            return "\(parts[2]) × \(parts[1])"
        case 2:
            return String(parts[1])
        default:
            return value
        }
    }
}
