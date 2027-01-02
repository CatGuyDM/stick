import Foundation

/// A job's state, under the full name Slurm gives it, such as `RUNNING`, `PENDING` or
/// `OUT_OF_MEMORY`.
public struct JobState: Hashable, Sendable {
    /// What a state means for the user, whatever Slurm calls it.
    public enum Kind: Hashable, Sendable {
        /// Waiting to start, or waiting to start again.
        case pending
        /// Has nodes: running, starting up, suspended or finishing.
        case running
        /// Ended with exit status 0.
        case completed
        /// Ended badly: a non-zero exit status, out of memory, or a node that failed.
        case failed
        /// Ended because it reached its time limit.
        case timedOut
        /// Cancelled by a person, or preempted by another job.
        case cancelled
        /// A state Stick doesn't know.
        case other
    }

    /// Slurm's name for the state, in capitals.
    public let name: String

    /// Takes Slurm's name, in any case, with surrounding spaces and a trailing `+` dropped.
    public init(_ name: String) {
        var trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.hasSuffix("+") {
            trimmed.removeLast()
        }
        self.name = trimmed.uppercased()
    }

    /// What the state means for the user.
    public var kind: Kind {
        switch name {
        case "PENDING", "REQUEUED", "REQUEUE_HOLD", "REQUEUE_FED", "RESV_DEL_HOLD", "SPECIAL_EXIT":
            .pending
        case "RUNNING", "CONFIGURING", "COMPLETING", "SIGNALING", "STAGE_OUT", "RESIZING", "SUSPENDED", "STOPPED":
            .running
        case "COMPLETED":
            .completed
        case "FAILED", "OUT_OF_MEMORY", "NODE_FAIL", "BOOT_FAIL", "DEADLINE":
            .failed
        case "TIMEOUT":
            .timedOut
        case "CANCELLED", "PREEMPTED", "REVOKED":
            .cancelled
        default:
            .other
        }
    }

    /// Whether the job is still in the queue: waiting or running.
    public var isActive: Bool {
        kind == .pending || kind == .running
    }

    /// The state in plain words, such as `Out of memory`.
    public var displayName: String {
        switch name {
        case "PENDING": "Pending"
        case "RUNNING": "Running"
        case "CONFIGURING": "Starting"
        case "COMPLETING": "Finishing"
        case "SUSPENDED": "Suspended"
        case "STOPPED": "Stopped"
        case "COMPLETED": "Completed"
        case "FAILED": "Failed"
        case "OUT_OF_MEMORY": "Out of memory"
        case "NODE_FAIL": "Node failed"
        case "BOOT_FAIL": "Boot failed"
        case "DEADLINE": "Deadline passed"
        case "TIMEOUT": "Timed out"
        case "CANCELLED": "Cancelled"
        case "PREEMPTED": "Preempted"
        case "REQUEUED": "Requeued"
        case "REQUEUE_HOLD": "Held"
        default:
            name.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
