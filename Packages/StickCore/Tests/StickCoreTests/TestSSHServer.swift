import CryptoKit
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSH
import StickCore
import Testing

/// A small SSH server on 127.0.0.1 for the connection tests.
///
/// It is written straight on NIOSSH, so every reply comes in a fixed order: standard
/// output, standard error, the exit status if there is one, then the end of the channel.
/// It accepts one client key and answers each command from `reply` or `answer`.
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

    /// Starts a server that lets in only `acceptedKey` and answers with `answer`.
    static func start(
        acceptedKey: SSHPublicKey,
        answer: @escaping @Sendable (String) -> Answer
    ) async throws -> TestSSHServer {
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
                                let handler = CommandReplier(answer: answer) { command in
                                    state.withLockedValue { $0.commands.append(command) }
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

/// Answers one exec request on an SSH channel: output, errors, exit status, then close.
/// Refuses subsystems such as SFTP, as a server without them does.
private final class CommandReplier: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundOut = SSHChannelData

    private let answer: @Sendable (String) -> TestSSHServer.Answer
    private let record: @Sendable (String) -> Void

    init(
        answer: @escaping @Sendable (String) -> TestSSHServer.Answer,
        record: @escaping @Sendable (String) -> Void
    ) {
        self.answer = answer
        self.record = record
    }

    func handlerAdded(context: ChannelHandlerContext) {
        context.channel.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).whenFailure { _ in }
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let subsystem = event as? SSHChannelRequestEvent.SubsystemRequest {
            if subsystem.wantReply {
                context.channel.triggerUserOutboundEvent(ChannelFailureEvent(), promise: nil)
            }
            context.channel.close(promise: nil)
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
}
