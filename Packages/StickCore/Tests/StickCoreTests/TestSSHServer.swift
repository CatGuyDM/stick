import CryptoKit
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSH
import StickCore
import Testing

/// A small SSH server on 127.0.0.1 for the connection, file and terminal tests.
///
/// It is written straight on NIOSSH, so every reply comes in a fixed order: standard
/// output, standard error, the exit status if there is one, then the end of the channel.
/// It accepts one client key and answers each command from `reply` or `answer`. Given a
/// folder, it also serves SFTP from there with the Mac's own sftp-server, the program
/// clusters run for SFTP. A channel that asks for a shell gets a small one that prompts
/// with `$ `, echoes what is typed, and ends at `exit` or `exit <status>`.
final class TestSSHServer: Sendable {
    /// What the server answers for a command: its output and its exit status.
    typealias Reply = @Sendable (String) -> (output: String, exitStatus: Int)

    /// A fuller answer: both kinds of output, and an exit status that can be left out.
    struct Answer: Sendable {
        var output = ""
        var errors = ""
        /// `nil` closes the channel without one, as when a command is killed.
        var exitStatus: Int? = 0
        /// Keeps the channel open after the output, as a long command would, until the
        /// test drops the connection.
        var keepsRunning = false
    }

    /// The port the server listens on, picked by the system.
    let port: Int
    /// The server's host key, as a client sees it.
    let hostKey: SSHPublicKey

    private let listener: Channel
    private let state: NIOLockedValueBox<State>

    private struct State {
        var connections: [Channel] = []
        var commands: [String] = []
        var terminals: [String] = []
        var environment: [String] = []
        var shellCount = 0
        var windowChanges: [String] = []
        var typed: [UInt8] = []
    }

    private init(port: Int, hostKey: SSHPublicKey, listener: Channel, state: NIOLockedValueBox<State>) {
        self.port = port
        self.hostKey = hostKey
        self.listener = listener
        self.state = state
    }

    /// Starts a server that lets in only `acceptedKey`, with a new random host key.
    static func start(acceptedKey: SSHPublicKey, reply: @escaping Reply) async throws -> TestSSHServer {
        try await start(acceptedKey: acceptedKey, answer: { command in
            let (output, exitStatus) = reply(command)
            return Answer(output: output, exitStatus: exitStatus)
        })
    }

    /// Starts a server that lets in only `acceptedKey` and answers with `answer`. With
    /// `sftpFolder`, it also serves SFTP, starting in that folder.
    static func start(
        acceptedKey: SSHPublicKey,
        sftpFolder: URL? = nil,
        answer: @escaping @Sendable (String) -> Answer
    ) async throws -> TestSSHServer {
        if sftpFolder != nil {
            try #require(
                FileManager.default.isExecutableFile(atPath: SFTPServerProcess.path),
                "The file tests need the Mac's sftp-server at \(SFTPServerProcess.path)"
            )
        }
        let hostSigningKey = Curve25519.Signing.PrivateKey()
        let hostKeyBytes = hostSigningKey.rawRepresentation
        let hostPublicKey = NIOSSHPrivateKey(ed25519Key: hostSigningKey).publicKey
        let hostKey = try #require(SSHPublicKey(line: String(openSSHPublicKey: hostPublicKey)))
        let state = NIOLockedValueBox(State())
        let auth = AcceptOneKey(key: acceptedKey)

        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                state.withLockedValue { $0.connections.append(channel) }
                return channel.eventLoop.makeCompletedFuture {
                    // Rebuilt here from its bytes, because the key types aren't Sendable.
                    let hostPrivateKey = try NIOSSHPrivateKey(
                        ed25519Key: Curve25519.Signing.PrivateKey(rawRepresentation: hostKeyBytes)
                    )
                    let ssh = NIOSSHHandler(
                        role: .server(SSHServerConfiguration(hostKeys: [hostPrivateKey], userAuthDelegate: auth)),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: { child, _ in
                            child.eventLoop.makeCompletedFuture {
                                let handler = CommandReplier(answer: answer, sftpFolder: sftpFolder) { command in
                                    state.withLockedValue { $0.commands.append(command) }
                                } note: { note in
                                    state.withLockedValue { state in
                                        switch note {
                                        case .terminal(let text):
                                            state.terminals.append(text)
                                        case .environment(let text):
                                            state.environment.append(text)
                                        case .shell:
                                            state.shellCount += 1
                                        case .windowChange(let text):
                                            state.windowChanges.append(text)
                                        case .typed(let bytes):
                                            state.typed += bytes
                                        }
                                    }
                                }
                                try child.pipeline.syncOperations.addHandler(handler)
                            }
                        }
                    )
                    try channel.pipeline.syncOperations.addHandler(ssh)
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()

        let port = try #require(listener.localAddress?.port)
        return TestSSHServer(port: port, hostKey: hostKey, listener: listener, state: state)
    }

    /// The commands the server has received, in order.
    var commands: [String] {
        state.withLockedValue { $0.commands }
    }

    /// The terminals asked for, as "type columnsxrows", such as "xterm-256color 80x24".
    var terminals: [String] {
        state.withLockedValue { $0.terminals }
    }

    /// The environment variables asked for, as "NAME=value".
    var environment: [String] {
        state.withLockedValue { $0.environment }
    }

    /// How many shells have started.
    var shellCount: Int {
        state.withLockedValue { $0.shellCount }
    }

    /// The window changes, as "columnsxrows", in order.
    var windowChanges: [String] {
        state.withLockedValue { $0.windowChanges }
    }

    /// Every byte typed into a shell, in order.
    var typed: [UInt8] {
        state.withLockedValue { $0.typed }
    }

    /// How many connections the server has accepted.
    var connectionCount: Int {
        state.withLockedValue { $0.connections.count }
    }

    /// Closes every open connection, as a network change would.
    func dropConnections() async {
        let connections = state.withLockedValue { $0.connections }
        for connection in connections {
            try? await connection.close()
        }
    }

    /// Stops listening and closes every open connection.
    func stop() async {
        await dropConnections()
        try? await listener.close()
    }
}

/// Lets in one public key, and nothing else.
private final class AcceptOneKey: NIOSSHServerUserAuthenticationDelegate, Sendable {
    let key: SSHPublicKey

    init(key: SSHPublicKey) {
        self.key = key
    }

    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods {
        .publicKey
    }

    func requestReceived(
        request: NIOSSHUserAuthenticationRequest,
        responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>
    ) {
        guard case .publicKey(let offer) = request.request,
              SSHPublicKey(line: String(openSSHPublicKey: offer.publicKey)) == key
        else {
            responsePromise.succeed(.failure)
            return
        }
        responsePromise.succeed(.success)
    }
}

/// What the server notes about a terminal session.
private enum ShellNote: Sendable {
    /// A PTY request, as "type columnsxrows".
    case terminal(String)
    /// An environment variable, as "NAME=value".
    case environment(String)
    /// A shell started.
    case shell
    /// A window change, as "columnsxrows".
    case windowChange(String)
    /// Bytes typed into the shell.
    case typed([UInt8])
}

/// Answers one exec request on an SSH channel: output, errors, exit status, then close.
/// Serves the SFTP subsystem when the server has a folder for it, and refuses other
/// subsystems, as a server without them does. Runs a small shell for a shell request.
private final class CommandReplier: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData

    private let answer: @Sendable (String) -> TestSSHServer.Answer
    private let record: @Sendable (String) -> Void
    private let note: @Sendable (ShellNote) -> Void
    private let sftpFolder: URL?
    private var sftpServer: SFTPServerProcess?
    private var shellStarted = false
    private var line: [UInt8] = []

    init(
        answer: @escaping @Sendable (String) -> TestSSHServer.Answer,
        sftpFolder: URL?,
        record: @escaping @Sendable (String) -> Void,
        note: @escaping @Sendable (ShellNote) -> Void
    ) {
        self.answer = answer
        self.sftpFolder = sftpFolder
        self.record = record
        self.note = note
    }

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { _ in }
    }

    /// Passes the client's bytes to sftp-server once SFTP has started, or to the shell.
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard message.type == .channel, case .byteBuffer(let buffer) = message.data else {
            return
        }
        if let sftpServer {
            sftpServer.send(Data(buffer.readableBytesView))
        } else if shellStarted {
            let bytes = Array(buffer.readableBytesView)
            note(.typed(bytes))
            typeIntoShell(bytes, context: context)
        }
    }

    /// What the shell does with typed bytes: echoes them, as a terminal does, and at each
    /// Return runs the line. `exit` ends the shell with status 0, `exit <n>` with n, and
    /// any other line just gets a new prompt.
    private func typeIntoShell(_ bytes: [UInt8], context: ChannelHandlerContext) {
        for byte in bytes {
            guard byte == 13 else {
                line.append(byte)
                send([byte], context: context)
                continue
            }
            send(Array("\r\n".utf8), context: context)
            let text = String(decoding: line, as: UTF8.self)
            line = []
            if text == "exit" || text.hasPrefix("exit ") {
                let status = Int(text.dropFirst(5)) ?? 0
                send(Array("logout\r\n".utf8), context: context)
                let channel = context.channel
                channel.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: status))
                    .whenComplete { _ in channel.close(promise: nil) }
                shellStarted = false
                return
            }
            send(Array("$ ".utf8), context: context)
        }
    }

    private func send(_ bytes: [UInt8], context: ChannelHandlerContext) {
        let data = SSHChannelData(type: .channel, data: .byteBuffer(context.channel.allocator.buffer(bytes: bytes)))
        context.writeAndFlush(wrapOutboundOut(data), promise: nil)
    }

    /// Answers a request that wants a reply with success.
    private func succeed(_ wantReply: Bool, on channel: any Channel) {
        if wantReply {
            channel.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        sftpServer?.stop()
        sftpServer = nil
        context.fireChannelInactive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let subsystem = event as? SSHChannelRequestEvent.SubsystemRequest {
            startSubsystem(subsystem, on: context.channel)
            return
        }
        if let sftpServer, let event = event as? ChannelEvent, event == .inputClosed {
            sftpServer.stop()
            return
        }
        if let request = event as? SSHChannelRequestEvent.PseudoTerminalRequest {
            note(.terminal("\(request.term) \(request.terminalCharacterWidth)x\(request.terminalRowHeight)"))
            succeed(request.wantReply, on: context.channel)
            return
        }
        if let request = event as? SSHChannelRequestEvent.EnvironmentRequest {
            note(.environment("\(request.name)=\(request.value)"))
            succeed(request.wantReply, on: context.channel)
            return
        }
        if let request = event as? SSHChannelRequestEvent.ShellRequest {
            note(.shell)
            succeed(request.wantReply, on: context.channel)
            shellStarted = true
            send(Array("$ ".utf8), context: context)
            return
        }
        if let change = event as? SSHChannelRequestEvent.WindowChangeRequest {
            note(.windowChange("\(change.terminalCharacterWidth)x\(change.terminalRowHeight)"))
            return
        }
        guard let exec = event as? SSHChannelRequestEvent.ExecRequest else {
            context.fireUserInboundEventTriggered(event)
            return
        }
        record(exec.command)
        let reply = answer(exec.command)
        let channel = context.channel
        if exec.wantReply {
            channel.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
        }
        let output = SSHChannelData(type: .channel, data: .byteBuffer(channel.allocator.buffer(string: reply.output)))
        context.write(wrapOutboundOut(output), promise: nil)
        if !reply.errors.isEmpty {
            let errors = SSHChannelData(type: .stdErr, data: .byteBuffer(channel.allocator.buffer(string: reply.errors)))
            context.write(wrapOutboundOut(errors), promise: nil)
        }
        context.flush()
        if reply.keepsRunning {
            return
        }
        guard let exitStatus = reply.exitStatus else {
            channel.close(promise: nil)
            return
        }
        channel.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: exitStatus))
            .whenComplete { _ in channel.close(promise: nil) }
    }

    /// Starts sftp-server for an "sftp" request when the server has a folder for it;
    /// refuses any other subsystem and closes the channel.
    private func startSubsystem(_ request: SSHChannelRequestEvent.SubsystemRequest, on channel: any Channel) {
        if request.subsystem == "sftp", let sftpFolder,
           let server = try? SFTPServerProcess(folder: sftpFolder, channel: channel) {
            sftpServer = server
            if request.wantReply {
                channel.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
            }
            return
        }
        if request.wantReply {
            channel.triggerUserOutboundEvent(ChannelFailureEvent(), promise: nil)
        }
        channel.close(promise: nil)
    }
}

/// The Mac's own sftp-server, serving one SFTP channel from a folder. The channel's bytes
/// go to its standard input, and what it prints goes back to the channel.
private final class SFTPServerProcess {
    /// Where macOS keeps sftp-server.
    static let path = "/usr/libexec/sftp-server"

    private let process: Process
    private let input: FileHandle

    /// Starts sftp-server in `folder`, sending what it prints to `channel`.
    init(folder: URL, channel: any Channel) throws {
        // A write to sftp-server after it exits must fail, not end the test run.
        signal(SIGPIPE, SIG_IGN)
        let process = Process()
        let toServer = Pipe()
        let fromServer = Pipe()
        process.executableURL = URL(filePath: Self.path)
        process.arguments = ["-d", folder.path(percentEncoded: false)]
        process.standardInput = toServer
        process.standardOutput = fromServer
        process.standardError = FileHandle.nullDevice
        fromServer.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                // sftp-server has exited: end the channel too.
                handle.readabilityHandler = nil
                channel.close(promise: nil)
                return
            }
            let buffer = channel.allocator.buffer(bytes: data)
            channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
        }
        try process.run()
        self.process = process
        input = toServer.fileHandleForWriting
    }

    /// Passes bytes from the client to sftp-server.
    func send(_ data: Data) {
        try? input.write(contentsOf: data)
    }

    /// Ends sftp-server's input, which makes it exit.
    func stop() {
        try? input.close()
    }
}
