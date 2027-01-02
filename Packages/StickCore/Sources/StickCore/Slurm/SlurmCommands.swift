import Foundation

extension Squeue {
    /// The command that lists the user's jobs: squeue in `format`, without a header.
    public static let command = "squeue -u \"$USER\" -h -o '\(format)'"
}

extension Sacct {
    /// The command that lists the user's jobs of the last `days` days, the ones still in
    /// the queue included: sacct with `fields`, one line per job, without a header.
    public static func command(days: Int) -> String {
        "SLURM_TIME_FORMAT=%s sacct -u \"$USER\" -X -n -P -S now-\(max(1, days))days -o \(fields)"
    }
}

extension Scontrol {
    /// The command that describes one job.
    ///
    /// - Parameter jobID: an ID as squeue or sacct printed it. For array tasks still
    ///   waiting, such as `42029223_[1-10]`, scontrol is asked about the array's own ID.
    /// - Throws: `SlurmError.invalidJobID` for anything but digits, `_` and `+`, the
    ///   characters of the IDs Slurm prints.
    public static func command(jobID: String) throws -> String {
        "scontrol show job " + (try scontrolID(for: jobID))
    }

    /// The ID scontrol takes for a job as squeue or sacct printed it.
    static func scontrolID(for jobID: String) throws -> String {
        var id = jobID.trimmingCharacters(in: .whitespaces)
        if let bracket = id.range(of: "_[") {
            id = String(id[..<bracket.lowerBound])
        }
        guard let first = id.first, ("0"..."9").contains(first),
              id.allSatisfy({ ("0"..."9").contains($0) || $0 == "_" || $0 == "+" })
        else {
            throw SlurmError.invalidJobID(jobID)
        }
        return id
    }
}

extension LogTail {
    /// The command that prints a log's size in bytes on one line, then its last
    /// `byteLimit` bytes. It fails, with the shell's own words, when the file is missing
    /// or can't be read.
    public static func command(path: String) -> String {
        "f=\(ShellQuote.single(path))\nwc -c < \"$f\" && tail -c \(byteLimit) -- \"$f\""
    }
}

/// Quoting for the shell.
enum ShellQuote {
    /// `text` in single quotes, so the shell takes every character as it is. A single
    /// quote inside ends the quotes, adds an escaped quote, and starts them again.
    static func single(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
