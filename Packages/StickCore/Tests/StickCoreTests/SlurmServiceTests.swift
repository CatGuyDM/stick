import Foundation
import StickCore
import Testing

/// Reads one command's output from Fixtures/Slurm, captured on a cluster.
private func slurmFixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Fixtures/Slurm"))
    return try String(contentsOf: url, encoding: .utf8)
}

/// A stand-in for the connection: answers each script with the events `answer` gives,
/// and keeps the scripts it was given.
private actor FakeRunner: BlockRunning {
    private(set) var scripts: [String] = []
    private let answer: @Sendable (String) -> [RunEvent]

    init(answer: @escaping @Sendable (String) -> [RunEvent]) {
        self.answer = answer
    }

    func runBlock(_ block: String) async throws -> AsyncStream<RunEvent> {
        scripts.append(block)
        let (stream, continuation) = AsyncStream.makeStream(of: RunEvent.self)
        for event in answer(block) {
            continuation.yield(event)
        }
        continuation.finish()
        return stream
    }
}

/// The events of a script that printed `output` and `errors` and ended with `status`.
private func ran(output: String = "", errors: String = "", status: Int = 0) -> [RunEvent] {
    var events: [RunEvent] = [.started(processGroup: 4242)]
    if !output.isEmpty {
        events.append(.output(Array(output.utf8)))
    }
    if !errors.isEmpty {
        events.append(.errorOutput(Array(errors.utf8)))
    }
    events.append(.finished(exitStatus: status))
    return events
}

@Suite("Asking Slurm")
struct SlurmServiceTests {
    @Test("The queue is squeue's command, read from its output")
    func queue() async throws {
        let output = try slurmFixture("squeue")
        let runner = FakeRunner { _ in ran(output: output) }
        let jobs = try await SlurmService(runner: runner).queue()
        #expect(jobs.count == 10)
        #expect(await runner.scripts == [Squeue.command])
    }

    @Test("Recent jobs are sacct's command for the days asked, read from its output")
    func recentJobs() async throws {
        let output = try slurmFixture("sacct")
        let runner = FakeRunner { _ in ran(output: output) }
        let jobs = try await SlurmService(runner: runner).recentJobs(days: 2)
        #expect(jobs.count == 21)
        #expect(await runner.scripts == [Sacct.command(days: 2)])
    }

    @Test("A job's details come from scontrol, with its log's path")
    func detail() async throws {
        let output = try slurmFixture("scontrol-pending")
        let runner = FakeRunner { _ in ran(output: output) }
        let detail = try await SlurmService(runner: runner).detail(jobID: "42029223")
        #expect(detail.standardOutput == "/projects/example_lab/testuser/runs/batch_01/slurm/train1_42029223.log")
        #expect(await runner.scripts == ["scontrol show job 42029223"])
    }

    @Test("scontrol's error for an ended job says Slurm has let the job go")
    func goneJob() async throws {
        let errors = try slurmFixture("scontrol-gone")
        let service = SlurmService(runner: FakeRunner { _ in ran(errors: errors, status: 1) })
        await #expect(throws: SlurmError.jobGone(jobID: "42194824")) {
            try await service.detail(jobID: "42194824")
        }
    }

    @Test("An ID that isn't a job's never reaches the cluster")
    func invalidID() async throws {
        let runner = FakeRunner { _ in ran() }
        await #expect(throws: SlurmError.invalidJobID("1; ls")) {
            try await SlurmService(runner: runner).detail(jobID: "1; ls")
        }
        #expect(await runner.scripts.isEmpty)
    }

    @Test("A missing command and a failing one say which, in Slurm's own words")
    func failures() async throws {
        let missing = SlurmService(runner: FakeRunner { _ in
            ran(errors: "bash: line 1: squeue: command not found\n", status: 127)
        })
        await #expect(throws: SlurmError.commandNotFound("squeue")) {
            try await missing.queue()
        }
        let errors = try slurmFixture("sacct-error")
        let failing = SlurmService(runner: FakeRunner { _ in ran(errors: errors, status: 1) })
        let expected = SlurmError.failed(command: "sacct", detail: "sacct: error: Invalid field requested: \"StdOut\"")
        await #expect(throws: expected) {
            try await failing.recentJobs(days: 2)
        }
        #expect(expected.message == "sacct failed: sacct: error: Invalid field requested: \"StdOut\".")
    }

    @Test("A log's tail is read from its size and bytes")
    func logTail() async throws {
        let runner = FakeRunner { _ in ran(output: "14\nline 1\nline 2\n") }
        let tail = try await SlurmService(runner: runner).logTail(path: "/l/out.log")
        #expect(tail.lines == ["line 1", "line 2"])
        #expect(await runner.scripts == [LogTail.command(path: "/l/out.log")])
    }

    @Test("A missing log and an unreadable one say so")
    func logProblems() async throws {
        let missing = SlurmService(runner: FakeRunner { _ in
            ran(errors: "bash: line 2: /l/out.log: No such file or directory\n", status: 1)
        })
        await #expect(throws: SlurmError.logMissing(path: "/l/out.log")) {
            try await missing.logTail(path: "/l/out.log")
        }
        let locked = SlurmService(runner: FakeRunner { _ in
            ran(errors: "bash: line 2: /l/out.log: Permission denied\n", status: 1)
        })
        await #expect(throws: SlurmError.logUnreadable(path: "/l/out.log", detail: "Permission denied")) {
            try await locked.logTail(path: "/l/out.log")
        }
    }

    @Test("A dropped connection and a missing status aren't read as answers")
    func noAnswer() async throws {
        let dropped = ConnectionError.disconnected(host: "cluster.example.edu")
        let cut = SlurmService(runner: FakeRunner { _ in
            [.started(processGroup: 4242), .output(Array("42|a|gpu|".utf8)), .endedWithoutStatus(reason: dropped)]
        })
        await #expect(throws: dropped) {
            try await cut.queue()
        }
        let killed = SlurmService(runner: FakeRunner { _ in [.endedWithoutStatus(reason: nil)] })
        await #expect(throws: SlurmError.noStatus) {
            try await killed.queue()
        }
    }
}

/// A new file path in a new folder, for one test.
private func temporaryFile() -> URL {
    URL.temporaryDirectory.appending(path: "JobLogStoreTests-" + UUID().uuidString).appending(path: "logs.json")
}

@Suite("Remembered log paths")
struct JobLogStoreTests {
    @Test("A job's log paths come back for its host only, and after a restart")
    func rememberAndRecall() async throws {
        let file = temporaryFile()
        let store = JobLogStore(file: file)
        try await store.remember(jobID: "42", host: "Login.Cluster.edu", standardOutput: "/l/42.out", standardError: "/l/42.err")
        let entry = await store.entry(jobID: "42", host: "login.cluster.edu")
        #expect(entry?.standardOutput == "/l/42.out")
        #expect(entry?.standardError == "/l/42.err")
        #expect(await store.entry(jobID: "42", host: "other.cluster.edu") == nil)
        let reloaded = await JobLogStore(file: file).entry(jobID: "42", host: "login.cluster.edu")
        #expect(reloaded?.standardOutput == "/l/42.out")
        #expect(reloaded?.standardError == "/l/42.err")
    }

    @Test("Standard error in the same file as the output isn't kept twice")
    func sameFile() async throws {
        let store = JobLogStore(file: temporaryFile())
        try await store.remember(jobID: "7", host: "h", standardOutput: "/l/7.log", standardError: "/l/7.log")
        #expect(await store.entry(jobID: "7", host: "h")?.standardError == nil)
    }

    @Test("Only the newest jobs up to the limit are kept")
    func limit() async throws {
        let store = JobLogStore(file: temporaryFile(), limit: 2)
        for (index, id) in ["1", "2", "3"].enumerated() {
            try await store.remember(
                jobID: id,
                host: "h",
                standardOutput: "/l/\(id).log",
                standardError: nil,
                at: Date(timeIntervalSince1970: TimeInterval(index))
            )
        }
        #expect(await store.entry(jobID: "1", host: "h") == nil)
        #expect(await store.entry(jobID: "3", host: "h") != nil)
    }

    @Test("Forgetting clears every job, and an unreadable file counts as empty")
    func forgetAndUnreadable() async throws {
        let file = temporaryFile()
        let store = JobLogStore(file: file)
        try await store.remember(jobID: "1", host: "h", standardOutput: "/l/1.log", standardError: nil)
        try await store.forgetAll()
        #expect(await store.entry(jobID: "1", host: "h") == nil)
        try Data("not json".utf8).write(to: file)
        #expect(await JobLogStore(file: file).entry(jobID: "1", host: "h") == nil)
    }
}
