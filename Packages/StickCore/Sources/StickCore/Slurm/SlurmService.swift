import Foundation

/// Runs a script the way a pasted block runs: `ConnectionManager` on the cluster, or a
/// stand-in in tests.
public protocol BlockRunning: Sendable {
    /// Starts `block` and returns what it reports, ending with `.finished` or
    /// `.endedWithoutStatus`.
    func runBlock(_ block: String) async throws -> AsyncStream<RunEvent>
}

/// What the Jobs screens ask of Slurm. `SlurmService` asks the cluster; tests stand in.
public protocol SlurmSource: Sendable {
    /// The user's jobs in the queue, in squeue's order.
    func queue() async throws -> [QueueJob]
    /// The user's jobs of the last `days` days, the ones still in the queue included.
    func recentJobs(days: Int) async throws -> [AccountingJob]
    /// One job as scontrol describes it.
    func detail(jobID: String) async throws -> JobDetail
    /// The end of a log file.
    func logTail(path: String) async throws -> LogTail
}

/// Asks Slurm about the user's jobs, and reads the end of a job's log.
///
/// Each question runs as a script through the same wrapper as a pasted block, in a login
/// shell with empty input, so it sees the same commands as a terminal and reports its
/// exit status, which Citadel alone doesn't. Nothing runs unless a screen asks: Stick
/// never polls.
public struct SlurmService: SlurmSource {
    /// The most standard output Stick keeps from one command: 4 MB.
    static let outputLimit = 4_000_000
    /// The most error output Stick keeps from one command: 64 KB.
    static let errorLimit = 65_536

    private let runner: any BlockRunning

    /// - Parameter runner: the connection to the login host, where blocks run.
    public init(runner: any BlockRunning) {
        self.runner = runner
    }

    /// What a script printed and how it ended.
    struct ScriptResult: Sendable {
        var output: [UInt8] = []
        var errors: [UInt8] = []
        var exitStatus = 0

        /// The first line of error output that isn't blank, or `nil`.
        var firstErrorLine: String? {
            String(decoding: errors, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
        }

        /// The error output as text.
        var errorText: String {
            String(decoding: errors, as: UTF8.self)
        }
    }

    /// The user's jobs in the queue.
    ///
    /// - Throws: `SlurmError` when squeue fails; otherwise what connecting throws.
    public func queue() async throws -> [QueueJob] {
        let result = try await run(Squeue.command)
        try check(result, command: "squeue")
        return Squeue.parse(String(decoding: result.output, as: UTF8.self))
    }

    /// The user's jobs of the last `days` days, as sacct lists them.
    ///
    /// - Throws: `SlurmError` when sacct fails; otherwise what connecting throws.
    public func recentJobs(days: Int) async throws -> [AccountingJob] {
        let result = try await run(Sacct.command(days: days))
        try check(result, command: "sacct")
        return Sacct.parse(String(decoding: result.output, as: UTF8.self))
    }

    /// One job as scontrol describes it.
    ///
    /// - Throws: `SlurmError.jobGone` once Slurm has let the job go, as a few minutes after
    ///   it ends; other `SlurmError`s when scontrol fails; otherwise what connecting throws.
    public func detail(jobID: String) async throws -> JobDetail {
        let result = try await run(try Scontrol.command(jobID: jobID))
        if result.exitStatus != 0, result.errorText.localizedCaseInsensitiveContains("invalid job id") {
            throw SlurmError.jobGone(jobID: jobID)
        }
        try check(result, command: "scontrol")
        let details = Scontrol.parse(String(decoding: result.output, as: UTF8.self))
        guard let first = details.first else {
            throw SlurmError.jobGone(jobID: jobID)
        }
        return details.first { $0.id == jobID } ?? first
    }

    /// The end of a log file on the login host: its last 64 KiB, as at most 200 lines.
    ///
    /// - Throws: `SlurmError.logMissing` when no file is there, `SlurmError.logUnreadable`
    ///   when it can't be read; otherwise what connecting throws.
    public func logTail(path: String) async throws -> LogTail {
        let result = try await run(LogTail.command(path: path))
        if result.exitStatus != 0 {
            let text = result.errorText
            let detail = result.firstErrorLine ?? "exit status \(result.exitStatus)"
            if text.contains("No such file or directory") {
                throw SlurmError.logMissing(path: path)
            }
            if text.contains("Permission denied") || text.contains("Is a directory") {
                throw SlurmError.logUnreadable(path: path, detail: Self.shellMessage(detail))
            }
            try check(result, command: "tail")
        }
        guard let tail = LogTail.parse(result.output, path: path) else {
            throw SlurmError.unreadableOutput(command: "tail")
        }
        return tail
    }

    /// Runs a script and waits for it to end, keeping what it printed.
    ///
    /// - Throws: what `runBlock` throws; the connection's error when the connection
    ///   dropped before the script ended; `SlurmError.noStatus` when it ended without a
    ///   status; `CancellationError` when the waiting task was cancelled first.
    func run(_ script: String) async throws -> ScriptResult {
        let events = try await runner.runBlock(script)
        var result = ScriptResult()
        for await event in events {
            switch event {
            case .started:
                break
            case .output(let bytes):
                if result.output.count < Self.outputLimit {
                    result.output += bytes.prefix(Self.outputLimit - result.output.count)
                }
            case .errorOutput(let bytes):
                if result.errors.count < Self.errorLimit {
                    result.errors += bytes.prefix(Self.errorLimit - result.errors.count)
                }
            case .finished(let exitStatus):
                result.exitStatus = exitStatus
                return result
            case .endedWithoutStatus(let reason):
                if let reason {
                    throw reason
                }
                throw SlurmError.noStatus
            }
        }
        // The events stop early only when the task waiting for them is cancelled.
        try Task.checkCancellation()
        throw SlurmError.noStatus
    }

    /// Throws for a command that failed: `commandNotFound` for exit status 127, the
    /// shell's status for a missing command, and `failed` for any other non-zero status.
    private func check(_ result: ScriptResult, command: String) throws {
        guard result.exitStatus != 0 else { return }
        if result.exitStatus == 127 {
            throw SlurmError.commandNotFound(command)
        }
        throw SlurmError.failed(command: command, detail: result.firstErrorLine ?? "exit status \(result.exitStatus)")
    }

    /// The shell's message without the `bash: line 2: ` in front of it.
    private static func shellMessage(_ line: String) -> String {
        guard line.hasPrefix("bash: line ") || line.hasPrefix("bash: "),
              let colon = line.range(of: ": ", options: .backwards)
        else {
            return line
        }
        return String(line[colon.upperBound...])
    }
}
