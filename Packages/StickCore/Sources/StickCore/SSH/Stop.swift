import Foundation

/// The signals Stop sends to a block's process group, gentlest first.
public enum StopSignal: String, CaseIterable, Sendable {
    /// What Ctrl-C sends: most programs stop cleanly.
    case interrupt = "INT"
    /// A request to end, which Slurm's tools and most programs honour.
    case terminate = "TERM"
    /// Ends the processes outright; they can't catch or ignore it.
    case kill = "KILL"
}

/// How a Stop ended.
public enum StopOutcome: Equatable, Sendable {
    /// The block ended after this signal.
    case stopped(by: StopSignal)
    /// The block had ended before Stop signalled it.
    case alreadyEnded
    /// The block hadn't ended even after KILL, such as when a process in it moved to a
    /// process group of its own.
    case stillRunning
}

/// Stop's escalation: INT, then TERM, then KILL, each followed by a wait for the block
/// to end.
public enum StopSequence {
    /// Sends each signal in turn until the block ends.
    ///
    /// - Parameters:
    ///   - grace: how long to wait after each signal before sending the next.
    ///   - hasEnded: whether the block has ended, as its run's events say.
    ///   - send: sends one signal, and returns `false` when the block's process group is
    ///     already gone.
    public static func run(
        grace: Duration,
        hasEnded: @Sendable () async -> Bool,
        send: @Sendable (StopSignal) async throws -> Bool
    ) async throws -> StopOutcome {
        var previous: StopSignal?
        for signal in StopSignal.allCases {
            if await hasEnded() {
                return ended(after: previous)
            }
            guard try await send(signal) else {
                return ended(after: previous)
            }
            if try await waitForEnd(grace: grace, hasEnded: hasEnded) {
                return .stopped(by: signal)
            }
            previous = signal
        }
        return .stillRunning
    }

    /// The outcome when the block turns out to have ended: stopped by the last signal
    /// sent, or already ended if Stop hadn't sent one.
    private static func ended(after previous: StopSignal?) -> StopOutcome {
        if let previous {
            return .stopped(by: previous)
        }
        return .alreadyEnded
    }

    /// Waits up to `grace` for the block to end, checking every 50 ms.
    private static func waitForEnd(grace: Duration, hasEnded: @Sendable () async -> Bool) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: grace)
        while clock.now < deadline {
            if await hasEnded() {
                return true
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return await hasEnded()
    }
}

extension ConnectionManager {
    /// Sends `signal` to every process in a block's process group on the server.
    ///
    /// The signal goes as a short command of its own over the same connection, using
    /// bash's `kill`, which takes a negative number as a process group.
    ///
    /// - Returns: `false` when the group is gone because the block already ended, and
    ///   for group 0 or 1, which would reach far more than one block.
    /// - Throws: what `run(_:)` throws when the command can't run.
    public func send(_ signal: StopSignal, toProcessGroup processGroup: Int) async throws -> Bool {
        guard processGroup > 1 else {
            return false
        }
        do {
            _ = try await run("bash -c 'kill -\(signal.rawValue) -- -\(processGroup)'")
            return true
        } catch ConnectionError.commandFailed(exitCode: 1) {
            return false
        }
    }

    /// Stops a running block: INT, then TERM, then KILL to its process group, waiting
    /// `grace` after each for the block to end.
    ///
    /// - Parameters:
    ///   - processGroup: the group from the run's `.started` event.
    ///   - grace: how long to wait after each signal.
    ///   - hasEnded: whether the run's events have ended.
    public func stop(
        processGroup: Int,
        grace: Duration = .seconds(3),
        hasEnded: @escaping @Sendable () async -> Bool
    ) async throws -> StopOutcome {
        try await StopSequence.run(grace: grace, hasEnded: hasEnded) { signal in
            try await self.send(signal, toProcessGroup: processGroup)
        }
    }
}
