@preconcurrency import Citadel
import CryptoKit
import Foundation
import NIOCore

/// Citadel 0.12.1 predates Swift's concurrency checking, so its client isn't marked
/// `Sendable`. Stick never changes a client after it connects: reconnecting is off
/// (`.never`) and no disconnect handler is set. So one client can serve several tasks
/// at once, each command on its own SSH channel.
extension SSHClient: @retroactive @unchecked Sendable {}

/// Opens the SSH session for one profile and runs commands over it.
///
/// The first command connects: it unlocks the key (Face ID, unless the key is already
/// unlocked), checks the server's host key against the pinned one and logs in. Later
/// commands reuse that session. When the session has dropped, the next command opens a
/// new one first. A command is never sent twice, because nothing should run that the
/// user didn't tap.
public actor ConnectionManager {
    /// Where this manager connects.
    public nonisolated let profile: ConnectionProfile

    private let vault: KeyVault
    private let hostKeys: HostKeyStore
    private let unlockReason: String
    private let connectTimeout: TimeAmount
    private var client: SSHClient?
    private var connecting: Task<SSHClient, any Error>?

    /// - Parameters:
    ///   - profile: the host, port and username to connect with.
    ///   - vault: holds the private key, and asks for Face ID when the key is locked.
    ///   - hostKeys: the pinned host keys that the server's key must match.
    ///   - unlockReason: the words iOS shows when it asks for Face ID.
    ///   - connectTimeout: how long to wait for the server to answer.
    public init(
        profile: ConnectionProfile,
        vault: KeyVault,
        hostKeys: HostKeyStore,
        unlockReason: String = "Unlock your SSH key",
        connectTimeout: Duration = .seconds(15)
    ) {
        self.profile = profile
        self.vault = vault
        self.hostKeys = hostKeys
        self.unlockReason = unlockReason
        let parts = connectTimeout.components
        self.connectTimeout = .nanoseconds(parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000)
    }

    /// Whether a session is open now.
    public var isConnected: Bool {
        client?.isConnected ?? false
    }

    /// Opens a session, unless one is open.
    ///
    /// - Throws: `HostKeyError` when the server's key is new or has changed,
    ///   `KeyStoreError` when the key can't be unlocked, and `ConnectionError` for
    ///   anything else.
    public func connect() async throws {
        _ = try await session()
    }

    /// Runs a command and returns what it printed to standard output.
    ///
    /// Opens a session first when none is open. If the connection drops during the
    /// command, this throws rather than send the command again.
    ///
    /// - Throws: what `connect()` throws, `ConnectionError.commandFailed` for a
    ///   non-zero exit status, and `ConnectionError.disconnected` when the
    ///   connection drops.
    public func run(_ command: String) async throws -> String {
        let client = try await session()
        do {
            let output = try await client.executeCommand(command)
            return String(buffer: output)
        } catch {
            if self.client === client, !client.isConnected {
                self.client = nil
            }
            throw ConnectionError.fromRunning(error, host: profile.host)
        }
    }

    /// Starts a pasted block on the server and returns what it reports, in order.
    ///
    /// Opens a session first when none is open. The block runs as `BlockCommand` sends
    /// it, and the events end with exactly one of `.finished` or `.endedWithoutStatus`.
    /// A block is never sent twice: if the connection drops while it runs, the events
    /// end with `.endedWithoutStatus`, and the next command reconnects.
    ///
    /// - Throws: `BlockError` for a block Stick won't send, before anything connects;
    ///   then what `connect()` throws, and `ConnectionError` when the command can't start.
    public func runBlock(_ block: String) async throws -> AsyncStream<RunEvent> {
        let token = RunToken()
        let command = try BlockCommand.command(for: block, token: token)
        let client = try await session()
        let output: AsyncThrowingStream<ExecCommandOutput, any Error>
        do {
            output = try await client.executeCommandStream(command)
        } catch {
            if self.client === client, !client.isConnected {
                self.client = nil
            }
            throw ConnectionError.fromRunning(error, host: profile.host)
        }

        let host = profile.host
        let dropped = ConnectionError.disconnected(host: HostKeyStore.normalized(host))
        let (events, continuation) = AsyncStream.makeStream(of: RunEvent.self)
        let task = Task {
            var reader = RunReader(token: token)
            var ending: [RunEvent]
            do {
                for try await chunk in output {
                    for event in reader.read(chunk) {
                        continuation.yield(event)
                    }
                }
                ending = reader.end(reportedStatus: nil, reason: client.isConnected ? nil : dropped)
            } catch let failed as SSHClient.CommandFailed {
                ending = reader.end(reportedStatus: failed.exitCode, reason: nil)
            } catch {
                let reason = ConnectionError.fromRunning(error, host: host) as? ConnectionError
                ending = reader.end(reportedStatus: nil, reason: reason ?? dropped)
            }
            for event in ending {
                continuation.yield(event)
            }
            continuation.finish()
        }
        // Leaving the events stops Stick reading them; the block itself runs on until it
        // ends or Stop signals it.
        continuation.onTermination = { _ in task.cancel() }
        return events
    }

    /// Opens an interactive shell in a terminal of `size`, for the Terminal screen.
    ///
    /// Opens a session first when none is open. The shell gets a channel of its own, so
    /// blocks and files keep working beside it. If the connection drops, the session's
    /// events end with `.ended(.dropped)`, and the next command reconnects.
    ///
    /// - Throws: what `connect()` throws, and `ConnectionError` when the channel can't open.
    public func openTerminal(size: TerminalSize) async throws -> TerminalSession {
        let client = try await session()
        do {
            return try await TerminalSession.open(on: client, host: HostKeyStore.normalized(profile.host), size: size)
        } catch {
            if self.client === client, !client.isConnected {
                self.client = nil
            }
            throw error
        }
    }

    /// Opens an SFTP channel on the session, runs `body` with it, then closes the channel.
    ///
    /// Opens a session first when none is open. Each call gets a channel of its own, so
    /// several can run at once over one session. If the connection drops, the next
    /// command reconnects.
    ///
    /// - Throws: what `connect()` throws, `ConnectionError.noSFTP` when the server won't
    ///   start SFTP, `ConnectionError.disconnected` when the connection drops, and
    ///   otherwise what `body` throws.
    func withSFTP<T: Sendable>(_ body: @Sendable (SFTPClient) async throws -> T) async throws -> T {
        let client = try await session()
        let sftp: SFTPClient
        do {
            sftp = try await client.openSFTP()
        } catch {
            throw dropped(client) ?? ConnectionError.noSFTP(host: HostKeyStore.normalized(profile.host))
        }
        let result: T
        do {
            result = try await body(sftp)
        } catch {
            try? await sftp.close()
            if let reason = dropped(client) {
                throw reason
            }
            throw error
        }
        try? await sftp.close()
        return result
    }

    /// Closes the session, if one is open.
    public func disconnect() async {
        guard let client else { return }
        self.client = nil
        try? await client.close()
    }

    /// When `client`'s connection has dropped: forgets the client, so the next command
    /// reconnects, and returns the error to report. `nil` while it is still connected.
    private func dropped(_ client: SSHClient) -> ConnectionError? {
        guard !client.isConnected else { return nil }
        if self.client === client {
            self.client = nil
        }
        return .disconnected(host: HostKeyStore.normalized(profile.host))
    }

    /// The open session, or a new one. Calls made while a session is opening wait for it.
    private func session() async throws -> SSHClient {
        if let client, client.isConnected {
            return client
        }
        client = nil
        if let connecting {
            return try await connecting.value
        }
        let task = Task { try await self.openSession() }
        connecting = task
        defer { connecting = nil }
        let opened = try await task.value
        client = opened
        return opened
    }

    private func openSession() async throws -> SSHClient {
        let rawKey = try await vault.privateKey(reason: unlockReason)
        let privateKey = try Curve25519.Signing.PrivateKey(rawRepresentation: rawKey)
        let validator = HostKeyValidator(store: hostKeys, host: profile.host, port: profile.port)
        do {
            // A new login method each time: Citadel's is used up by one login.
            return try await SSHClient.connect(
                host: profile.host,
                port: profile.port,
                authenticationMethod: .ed25519(username: profile.username, privateKey: privateKey),
                hostKeyValidator: .custom(validator),
                reconnect: .never,
                connectTimeout: connectTimeout
            )
        } catch {
            throw ConnectionError.fromConnecting(error, profile: profile)
        }
    }
}
