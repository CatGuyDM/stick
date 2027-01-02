import Foundation

/// Why a job is waiting, or why it ended as it did, as Slurm gives it: a code such as
/// `Priority`, sometimes followed by a comma and details, such as the nodes that are down.
public struct JobReason: Hashable, Sendable {
    /// Slurm's code, such as `Priority`, `Dependency` or `ReqNodeNotAvail`.
    public let code: String
    /// What follows the code, such as `UnavailableNodes:c2207,d[1002,1009]`, or `nil`.
    public let detail: String?

    /// Reads a reason as squeue prints it, with or without its parentheses, or as
    /// scontrol prints it, with `underscoresForSpaces`, since scontrol writes each space
    /// in a reason as an underscore. `nil` for an empty reason and for `None`.
    public init?(_ text: String, underscoresForSpaces: Bool = false) {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("("), trimmed.hasSuffix(")") {
            trimmed = String(trimmed.dropFirst().dropLast())
        }
        if underscoresForSpaces {
            trimmed = trimmed.replacingOccurrences(of: "_", with: " ")
        }
        guard !trimmed.isEmpty, trimmed != "None", trimmed != "(null)" else {
            return nil
        }
        if let comma = trimmed.firstIndex(of: ",") {
            code = trimmed[..<comma].trimmingCharacters(in: .whitespaces)
            let rest = trimmed[trimmed.index(after: comma)...].trimmingCharacters(in: .whitespaces)
            detail = rest.isEmpty ? nil : rest
        } else {
            code = trimmed
            detail = nil
        }
    }

    /// The reason as squeue prints it, without the parentheses.
    public var text: String {
        guard let detail else { return code }
        return "\(code), \(detail)"
    }

    /// One sentence in plain words for the reasons seen most, or `nil` for the rest.
    public var explanation: String? {
        switch code {
        case "Priority":
            return "Jobs with a higher priority go first."
        case "Resources":
            return "It’s waiting for nodes to come free."
        case "Dependency":
            return "It’s waiting for the job it depends on."
        case "DependencyNeverSatisfied":
            return "The job it depends on didn’t end the way it needs, so it will never start."
        case "ReqNodeNotAvail":
            if detail?.localizedCaseInsensitiveContains("maintenance") == true {
                return "Its time limit runs into a maintenance reservation, so it waits until that ends."
            }
            return "Some nodes it could use are down, drained or reserved."
        case "BeginTime":
            return "It’s waiting for the start time it was given."
        case "JobHeldUser":
            return "It’s held. scontrol release lets it go."
        case "JobHeldAdmin":
            return "The cluster’s administrators are holding it."
        case "QOSMaxJobsPerUserLimit", "QOSMaxJobsPerAccountLimit", "QOSJobLimit", "AssocMaxJobsLimit",
             "AssociationJobLimit":
            return "You’re at your limit of running jobs, so it starts when one of them ends."
        case "PartitionTimeLimit":
            return "Its time limit is longer than the partition allows, so it won’t start."
        case "PartitionNodeLimit":
            return "It asks for more nodes than the partition allows now."
        case "PartitionDown", "PartitionInactive":
            return "The partition isn’t starting jobs now."
        case "NodeDown":
            return "A node it needs is down."
        case "Reservation":
            return "It’s waiting for its reservation to begin."
        case "BadConstraints":
            return "No node has the features it asks for, so it won’t start."
        case "InvalidAccount", "InvalidQOS":
            return "Its account or QOS isn’t valid, so it won’t start."
        case "Prolog":
            return "Its nodes are still getting ready."
        case "WaitingForScheduling":
            return "The scheduler hasn’t looked at it yet."
        case "TimeLimit":
            return "It reached its time limit."
        case "NonZeroExitCode":
            return "It ended with a non-zero exit status."
        case "OutOfMemory":
            return "It ran out of memory."
        default:
            if code.hasPrefix("QOSGrp") || code.hasPrefix("AssocGrp") {
                return "Your group or account is at a shared limit, so it waits until usage drops."
            }
            if code.hasPrefix("QOSMax") || code.hasPrefix("AssocMax") {
                return "It asks for more than a limit on the cluster allows."
            }
            return nil
        }
    }
}
