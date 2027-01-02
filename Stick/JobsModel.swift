import Foundation
import Observation
import StickCore

/// The Jobs screen's lists: the user's jobs in Slurm's queue, and those that finished in
/// the last two days, as Slurm reported them when last asked.
///
/// Nothing here runs on its own: the screen refreshes once when it opens, then only when
/// the user pulls down or taps Refresh.
@Observable
final class JobsModel {
    /// How many days back the finished jobs go.
    static let recentDays = 2

    /// The jobs in the queue, in squeue's order, which is the order a terminal shows.
    private(set) var queue: [QueueJob] = []
    /// Jobs that left the queue in the last two days, the latest to end first.
    private(set) var recent: [AccountingJob] = []
    /// Why the last refresh couldn't reach Slurm at all, such as no network, or `nil`.
    private(set) var problem: String?
    /// Why squeue failed on the cluster, or `nil`.
    private(set) var queueProblem: String?
    /// Why sacct failed on the cluster, or `nil`.
    private(set) var recentProblem: String?
    /// When Slurm last answered, or `nil` before it first did.
    private(set) var updatedAt: Date?
    /// Whether a refresh is under way.
    private(set) var isLoading = false

    /// Asks Slurm for both lists, unless a refresh is under way.
    ///
    /// squeue goes first. When it can't reach the cluster at all, sacct isn't tried, so
    /// a cancelled Face ID prompt doesn't come straight back. The lists from the last
    /// refresh stay until new ones arrive.
    func refresh(from source: any SlurmSource) async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        let queued: [QueueJob]
        do {
            queued = try await source.queue()
            queue = queued
            queueProblem = nil
        } catch let error as SlurmError {
            queued = queue
            queueProblem = error.message
        } catch is CancellationError {
            return
        } catch {
            problem = Self.message(for: error)
            return
        }
        problem = nil

        do {
            let all = try await source.recentJobs(days: Self.recentDays)
            recent = Self.finished(all, excluding: queued)
            recentProblem = nil
        } catch let error as SlurmError {
            recentProblem = error.message
        } catch is CancellationError {
            return
        } catch {
            problem = Self.message(for: error)
            return
        }
        updatedAt = .now
    }

    /// The jobs in sacct's list that have ended and aren't in the queue, the latest to
    /// end first. sacct also lists waiting and running jobs, and its records can trail
    /// the queue by a moment, so a job that is still active by either count is left out.
    static func finished(_ all: [AccountingJob], excluding queue: [QueueJob]) -> [AccountingJob] {
        let queued = Set(queue.map(\.id))
        return all
            .filter { !$0.state.isActive && !queued.contains($0.id) }
            .sorted { ($0.end ?? .distantPast) > ($1.end ?? .distantPast) }
    }

    /// One or two sentences for an error that kept Stick from asking Slurm.
    static func message(for error: any Error) -> String {
        switch error {
        case let error as SlurmError:
            return error.message
        case let error as HostKeyError:
            if case .firstConnection = error {
                return "Stick hasn’t checked this cluster’s host key yet. Open Connection and run hostname first."
            }
            return error.message + " Open Connection to review it."
        default:
            return AppModel.message(for: error)
        }
    }
}
