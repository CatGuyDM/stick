import Foundation
import StickCore
import Testing

/// Reads one command's output from Fixtures/Slurm, captured on a cluster.
private func slurmFixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures/Slurm"))
    return try String(contentsOf: url, encoding: .utf8)
}

@Suite("Slurm times, states and reasons")
struct SlurmValueTests {
    @Test("Times read the way squeue, sacct and scontrol print them")
    func durations() {
        #expect(SlurmDuration("0:00") == .seconds(0))
        #expect(SlurmDuration("17:43") == .seconds(17 * 60 + 43))
        #expect(SlurmDuration("7:33:15") == .seconds(7 * 3600 + 33 * 60 + 15))
        #expect(SlurmDuration("00:03:07") == .seconds(187))
        #expect(SlurmDuration("08:00:00") == .seconds(8 * 3600))
        #expect(SlurmDuration("1-02:03:04") == .seconds(86400 + 2 * 3600 + 3 * 60 + 4))
        #expect(SlurmDuration("2-00:00:00")?.totalSeconds == 2 * 86400)
    }

    @Test("Slurm's words for no time read as such, and anything else reads as nothing")
    func durationWords() {
        #expect(SlurmDuration("UNLIMITED") == .unlimited)
        #expect(SlurmDuration("NOT_SET") == .notSet)
        #expect(SlurmDuration("Partition_Limit") == .notSet)
        #expect(SlurmDuration("N/A") == .notSet)
        #expect(SlurmDuration("INVALID") == .invalid)
        #expect(SlurmDuration("UNLIMITED")?.totalSeconds == nil)
        #expect(SlurmDuration("") == nil)
        #expect(SlurmDuration("abc") == nil)
        #expect(SlurmDuration("1:2:3:4") == nil)
        #expect(SlurmDuration("-5") == nil)
        #expect(SlurmDuration("1:-5") == nil)
    }

    @Test("States sort into what they mean, with plain names")
    func states() {
        #expect(JobState("RUNNING").kind == .running)
        #expect(JobState("COMPLETING").kind == .running)
        #expect(JobState("PENDING").kind == .pending)
        #expect(JobState("COMPLETED").kind == .completed)
        #expect(JobState("OUT_OF_MEMORY").kind == .failed)
        #expect(JobState("NODE_FAIL").kind == .failed)
        #expect(JobState("TIMEOUT").kind == .timedOut)
        #expect(JobState("CANCELLED").kind == .cancelled)
        #expect(JobState("cancelled+") == JobState("CANCELLED"))
        #expect(JobState("SOMETHING_NEW").kind == .other)
        #expect(JobState("OUT_OF_MEMORY").displayName == "Out of memory")
        #expect(JobState("TIMEOUT").displayName == "Timed out")
        #expect(JobState("SOMETHING_NEW").displayName == "Something New")
        #expect(JobState("PENDING").isActive)
        #expect(!JobState("COMPLETED").isActive)
    }

    @Test("A reason reads the same from squeue's parentheses and from scontrol's underscores")
    func reasons() throws {
        let fromQueue = try #require(JobReason("(ReqNodeNotAvail, UnavailableNodes:c2207,d[1002,1009])"))
        let fromControl = try #require(JobReason("ReqNodeNotAvail,_UnavailableNodes:c2207,d[1002,1009]", underscoresForSpaces: true))
        #expect(fromQueue == fromControl)
        #expect(fromQueue.code == "ReqNodeNotAvail")
        #expect(fromQueue.detail == "UnavailableNodes:c2207,d[1002,1009]")
        #expect(fromQueue.text == "ReqNodeNotAvail, UnavailableNodes:c2207,d[1002,1009]")
        #expect(JobReason("(Priority)")?.code == "Priority")
        #expect(JobReason("(Priority)")?.detail == nil)
        #expect(JobReason("None") == nil)
        #expect(JobReason("") == nil)
    }

    @Test("Common reasons come with a plain explanation, maintenance included")
    func explanations() {
        #expect(JobReason("Priority")?.explanation == "Jobs with a higher priority go first.")
        #expect(JobReason("Dependency")?.explanation?.contains("depends on") == true)
        #expect(JobReason("ReqNodeNotAvail, UnavailableNodes:c2207")?.explanation?.contains("down") == true)
        let maintenance = JobReason("ReqNodeNotAvail,_Reserved_for_maintenance", underscoresForSpaces: true)
        #expect(maintenance?.detail == "Reserved for maintenance")
        #expect(maintenance?.explanation?.contains("maintenance") == true)
        #expect(JobReason("QOSMaxJobsPerUserLimit")?.explanation?.contains("limit of running jobs") == true)
        #expect(JobReason("QOSGrpGRES")?.explanation?.contains("shared limit") == true)
        #expect(JobReason("SomethingNew")?.explanation == nil)
    }

    @Test("Exit codes read as status and signal")
    func exitCodes() {
        #expect(ExitCode("0:0") == ExitCode(status: 0, signal: 0))
        #expect(ExitCode("1:0")?.status == 1)
        #expect(ExitCode("0:9")?.signal == 9)
        #expect(ExitCode("0:9")?.text == "0:9")
        #expect(ExitCode("") == nil)
        #expect(ExitCode("1") == nil)
    }
}

@Suite("squeue")
struct SqueueTests {
    @Test("The captured queue reads as ten waiting jobs, in squeue's order")
    func capturedQueue() throws {
        let jobs = Squeue.parse(try slurmFixture("squeue"))
        #expect(jobs.count == 10)
        #expect(jobs.map(\.id).prefix(3) == ["42029223", "42029224", "42029225"])
        #expect(jobs.allSatisfy { $0.state == JobState("PENDING") })
        let first = try #require(jobs.first)
        #expect(first.name == "train1")
        #expect(first.partition == "gpu")
        #expect(first.timeUsed == "0:00")
        #expect(first.timeLimit == "8:00:00")
        #expect(first.nodeCount == 1)
        #expect(first.nodes == nil)
        #expect(first.reason?.code == "ReqNodeNotAvail")
        #expect(first.reason?.detail == "UnavailableNodes:c2207,d[1002,1009,1011,1015,1027,4052-4055]")
        #expect(jobs.filter { $0.reason?.code == "Dependency" }.count == 4)
        #expect(jobs.filter { $0.reason?.code == "Priority" }.map(\.name) == ["sweep2", "sweep1"])
        #expect(jobs.last?.partition == "gpu-short")
        #expect(jobs.last.flatMap { SlurmDuration($0.timeLimit) } == .seconds(7200))
        #expect(first.fractionOfLimitUsed == 0)
    }

    @Test("A running job has its nodes in place of a reason")
    func runningJob() throws {
        let jobs = Squeue.parse("42029222|train4|gpu|RUNNING|7:33:15|8:00:00|1|d4053\n")
        let job = try #require(jobs.first)
        #expect(job.state.kind == .running)
        #expect(job.nodes == "d4053")
        #expect(job.reason == nil)
        let fraction = try #require(job.fractionOfLimitUsed)
        #expect(abs(fraction - 27195.0 / 28800.0) < 0.0001)
    }

    @Test("A name with | in it stays whole, and lines without every field are skipped")
    func oddLines() {
        let jobs = Squeue.parse("""
            42000001|a|b|gpu|RUNNING|0:05|1:00:00|1|c0001
            not a job

            42000002|x|short|PENDING|0:00|UNLIMITED||(Priority)
            """)
        #expect(jobs.map(\.name) == ["a|b", "x"])
        #expect(jobs.last?.nodeCount == nil)
        #expect(jobs.last?.fractionOfLimitUsed == nil)
        #expect(Squeue.parse("").isEmpty)
    }
}

@Suite("sacct")
struct SacctTests {
    @Test("The captured accounting reads as 21 jobs, with who cancelled and when each ended")
    func capturedAccounting() throws {
        let jobs = Sacct.parse(try slurmFixture("sacct"))
        #expect(jobs.count == 21)
        let pending = jobs.filter { $0.state.kind == .pending }
        #expect(pending.count == 6)
        #expect(pending.allSatisfy { $0.end == nil && $0.elapsed == "00:00:00" })
        let cancelled = jobs.filter { $0.state == JobState("CANCELLED") }
        #expect(cancelled.count == 6)
        #expect(cancelled.allSatisfy { $0.cancelledBy == "123456" && $0.name == "ood-jupyterlab" })
        let timedOut = try #require(jobs.first { $0.state.kind == .timedOut })
        #expect(timedOut.id == "42160611")
        #expect(timedOut.elapsed == "01:00:24")
        #expect(timedOut.exitCode == ExitCode(status: 0, signal: 0))
        let last = try #require(jobs.last)
        #expect(last.name == "bash")
        #expect(last.partition == "short")
        #expect(last.state.kind == .completed)
        #expect(last.cancelledBy == nil)
        #expect(last.end == Date(timeIntervalSince1970: 1_798_842_939))
    }

    @Test("An end time in sacct's standard form reads in the cluster's time zone")
    func standardEndTime() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let jobs = Sacct.parse("7|job|short|COMPLETED|00:00:05|0:0|2027-01-01T19:49:20\n", timeZone: zone)
        #expect(jobs.first?.end == Date(timeIntervalSince1970: 1_798_850_960))
    }

    @Test("A name with | in it stays whole, and lines without every field are skipped")
    func oddLines() {
        let jobs = Sacct.parse("""
            8|a|b|short|FAILED|00:00:01|1:0|1798842939
            9|short|COMPLETED
            """)
        #expect(jobs.count == 1)
        #expect(jobs.first?.name == "a|b")
        #expect(jobs.first?.exitCode?.status == 1)
    }
}

@Suite("scontrol")
struct ScontrolTests {
    @Test("The captured waiting job reads with its log path, reason and limits")
    func capturedJob() throws {
        let details = Scontrol.parse(try slurmFixture("scontrol-pending"))
        #expect(details.count == 1)
        let job = try #require(details.first)
        #expect(job.id == "42029223")
        #expect(job.name == "train1")
        #expect(job.state == JobState("PENDING"))
        #expect(job.standardOutput == "/projects/example_lab/testuser/runs/batch_01/slurm/train1_42029223.log")
        #expect(job.standardError == job.standardOutput)
        #expect(job.workDirectory == "/projects/example_lab/testuser/project")
        #expect(job.command == "/projects/example_lab/testuser/project/tools/worker.sbatch")
        #expect(job.partition == "gpu")
        #expect(job.timeLimit == "08:00:00")
        #expect(job.timeUsed == "00:00:00")
        #expect(job.exitCode == ExitCode(status: 0, signal: 0))
        #expect(job.submitTime == "2026-12-27T15:26:24")
        #expect(job.startTime == nil)
        #expect(job.endTime == nil)
        #expect(job.nodes == nil)
        #expect(job.gpusPerNode == "gres/gpu:h200:1")
        #expect(job["AllocNode:Sid"] == "c0683:919901")
        #expect(job["ReqTRES"] == "cpu=4,mem=32G,node=1,billing=104,gres/gpu=1")
        #expect(job["Dependency"] == nil)
        #expect(job["Power"] == nil)
        #expect(job.fields.first?.key == "JobId")
        #expect(job.fields.last?.key == "TresPerTask")
    }

    @Test("scontrol's reason matches squeue's for the same job")
    func reasonMatchesQueue() throws {
        let detail = try #require(Scontrol.parse(try slurmFixture("scontrol-pending")).first)
        let queued = try #require(Squeue.parse(try slurmFixture("squeue")).first { $0.id == detail.id })
        #expect(detail.reason == queued.reason)
    }

    @Test("Names and paths with spaces stay whole, and every job in the output is read")
    func spacesAndRecords() throws {
        let details = Scontrol.parse("""
            JobId=7 ArrayJobId=5 ArrayTaskId=2 JobName=my job
               JobState=RUNNING Reason=None Dependency=(null)
               StdOut=/home/testuser/my logs/out 7.log
               NodeList=c[0001-0002]

            JobId=8 JobName=next
               JobState=PENDING Reason=Priority
            """)
        #expect(details.count == 2)
        let first = try #require(details.first)
        #expect(first.name == "my job")
        #expect(first["ArrayTaskId"] == "2")
        #expect(first.reason == nil)
        #expect(first.standardOutput == "/home/testuser/my logs/out 7.log")
        #expect(first.nodes == "c[0001-0002]")
        #expect(details.last?.reason?.code == "Priority")
    }

    @Test("scontrol's error for a job that has ended reads as no jobs")
    func goneJob() throws {
        #expect(Scontrol.parse(try slurmFixture("scontrol-gone")).isEmpty)
    }
}
