import Foundation
import Observation
import StickCore

/// The pasted block, what it printed as it ran, and how it ended.
///
/// Standard output and errors go into one text in the order they arrived, as a terminal
/// shows them. That text is what Copy Output copies: never the block itself.
@Observable
final class RunModel {
    /// What the run is doing, or how it ended.
    enum Phase: Equatable {
        /// Nothing has run since the block was pasted.
        case idle
        /// Stick is connecting, or the block is running.
        case running
        /// Stop is signalling the block.
        case stopping
        /// The block ended with this exit status.
        case finished(exitStatus: Int)
        /// The output ended without an exit status. `reason` says why when Stick knows.
        case endedWithoutStatus(reason: String?)
        /// The block couldn't start, for the reason in `message`.
        case couldNotStart(message: String)
    }

    /// The block to run, as pasted.
    private(set) var block = ""
    /// What the run is doing, or how it ended.
    private(set) var phase = Phase.idle
    /// Everything the block has printed, standard output and errors together.
    private(set) var output = ""
    /// The block's process group on the server, once it has started.
    private(set) var processGroup: Int?
    /// What the last Stop did, for the screen.
    private(set) var stopNote: String?
    /// When the run started, once it has.
    private(set) var startedAt: Date?
    /// When the run ended, once it has.
    private(set) var endedAt: Date?

    /// The bytes of a character whose last bytes haven't arrived yet.
    private var partialCharacter: [UInt8] = []

    /// Whether a run is under way, so no other can start.
    var isActive: Bool {
        phase == .running || phase == .stopping
    }

    /// The output ready to paste into a chat: a line saying how the block ended and
    /// when, then the output in a Markdown code block. `nil` until the run has ended.
    var report: String? {
        guard let endedAt else { return nil }
        let ending: String
        switch phase {
        case .finished(let exitStatus):
            ending = "Exit status \(exitStatus)"
        case .endedWithoutStatus:
            ending = "No exit status, so the output may be incomplete"
        default:
            return nil
        }
        return Self.report(output: output, ending: ending, endedAt: endedAt, timeZone: .current)
    }

    /// The run for the history: the block, its output and how it ended. `nil` until
    /// the run has ended, and for a block that couldn't start.
    func record(host: String) -> RunRecord? {
        guard let endedAt else { return nil }
        let exitStatus: Int?
        switch phase {
        case .finished(let status):
            exitStatus = status
        case .endedWithoutStatus:
            exitStatus = nil
        default:
            return nil
        }
        return RunRecord(
            host: host,
            block: block,
            output: output,
            exitStatus: exitStatus,
            startedAt: startedAt ?? endedAt,
            endedAt: endedAt
        )
    }

    /// What in the block could change what runs, for the Run screen to warn about.
    var issues: [PasteIssue] {
        PasteCheck.issues(in: block)
    }

    /// Takes a newly pasted block, and clears the last run.
    func setBlock(_ text: String) {
        guard !isActive else { return }
        block = text
        clear()
        phase = .idle
    }

    /// Takes the code fences off the top and bottom of the block.
    func removeFences() {
        setBlock(PasteCheck.removingFences(from: block))
    }

    /// Turns the block's Windows line endings into plain line breaks.
    func fixLineEndings() {
        setBlock(PasteCheck.fixingLineEndings(in: block))
    }

    /// Runs the block over `connection`, and follows it until it ends.
    func run(on connection: ConnectionManager) async {
        guard !isActive else { return }
        clear()
        startedAt = .now
        phase = .running
        do {
            let events = try await connection.runBlock(block)
            await follow(events)
        } catch {
            phase = .couldNotStart(message: Self.message(for: error))
        }
    }

    /// Takes a run's events in order: its process group, its output as it arrives, then
    /// how it ended.
    func follow(_ events: AsyncStream<RunEvent>) async {
        for await event in events {
            switch event {
            case .started(let group):
                processGroup = group
            case .output(let bytes), .errorOutput(let bytes):
                append(bytes)
            case .finished(let exitStatus):
                flushPartialCharacter()
                endedAt = .now
                phase = .finished(exitStatus: exitStatus)
            case .endedWithoutStatus(let reason):
                flushPartialCharacter()
                endedAt = .now
                phase = .endedWithoutStatus(reason: reason?.message)
            }
        }
        if isActive {
            flushPartialCharacter()
            endedAt = .now
            phase = .endedWithoutStatus(reason: nil)
        }
    }

    /// Stops the running block: INT, then TERM, then KILL to its process group.
    func stop(on connection: ConnectionManager) async {
        guard phase == .running, let group = processGroup else { return }
        phase = .stopping
        stopNote = nil
        do {
            let outcome = try await connection.stop(processGroup: group) { [weak self] in
                await self?.hasEnded ?? true
            }
            stopNote = Self.note(for: outcome)
        } catch {
            stopNote = "Stop couldn’t reach the cluster. " + Self.message(for: error)
        }
        if phase == .stopping {
            phase = .running
        }
    }

    /// Whether the run has ended, for Stop to check between signals.
    private var hasEnded: Bool {
        !isActive
    }

    private func clear() {
        output = ""
        processGroup = nil
        stopNote = nil
        startedAt = nil
        endedAt = nil
        partialCharacter = []
    }

    /// `output` in a Markdown code block, after a line with `ending` and the time. The
    /// fence is longer than any run of backticks in the output, so none can close it early.
    static func report(output: String, ending: String, endedAt: Date, timeZone: TimeZone) -> String {
        let longestBackticks = output.split(omittingEmptySubsequences: true) { $0 != "`" }.map(\.count).max() ?? 0
        let fence = String(repeating: "`", count: max(3, longestBackticks + 1))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss xxx"
        let body = output.isEmpty || output.hasSuffix("\n") ? output : output + "\n"
        return "\(ending), ended \(formatter.string(from: endedAt))\n\(fence)\n\(body)\(fence)\n"
    }

    /// Adds printed bytes to the output, holding back the start of a character whose
    /// other bytes haven't arrived.
    private func append(_ bytes: [UInt8]) {
        let all = partialCharacter + bytes
        let end = Self.wholeCharacterEnd(of: all)
        output += String(decoding: all[..<end], as: UTF8.self)
        partialCharacter = Array(all[end...])
    }

    /// Adds any held-back bytes as they are, once the output has ended.
    private func flushPartialCharacter() {
        guard !partialCharacter.isEmpty else { return }
        output += String(decoding: partialCharacter, as: UTF8.self)
        partialCharacter = []
    }

    /// Where the last whole UTF-8 character in `bytes` ends: before the lead byte of a
    /// character whose other bytes are still missing, or else at the end.
    static func wholeCharacterEnd(of bytes: [UInt8]) -> Int {
        var back = 1
        while back <= min(3, bytes.count) {
            let byte = bytes[bytes.count - back]
            if byte & 0b1100_0000 != 0b1000_0000 {
                let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
                return length > back ? bytes.count - back : bytes.count
            }
            back += 1
        }
        return bytes.count
    }

    /// One or two sentences for an error that kept a block from starting.
    private static func message(for error: any Error) -> String {
        switch error {
        case let error as BlockError:
            return error.message
        case let error as ConnectionError:
            return error.message
        case let error as KeyStoreError:
            return error.message
        case let error as HostKeyError:
            if case .firstConnection = error {
                return "Stick hasn’t checked this cluster’s host key yet. Open Connection and run hostname first."
            }
            return error.message + " Open Connection to review it."
        default:
            return error.localizedDescription
        }
    }

    /// One sentence on what Stop did.
    private static func note(for outcome: StopOutcome) -> String {
        switch outcome {
        case .stopped(let signal):
            "Stopped with \(signal.rawValue)."
        case .alreadyEnded:
            "The block had already ended."
        case .stillRunning:
            "The block is still running after KILL. A process in it may have left its process group."
        }
    }
}
