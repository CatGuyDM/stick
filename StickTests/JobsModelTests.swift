import Foundation
import StickCore
import Testing
@testable import Stick

/// A stand-in for Slurm: answers the two lists from closures, and keeps what was asked.
private actor FakeJobs: SlurmSource {
    private(set) var asked: [String] = []
    private let queueAnswer: @Sendable () throws -> [QueueJob]
    private let recentAnswer: @Sendable () throws -> [AccountingJob]

    init(
        queue: @escaping @Sendable () throws -> [QueueJob],
        recent: @escaping @Sendable () throws -> [AccountingJob]
    ) {
        queueAnswer = queue
        recentAnswer = recent
    }

    func queue() async throws -> [QueueJob] {
        asked.append("queue")
        return try queueAnswer()
    }

    func recentJobs(days: Int) async throws -> [AccountingJob] {
        asked.append("recent \(days)")
        return try recentAnswer()
    }

    func detail(jobID: String) async throws -> JobDetail {
        asked.append("detail \(jobID)")
        throw SlurmError.jobGone(jobID: jobID)
    }

    func logTail(path: String) async throws -> LogTail {
        asked.append("tail \(path)")
        throw SlurmError.logMissing(path: path)
    }
}

/// Two jobs in the queue: one running, one waiting.
private let queued = Squeue.parse("""
    42|train1|gpu|RUNNING|1:00|8:00:00|1|d4053
    43|train2|gpu|PENDING|0:00|8:00:00|1|(Priority)
    """)

/// sacct's view of the same days: the two queued jobs, two that ended, and one that
/// sacct still counts as running after it left the queue.
private let accounted = Sacct.parse("""
    42|train1|gpu|RUNNING|00:01:00|0:0|Unknown
    43|train2|gpu|PENDING|00:00:00|0:0|Unknown
    40|older|short|COMPLETED|00:00:05|0:0|1798800000
    41|newer|short|FAILED|00:00:07|1:0|1798840000
    39|settling|short|RUNNING|00:10:00|0:0|Unknown
    """)

/// The public half of a throwaway key, standing in for a host key.
private let testHostKeyLine =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDVcq0ug9vRifcyclQbCuaGZ7XNOrhli/49X4ZTziIEC testuser@example"

@MainActor
@Suite("Jobs")
struct JobsModelTests {
    @Test("Both lists load: the queue in squeue's order, then ended jobs, the latest first")
    func loads() async {
        let jobs = JobsModel()
        let source = FakeJobs(queue: { queued }, recent: { accounted })
        await jobs.refresh(from: source)
        #expect(jobs.queue.map(\.id) == ["42", "43"])
        #expect(jobs.recent.map(\.id) == ["41", "40"])
        #expect(jobs.problem == nil)
        #expect(jobs.queueProblem == nil)
        #expect(jobs.recentProblem == nil)
        #expect(jobs.updatedAt != nil)
        #expect(!jobs.isLoading)
        #expect(await source.asked == ["queue", "recent 2"])
    }

    @Test("When squeue fails on the cluster, finished jobs still load, and the queue says why")
    func squeueFails() async {
        let jobs = JobsModel()
        let failure = SlurmError.failed(command: "squeue", detail: "slurm_load_jobs error: Socket timed out on send/recv operation")
        await jobs.refresh(from: FakeJobs(queue: { throw failure }, recent: { accounted }))
        #expect(jobs.queueProblem == failure.message)
        #expect(jobs.recent.map(\.id) == ["41", "40"])
        #expect(jobs.problem == nil)
    }

    @Test("A connection problem stops after squeue, says why, and keeps the last lists")
    func connectionProblem() async {
        let jobs = JobsModel()
        await jobs.refresh(from: FakeJobs(queue: { queued }, recent: { accounted }))
        let timedOut = ConnectionError.timedOut(host: "cluster.example.edu")
        let failing = FakeJobs(queue: { throw timedOut }, recent: { accounted })
        await jobs.refresh(from: failing)
        #expect(jobs.problem == timedOut.message)
        #expect(jobs.queue.map(\.id) == ["42", "43"])
        #expect(jobs.recent.map(\.id) == ["41", "40"])
        #expect(await failing.asked == ["queue"])
    }

    @Test("A cancelled refresh leaves no problem behind")
    func cancelled() async {
        let jobs = JobsModel()
        await jobs.refresh(from: FakeJobs(queue: { throw CancellationError() }, recent: { accounted }))
        #expect(jobs.problem == nil)
        #expect(jobs.updatedAt == nil)
    }

    @Test("Host key problems send the user to Connection; Slurm's explain themselves")
    func messages() throws {
        let key = try #require(SSHPublicKey(line: testHostKeyLine))
        let first = HostKeyError.firstConnection(host: "cluster.example.edu", port: 22, presented: key)
        #expect(JobsModel.message(for: first).contains("Open Connection"))
        let gone = SlurmError.jobGone(jobID: "42")
        #expect(JobsModel.message(for: gone) == gone.message)
    }
}
