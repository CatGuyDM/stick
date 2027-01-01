import NIOCore
import NIOSSH

/// Checks a server's host key against the pinned keys during the SSH handshake.
///
/// The SSH library hands over the key and waits for a yes or no on the promise. A key
/// that fails the check stops the handshake with the store's `HostKeyError`, which
/// reaches the caller of `connect` unchanged, so the screen can ask the user to trust a
/// first connection's key or warn about a changed one.
struct HostKeyValidator: NIOSSHClientServerAuthenticationDelegate, Sendable {
    let store: HostKeyStore
    let host: String
    let port: Int

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let line = String(openSSHPublicKey: hostKey)
        validationCompletePromise.completeWithTask { [store, host, port] in
            guard let key = SSHPublicKey(line: line) else {
                throw ConnectionError.uncheckableHostKey(host: HostKeyStore.normalized(host))
            }
            try await store.verify(key, host: host, port: port)
        }
    }
}
