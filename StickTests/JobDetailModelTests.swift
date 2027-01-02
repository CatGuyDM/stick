import Foundation
import StickCore
import Testing
@testable import Stick

/// A stand-in for Slurm on a job's screen: answers details and log tails from closures,
/// and keeps what was asked.
private actor FakeJob: SlurmSource {
    private(set) var asked: [String] = []
    private let detailAnswer: @Sendable (String) throws -> JobDetail
    private let tailAnswer: @Sendable (String) throws -> LogTail

    init(
        detail: @escaping @Sendable (String) throws -> JobDetail,
        tail: @escaping @Sendable (String) throws -> LogTail
    ) {
        detailAnswer = detail
        tailAnswer = tail
    }

    func queue() async throws -> [QueueJob] {
        asked.append("queue")
        return []
    }

    func recentJobs(days: Int) async throws -> [AccountingJob] {
        asked.append("recent \(days)")
        return []
    }

    func detail(jobID: String) async throws -> JobDetail {
        asked.append("detail \(jobID)")
        return try detailAnswer(jobID)
    }

    func logTail(path: String) async throws -> LogTail {
        asked.append("tail \(path)")
        return try tailAnswer(path)
    }
}

/// scontrol's description of a running job whose output and errors share one file.
private let runningDetail = Scontrol.parse("""
    JobId=42 JobName=train1
       JobState=RUNNING Reason=None Dependency=(null)
       RunTime=00:10:00 TimeLimit=08:00:00
       NodeList=d4053
       StdErr=/l/train1_42.log
       StdOut=/l/train1_42.log
    """)[0]

/// scontrol's description of a waiting job that keeps its errors in a file of their own.
private let waitingDetail = Scontrol.parse("""
    JobId=43 JobName=train2
       JobState=PENDING Reason=Priority Dependency=(null)
       StdErr=/l/train2_43.err
       StdOut=/l/train2_43.out
    """)[0]

/// A job as the list shows it.
private func summary(_ line: String) -> JobSummary {
    .queued(Squeue.parse(line)[0])
}

/// A short log tail for `path`.
private func tail(_ path: String) -> LogTail {
    LogTail(path: path, size: 12, lines: ["step 1", "step 2"], isPartial: false)
}

/// A store of remembered log paths of its own, for one test.
private func scratchLogs() -> JobLogStore {
    JobLogStore(file: URL.temporaryDirectory
        .appending(path: "JobDetailModelTests-" + UUID().uuidString)
        .appending(path: "logs.json"))
}

@MainActor
@Suite("A job's screen")
struct JobDetailModelTests {
    @Test("A running job's details and log load, and its log's path is remembered")
    func runningJob() async throws {
        let logs = scratchLogs()
        let model = JobDetailModel(job: summary("42|train1|gpu|RUNNING|0:10|8:00:00|1|d4053"))
        let source = FakeJob(detail: { _ in runningDetail }, tail: { tail($0) })
        await model.load(from: source, logs: logs, host: "login.cluster.edu")
        #expect(model.detail == runningDetail)
        #expect(model.paths == JobDetailModel.LogPaths(output: "/l/train1_42.log", errors: nil))
        #expect(model.tail?.lines == ["step 1", "step 2"])
        #expect(model.logProblem == nil)
        #expect(model.problem == nil)
        #expect(model.updatedAt != nil)
        #expect(await source.asked == ["detail 42", "tail /l/train1_42.log"])
        #expect(await logs.entry(jobID: "42", host: "login.cluster.edu")?.standardOutput == "/l/train1_42.log")
    }

    @Test("A finished job Slurm let go shows the log Stick remembered, and says why the details are gone")
    func rememberedLog() async throws {
        let logs = scratchLogs()
        try await logs.remember(jobID: "42", host: "login.cluster.edu", standardOutput: "/l/train1_42.log", standardError: nil)
        let finished = JobSummary.finished(Sacct.parse("42|train1|gpu|FAILED|00:10:00|1:0|1798840000")[0])
        let model = JobDetailModel(job: finished)
        let source = FakeJob(detail: { throw SlurmError.jobGone(jobID: $0) }, tail: { tail($0) })
        await model.load(from: source, logs: logs, host: "login.cluster.edu")
        #expect(model.detail == nil)
        #expect(model.detailNote == SlurmError.jobGone(jobID: "42").message)
        #expect(model.tail?.path == "/l/train1_42.log")
        #expect(model.state == JobState("FAILED"))
    }

    @Test("Without a remembered path, the screen says where to look instead")
    func noPath() async {
        let finished = JobSummary.finished(Sacct.parse("44|job|short|COMPLETED|00:00:05|0:0|1798840000")[0])
        let model = JobDetailModel(job: finished)
        let source = FakeJob(detail: { throw SlurmError.jobGone(jobID: $0) }, tail: { tail($0) })
        await model.load(from: source, logs: scratchLogs(), host: "login.cluster.edu")
        #expect(model.tail == nil)
        #expect(model.logProblem?.contains("Look for the log in Files") == true)
        #expect(await source.asked == ["detail 44"])
    }

    @Test("A waiting job's log isn't there yet, and the screen says it comes when the job starts")
    func waitingLog() async {
        let model = JobDetailModel(job: summary("43|train2|gpu|PENDING|0:00|8:00:00|1|(Priority)"))
        let source = FakeJob(detail: { _ in waitingDetail }, tail: { throw SlurmError.logMissing(path: $0) })
        await model.load(from: source, logs: nil, host: "login.cluster.edu")
        #expect(model.logProblem == "The log isn’t there yet. Slurm creates it when the job starts: /l/train2_43.out")
    }

    @Test("A job that keeps its errors apart can show either file")
    func errorStream() async {
        let model = JobDetailModel(job: summary("43|train2|gpu|PENDING|0:00|8:00:00|1|(Priority)"))
        let source = FakeJob(detail: { _ in waitingDetail }, tail: { tail($0) })
        await model.load(from: source, logs: nil, host: "login.cluster.edu")
        #expect(model.shownPath == "/l/train2_43.out")
        model.stream = .errors
        #expect(model.shownPath == "/l/train2_43.err")
        await model.loadLog(from: source)
        #expect(model.tail?.path == "/l/train2_43.err")
    }

    @Test("A connection problem says why, and no log is asked for")
    func connectionProblem() async {
        let model = JobDetailModel(job: summary("42|train1|gpu|RUNNING|0:10|8:00:00|1|d4053"))
        let timedOut = ConnectionError.timedOut(host: "login.cluster.edu")
        let source = FakeJob(detail: { _ in throw timedOut }, tail: { tail($0) })
        await model.load(from: source, logs: nil, host: "login.cluster.edu")
        #expect(model.problem == timedOut.message)
        #expect(await source.asked == ["detail 42"])
    }

    @Test("The report names the job, its state and the file, then the log in a code block")
    func report() async throws {
        let model = JobDetailModel(job: summary("42|train1|gpu|RUNNING|0:10|8:00:00|1|d4053"))
        await model.load(from: FakeJob(detail: { _ in runningDetail }, tail: { tail($0) }), logs: nil, host: "h")
        let timeZone = try #require(TimeZone(secondsFromGMT: -5 * 3600))
        let report = model.report(at: Date(timeIntervalSince1970: 1_798_850_960), timeZone: timeZone)
        #expect(report == """
            Job 42 (train1), Running. All 2 lines of /l/train1_42.log, read 2027-01-01 19:49:20 -05:00
            ```
            step 1
            step 2
            ```

            """)
    }

    @Test("Times and GPUs read plainly")
    func plainWords() {
        #expect(JobDetailModel.clusterTime("2026-12-27T15:26:24") == "2026-12-27 15:26")
        #expect(JobDetailModel.gpuText("gres/gpu:h200:1") == "1 × h200")
        #expect(JobDetailModel.gpuText("gres/gpu:2") == "2")
        #expect(JobDetailModel.gpuText("cpu:4") == "cpu:4")
    }
}
