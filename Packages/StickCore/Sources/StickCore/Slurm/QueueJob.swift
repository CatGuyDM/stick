import Foundation

/// One of the user's jobs in Slurm's queue, from one line of squeue's output in
/// `Squeue.format`.
public struct QueueJob: Hashable, Sendable, Identifiable {
    /// The job's ID as squeue prints it: `42029223`, `42029223_4` for one task of a job
    /// array, `42029223_[1-10]` for array tasks still waiting, or `42029223+0` for one
    /// part of a heterogeneous job.
    public let id: String
    /// The job's name, in full.
    public let name: String
    /// The partition it runs in or waits for, such as `gpu`.
    public let partition: String
    /// Its state, such as `PENDING` or `RUNNING`.
    public let state: JobState
    /// How long it has run, as squeue prints it, such as `7:33:15`.
    public let timeUsed: String
    /// Its time limit, as squeue prints it, such as `8:00:00`.
    public let timeLimit: String
    /// How many nodes it has, or how many a waiting job needs at least.
    public let nodeCount: Int?
    /// Why a waiting job hasn't started, or `nil`.
    public let reason: JobReason?
    /// The nodes a running job has, such as `d4053` or `d[4053-4054]`, or `nil`.
    public let nodes: String?

    public init(
        id: String,
        name: String,
        partition: String,
        state: JobState,
        timeUsed: String,
        timeLimit: String,
        nodeCount: Int?,
        reason: JobReason?,
        nodes: String?
    ) {
        self.id = id
        self.name = name
        self.partition = partition
        self.state = state
        self.timeUsed = timeUsed
        self.timeLimit = timeLimit
        self.nodeCount = nodeCount
        self.reason = reason
        self.nodes = nodes
    }

    /// How much of its time limit a job has used, from 0 to 1, or `nil` when either time
    /// isn't a number of seconds, as for a job without a limit.
    public var fractionOfLimitUsed: Double? {
        guard let used = SlurmDuration(timeUsed)?.totalSeconds,
              let limit = SlurmDuration(timeLimit)?.totalSeconds,
              limit > 0
        else {
            return nil
        }
        return min(1, Double(used) / Double(limit))
    }
}

/// Slurm's squeue as Stick runs it: the fields it asks for, and how it reads them.
public enum Squeue {
    /// The fields Stick asks squeue for, separated by `|`, so that none is cut short or
    /// padded as in squeue's usual columns: the job's ID, name, partition, state, time
    /// used, time limit, node count, and then the reason it waits, in parentheses, or
    /// the nodes it runs on.
    public static let format = "%i|%j|%P|%T|%M|%l|%D|%R"

    /// The jobs in squeue's output, one per line, in squeue's order, which is the order a
    /// terminal shows them in. Lines without every field are skipped.
    public static func parse(_ output: String) -> [QueueJob] {
        output.split(whereSeparator: \.isNewline).compactMap { job(fromLine: $0) }
    }

    /// The job on one line, or `nil` when the line lacks a field. A job name may itself
    /// hold `|`: every field after it has a fixed meaning, so the name is what lies
    /// between the first field and the last six.
    static func job(fromLine line: Substring) -> QueueJob? {
        let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 8 else { return nil }
        let id = fields[0].trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { return nil }
        let rest = Array(fields.suffix(6))
        let name = fields[1..<(fields.count - 6)].joined(separator: "|")
        let last = rest[5].trimmingCharacters(in: .whitespaces)
        let isReason = last.hasPrefix("(") && last.hasSuffix(")")
        return QueueJob(
            id: id,
            name: name,
            partition: rest[0],
            state: JobState(rest[1]),
            timeUsed: rest[2],
            timeLimit: rest[3],
            nodeCount: Int(rest[4].trimmingCharacters(in: .whitespaces)),
            reason: isReason ? JobReason(last) : nil,
            nodes: isReason || last.isEmpty ? nil : last
        )
    }
}
