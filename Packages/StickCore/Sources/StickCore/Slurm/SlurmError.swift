import Foundation

/// Why asking Slurm about jobs, or reading a job's log, failed. `message` explains it
/// for the screen.
public enum SlurmError: Error, Equatable, Sendable {
    /// The login host has no such command, as on a server without Slurm.
    case commandNotFound(String)
    /// A command ran and failed. `detail` is the first line of what it printed to
    /// standard error, or its exit status when it printed nothing there.
    case failed(command: String, detail: String)
    /// Slurm no longer has the job's details, as a few minutes after it ends.
    case jobGone(jobID: String)
    /// The job ID isn't one Slurm prints, so Stick won't ask about it.
    case invalidJobID(String)
    /// No file is at the log's path, as before a job starts.
    case logMissing(path: String)
    /// The log can't be read. `detail` is the shell's own words.
    case logUnreadable(path: String, detail: String)
    /// The command's output ended without an exit status, so it may be cut short.
    case noStatus
    /// The command's output wasn't in the form Stick expects.
    case unreadableOutput(command: String)

    /// One or two sentences for the screen.
    public var message: String {
        switch self {
        case .commandNotFound(let command):
            "The cluster has no \(command) command, so Stick can’t list jobs there."
        case .failed(let command, let detail):
            "\(command) failed: \(Self.withoutFinalPeriod(detail))."
        case .jobGone:
            "Slurm no longer has this job’s details. It lets them go a few minutes after a job ends."
        case .invalidJobID(let id):
            "\(id) isn’t a job ID Stick can look up."
        case .logMissing(let path):
            "There’s no file at \(path)."
        case .logUnreadable(let path, let detail):
            "Stick couldn’t read \(path): \(Self.withoutFinalPeriod(detail))."
        case .noStatus:
            "The command ended without saying how, so what it printed may be incomplete. Try again."
        case .unreadableOutput(let command):
            "Stick couldn’t read what \(command) printed."
        }
    }

    private static func withoutFinalPeriod(_ text: String) -> String {
        text.hasSuffix(".") ? String(text.dropLast()) : text
    }
}
