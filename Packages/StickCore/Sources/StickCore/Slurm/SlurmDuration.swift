import Foundation

/// A length of time as Slurm prints it, such as `7:33:15`, `17:43`, `1-02:03:04` or
/// `00:03:07`, or one of the words Slurm prints instead of a time.
public enum SlurmDuration: Hashable, Sendable {
    /// A number of seconds.
    case seconds(Int)
    /// No time limit: `UNLIMITED`.
    case unlimited
    /// No time set yet, such as a waiting job's limit before its partition applies one:
    /// `NOT_SET`, `Partition_Limit` or `N/A`.
    case notSet
    /// A time Slurm couldn't work out, such as a negative one from clock skew: `INVALID`.
    case invalid

    /// Reads Slurm's text: `[days-]hours:minutes:seconds`, with the days and hours left
    /// out when they are zero, as squeue prints it, or always there, as sacct and
    /// scontrol print it. `nil` for anything else.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        switch trimmed.uppercased() {
        case "UNLIMITED", "INFINITE":
            self = .unlimited
            return
        case "NOT_SET", "PARTITION_LIMIT", "N/A":
            self = .notSet
            return
        case "INVALID":
            self = .invalid
            return
        default:
            break
        }
        var days = 0
        var clock = Substring(trimmed)
        let hasDays = clock.contains("-")
        if hasDays, let dash = clock.firstIndex(of: "-") {
            guard let value = Self.number(clock[..<dash]) else { return nil }
            days = value
            clock = clock[clock.index(after: dash)...]
        }
        let parts = clock.split(separator: ":", omittingEmptySubsequences: false)
        let numbers = parts.compactMap(Self.number)
        guard numbers.count == parts.count, (1...3).contains(numbers.count) else { return nil }
        let hours, minutes, seconds: Int
        switch (numbers.count, hasDays) {
        case (3, _):
            (hours, minutes, seconds) = (numbers[0], numbers[1], numbers[2])
        case (2, true):
            // days-hours:minutes, as sbatch reads it.
            (hours, minutes, seconds) = (numbers[0], numbers[1], 0)
        case (2, false):
            (hours, minutes, seconds) = (0, numbers[0], numbers[1])
        case (_, true):
            (hours, minutes, seconds) = (numbers[0], 0, 0)
        default:
            // A lone number is minutes, as sbatch reads it.
            (hours, minutes, seconds) = (0, numbers[0], 0)
        }
        self = .seconds(((days * 24 + hours) * 60 + minutes) * 60 + seconds)
    }

    /// The number of seconds, or `nil` for the words.
    public var totalSeconds: Int? {
        if case .seconds(let value) = self {
            return value
        }
        return nil
    }

    /// A run of up to nine ASCII digits as a number; `nil` for anything else.
    private static func number(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.count <= 9, text.allSatisfy({ ("0"..."9").contains($0) }) else {
            return nil
        }
        return Int(text)
    }
}
