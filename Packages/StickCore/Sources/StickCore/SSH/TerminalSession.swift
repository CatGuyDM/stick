@preconcurrency import Citadel
import Foundation
import NIOCore
import NIOSSH

/// Citadel 0.12.1 doesn't mark its PTY writer `Sendable`, but the writer holds nothing
/// but the SSH channel, which is. Stick writes to it from one task at a time.
extension TTYStdinWriter: @retroactive @unchecked Sendable {}

/// A terminal's size in characters: columns across, rows down.
public struct TerminalSize: Equatable, Sendable {
    public let columns: Int
    public let rows: Int

    /// A size of at least one column and one row, and at most 10,000 of each.
    public init(columns: Int, rows: Int) {
        self.columns = min(max(columns, 1), Self.largest)
        self.rows = min(max(rows, 1), Self.largest)
    }

    /// The size a terminal starts with, until its view has been laid out.
    public static let standard = TerminalSize(columns: 80, rows: 24)

    /// SSH carries each side as 32 bits; no screen comes near this.
    static let largest = 10_000
}

/// An interactive shell on the cluster, in a pseudo-terminal (PTY) on the login host's
/// session.
///
/// `ConnectionManager.openTerminal(size:)` opens one. What the shell prints arrives as
/// `events`, escape sequences and all, for a terminal view to draw; the events end with
/// exactly one `.ended`. Typed bytes go in with `write(_:)`, a new size with `resize(to:)`,
/// and `close()` ends the shell. The shell has a channel of its own on the SSH session, so
/// blocks and files keep working beside it, and closing it leaves the session open.
public struct TerminalSession: Sendable {
    /// What a terminal session reports, in order.
    public enum Event: Equatable, Sendable {
        /// Bytes the shell printed.
        case output([UInt8])
        /// The session ended, for this reason. Nothing comes after it.
        case ended(Ending)
    }

    /// Why a terminal session ended.
    public enum Ending: Equatable, Sendable {
        /// The shell exited. `status` is its exit status when the server sent a non-zero
        /// one; an exit status of 0 and a shell that ended without one look the same.
        case exited(status: Int?)
        /// Stick closed the session.
        case closed
        /// The server wouldn't give the shell a terminal.
        case refused(host: String)
        /// The connection dropped.
        case dropped(host: String)

        /// One or two sentences for the screen.
        public var message: String {
            switch self {
            case .exited(nil):
                "The shell ended."
            case .exited(let status?):
                "The shell ended with exit status \(status)."
            case .closed:
                "The session was closed."
            case .refused(let host):
                "\(host) wouldn’t start a shell in a terminal."
            case .dropped(let host):
                "The connection to \(host) dropped, so the shell ended."
            }
        }
    }

    /// What the terminal tells the server it is: the terminal type SwiftTerm emulates.
    public static let terminalType = "xterm-256color"

    /// What the shell prints, then how the session ended.
    public let events: AsyncStream<Event>

    private let input: AsyncStream<Input>.Continuation
    private let task: Task<Void, Never>

    private init(events: AsyncStream<Event>, input: AsyncStream<Input>.Continuation, task: Task<Void, Never>) {
        self.events = events
        self.input = input
        self.task = task
    }

    /// What Stick sends to the shell.
    enum Input: Sendable {
        case bytes([UInt8])
        case size(TerminalSize)
    }

    /// Sends typed bytes to the shell: keys, or text from the clipboard.
    public func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        input.yield(.bytes(bytes))
    }

    /// Tells the server the terminal's new size, as after the phone turns.
    public func resize(to size: TerminalSize) {
        input.yield(.size(size))
    }

    /// Ends the shell and closes its channel. The events end with `.ended(.closed)`.
    public func close() {
        task.cancel()
    }
}

extension TerminalSession {
    /// The PTY's terminal modes: only IUTF8 (opcode 42), so that the server's line editing
    /// deletes whole UTF-8 characters. The server's defaults cover everything else.
    static let terminalModes = SSHTerminalModes([SSHTerminalModes.Opcode(rawValue: 42): 1])

    /// The locale the shell is offered. The server may ignore it, as sshd does unless its
    /// `AcceptEnv` names LANG; the request asks for no reply, so a refusal changes nothing.
    static let language = SSHChannelRequestEvent.EnvironmentRequest(wantReply: false, name: "LANG", value: "en_US.UTF-8")

    /// Asks `client`'s server for a PTY of `size` and a shell in it, and returns once the
    /// requests have gone out. The server's answer comes later: a refusal ends the events
    /// with `.ended(.refused)`.
    ///
    /// - Parameter host: the host as messages name it.
    /// - Throws: `ConnectionError` when the channel can't open, such as when the
    ///   connection has dropped.
    static func open(on client: SSHClient, host: String, size: TerminalSize) async throws -> TerminalSession {
        let (events, eventSink) = AsyncStream.makeStream(of: Event.self)
        let (inputs, input) = AsyncStream.makeStream(of: Input.self)
        let (opened, openedSink) = AsyncThrowingStream<Void, any Error>.makeStream()
        let request = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: terminalType,
            terminalCharacterWidth: size.columns,
            terminalRowHeight: size.rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: terminalModes
        )
        let task = Task {
            let ending = await Self.run(
                on: client,
                host: host,
                request: request,
                inputs: inputs,
                events: eventSink,
                opened: openedSink
            )
            input.finish()
            eventSink.yield(.ended(ending))
            eventSink.finish()
        }
        for try await _ in opened {
            break
        }
        return TerminalSession(events: events, input: input, task: task)
    }

    /// Runs the shell until it ends, and returns why it ended.
    private static func run(
        on client: SSHClient,
        host: String,
        request: SSHChannelRequestEvent.PseudoTerminalRequest,
        inputs: AsyncStream<Input>,
        events: AsyncStream<Event>.Continuation,
        opened: AsyncThrowingStream<Void, any Error>.Continuation
    ) async -> Ending {
        var ending: Ending?
        do {
            try await client.withPTY(request, environment: [language]) { output, writer in
                opened.yield(())
                opened.finish()
                ending = await Self.relay(output: output, writer: writer, inputs: inputs, events: events, client: client, host: host)
            }
        } catch {
            // Once the shell has ended, withPTY still closes the channel, and that close
            // fails when the server has closed it already. The ending is known by then.
            if ending == nil {
                opened.finish(throwing: ConnectionError.fromRunning(error, host: host))
            }
        }
        opened.finish()
        return ending ?? .dropped(host: host)
    }

    /// Passes the shell's output to `events`, and `inputs` to the shell, until the output
    /// ends. Returns why it ended.
    private static func relay(
        output: TTYOutput,
        writer: TTYStdinWriter,
        inputs: AsyncStream<Input>,
        events: AsyncStream<Event>.Continuation,
        client: SSHClient,
        host: String
    ) async -> Ending {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await input in inputs {
                    do {
                        switch input {
                        case .bytes(let bytes):
                            try await writer.write(ByteBuffer(bytes: bytes))
                        case .size(let size):
                            try await writer.changeSize(cols: size.columns, rows: size.rows, pixelWidth: 0, pixelHeight: 0)
                        }
                    } catch {
                        // The channel is closing; the output side says why.
                        return
                    }
                }
            }
            let ending: Ending
            do {
                for try await chunk in output {
                    switch chunk {
                    case .stdout(let buffer), .stderr(let buffer):
                        if buffer.readableBytes > 0 {
                            events.yield(.output(Array(buffer.readableBytesView)))
                        }
                    }
                }
                if Task.isCancelled {
                    ending = .closed
                } else {
                    ending = client.isConnected ? .exited(status: nil) : .dropped(host: host)
                }
            } catch let failed as SSHClient.CommandFailed {
                ending = .exited(status: failed.exitCode)
            } catch CitadelError.channelFailure {
                ending = .refused(host: host)
            } catch {
                ending = client.isConnected ? .exited(status: nil) : .dropped(host: host)
            }
            group.cancelAll()
            return ending
        }
    }
}
