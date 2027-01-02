import Foundation

/// A job as `scontrol show job` describes it: every `Key=Value` pair in the order
/// scontrol printed it, with the ones Stick shows picked out.
public struct JobDetail: Hashable, Sendable {
    /// One `Key=Value` pair.
    public struct Field: Hashable, Sendable {
        public let key: String
        public let value: String

        public init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    /// Every pair, in scontrol's order.
    public let fields: [Field]

    public init(fields: [Field]) {
        self.fields = fields
    }

    /// The value for `key`, or `nil` when it is missing, empty or `(null)`.
    public subscript(key: String) -> String? {
        guard let value = fields.last(where: { $0.key == key })?.value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty || trimmed == "(null)" ? nil : value
    }

    /// The job's ID.
    public var id: String { self["JobId"] ?? "" }
    /// The job's name, in full.
    public var name: String { self["JobName"] ?? "" }
    /// Its state.
    public var state: JobState? { self["JobState"].map { JobState($0) } }
    /// Why it waits or ended as it did, or `nil` for `None`.
    public var reason: JobReason? { self["Reason"].flatMap { JobReason($0, underscoresForSpaces: true) } }
    /// The file its standard output goes to, with Slurm's `%` patterns filled in.
    public var standardOutput: String? { self["StdOut"] }
    /// The file its standard error goes to: the same as `standardOutput` unless the job
    /// asked for its own.
    public var standardError: String? { self["StdErr"] }
    /// The folder it runs in.
    public var workDirectory: String? { self["WorkDir"] }
    /// The script it runs.
    public var command: String? { self["Command"] }
    /// The nodes it runs on, or `nil` while it waits.
    public var nodes: String? { self["NodeList"] }
    /// Its partition.
    public var partition: String? { self["Partition"] }
    /// How long it has run, such as `07:33:15`.
    public var timeUsed: String? { self["RunTime"] }
    /// Its time limit, such as `08:00:00`.
    public var timeLimit: String? { self["TimeLimit"] }
    /// Its exit code, such as `0:0`.
    public var exitCode: ExitCode? { self["ExitCode"].flatMap { ExitCode($0) } }
    /// When it was submitted, in the cluster's time, such as `2026-12-27T15:26:24`.
    public var submitTime: String? { time("SubmitTime") }
    /// When it started, or is expected to, in the cluster's time.
    public var startTime: String? { time("StartTime") }
    /// When it ended, or will at its time limit, in the cluster's time.
    public var endTime: String? { time("EndTime") }
    /// The GPUs it asked for on each node, such as `gres/gpu:h200:1`, or `nil`.
    public var gpusPerNode: String? {
        guard let value = self["TresPerNode"], value.contains("gpu") else { return nil }
        return value
    }

    /// A time field, or `nil` for `Unknown`, `None` and `N/A`.
    private func time(_ key: String) -> String? {
        guard let value = self[key], !["Unknown", "None", "N/A"].contains(value) else { return nil }
        return value
    }
}

/// Slurm's `scontrol show job`, and how Stick reads it.
public enum Scontrol {
    /// The keys scontrol prints on a line of their own, whose values may hold spaces.
    static let wholeLineKeys = [
        "Command", "WorkDir", "StdErr", "StdIn", "StdOut", "Comment", "AdminComment", "SystemComment",
        "Extra", "Container", "ContainerID",
    ]

    /// The jobs in scontrol's output, in order: usually one, though a job array's waiting
    /// tasks can come as several. Each starts on a line of its own with `JobId=`, and
    /// the lines after it, indented, hold its other pairs.
    public static func parse(_ output: String) -> [JobDetail] {
        var details: [JobDetail] = []
        var current: [JobDetail.Field]?
        let lines = output.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        for line in lines {
            let text = line.drop(while: { $0 == " " || $0 == "\t" })
            if text.isEmpty {
                continue
            }
            if line.hasPrefix("JobId=") {
                if let current {
                    details.append(JobDetail(fields: current))
                }
                current = firstLineFields(String(line))
            } else {
                current?.append(contentsOf: fields(inLine: String(text)))
            }
        }
        if let current {
            details.append(JobDetail(fields: current))
        }
        return details
    }

    /// The first line's pairs: the job's ID and any array or heterogeneous-job IDs,
    /// then its name, which runs to the end of the line and may hold spaces.
    static func firstLineFields(_ line: String) -> [JobDetail.Field] {
        guard let name = line.range(of: " JobName=") else {
            return pairs(in: line)
        }
        return pairs(in: String(line[..<name.lowerBound]))
            + [JobDetail.Field(key: "JobName", value: String(line[name.upperBound...]))]
    }

    /// The pairs on one indented line, without its indent.
    static func fields(inLine line: String) -> [JobDetail.Field] {
        for key in wholeLineKeys where line.hasPrefix(key + "=") {
            return [JobDetail.Field(key: key, value: String(line.dropFirst(key.count + 1)))]
        }
        return pairs(in: line)
    }

    /// Space-separated `Key=Value` pairs, split at each pair's first `=`. A word without
    /// `=` belongs to the value before it, which had a space in it.
    static func pairs(in text: String) -> [JobDetail.Field] {
        var result: [JobDetail.Field] = []
        for word in text.split(separator: " ") {
            if let equals = word.firstIndex(of: "="), equals != word.startIndex {
                result.append(JobDetail.Field(
                    key: String(word[..<equals]),
                    value: String(word[word.index(after: equals)...])
                ))
            } else if let last = result.popLast() {
                result.append(JobDetail.Field(key: last.key, value: last.value + " " + word))
            }
        }
        return result
    }
}
