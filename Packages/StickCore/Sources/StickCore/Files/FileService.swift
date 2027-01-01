@preconcurrency import Citadel
import CryptoKit
import Foundation
import NIOCore

/// Moves files to and from the cluster over SFTP, on one connection's session.
///
/// Give it the connection for the profile's files host: a cluster's transfer node, or
/// the login host when the cluster has none. Paths may be absolute, or relative to the
/// folder SFTP starts in, and `~` stands for that folder.
public struct FileService: Sendable {
    /// How many bytes an upload reads and sends at a time, between progress reports.
    static let chunkSize = 128 * 1024

    /// The session files move over.
    public let connection: ConnectionManager

    public init(connection: ConnectionManager) {
        self.connection = connection
    }

    /// The folder SFTP starts in, as an absolute path: the home folder on most servers.
    /// A quick check that files can move.
    ///
    /// Opens a session first when none is open, which asks for Face ID when the key is
    /// locked.
    ///
    /// - Throws: what `ConnectionManager.connect()` throws, `ConnectionError.noSFTP`
    ///   when the server won't start SFTP, and `ConnectionError.disconnected` when the
    ///   connection drops.
    public func homeFolder() async throws -> String {
        try await connection.withSFTP { sftp in
            try await sftp.getRealPath(atPath: ".")
        }
    }

    /// The folder at `path` and its entries. Links are followed, to tell what each
    /// one leads to.
    ///
    /// - Throws: `FileError` when the folder can't be listed, with `path` as given,
    ///   and otherwise what `homeFolder()` throws.
    public func list(_ path: String) async throws -> RemoteFolder {
        let request = RemotePath.sftpPath(path)
        return try await connection.withSFTP { sftp in
            do {
                let folder = try await sftp.getRealPath(atPath: request)
                let attributes = try await sftp.getAttributes(at: folder)
                guard FileMode.kind(attributes.permissions) == .folder else {
                    throw FileError.notAFolder(path: path)
                }
                let names = try await sftp.listDirectory(atPath: folder)
                var entries: [RemoteEntry] = []
                for component in names.flatMap(\.components) {
                    let name = component.filename
                    guard name != ".", name != ".." else { continue }
                    let entryPath = RemotePath.join(folder, name)
                    let isLink = FileMode.isLink(component.attributes.permissions)
                    var shown = component.attributes
                    if isLink {
                        // What the link leads to; nothing, when it leads nowhere.
                        shown = (try? await sftp.getAttributes(at: entryPath)) ?? SFTPFileAttributes()
                    }
                    entries.append(RemoteEntry(
                        name: name,
                        path: entryPath,
                        kind: FileMode.kind(shown.permissions),
                        isLink: isLink,
                        size: shown.size,
                        modified: shown.accessModificationTime?.modificationTime
                    ))
                }
                return RemoteFolder(path: folder, entries: entries)
            } catch {
                throw FileError.from(error, path: path)
            }
        }
    }

    /// Uploads a local file into `folder`, under `name` or the file's own name.
    ///
    /// The bytes go to a hidden file in that folder first, which takes the real name once
    /// it is complete, so a dropped connection never leaves half a file under the real
    /// name. A file that already has the name is replaced only when `replacing` is true,
    /// and the folder is checked before any bytes are sent.
    ///
    /// - Parameters:
    ///   - localFile: the file to send, which Stick must be able to read.
    ///   - folder: where it goes: an absolute path, one inside the home folder, or `~`.
    ///   - name: the name it gets there, or `nil` for the file's own name.
    ///   - replacing: whether to replace a file that already has the name.
    ///   - progress: told how many bytes have gone, after each chunk.
    /// - Returns: where the file went, its size, and the SHA-256 of the bytes sent.
    /// - Throws: `FileError.alreadyExists` when the name is taken and `replacing` is false,
    ///   other `FileError`s, `CancellationError` when the task is cancelled, and what
    ///   `homeFolder()` throws.
    public func upload(
        _ localFile: URL,
        to folder: String,
        as name: String? = nil,
        replacing: Bool = false,
        progress: @escaping @Sendable (TransferProgress) -> Void = { _ in }
    ) async throws -> UploadResult {
        let fileName = name ?? localFile.lastPathComponent
        let values = try localFile.resourceValues(forKeys: [.fileSizeKey])
        let total = Int64(values.fileSize ?? 0)
        let request = RemotePath.sftpPath(folder)
        return try await connection.withSFTP { sftp in
            let target: String
            do {
                let resolved = try await sftp.getRealPath(atPath: request)
                let attributes = try await sftp.getAttributes(at: resolved)
                guard FileMode.kind(attributes.permissions) == .folder else {
                    throw FileError.notAFolder(path: folder)
                }
                target = RemotePath.join(resolved, fileName)
            } catch {
                throw FileError.from(error, path: folder)
            }
            let exists = (try? await sftp.getAttributes(at: target)) != nil
            if exists, !replacing {
                throw FileError.alreadyExists(path: target)
            }
            let partial = RemotePath.join(
                RemotePath.parent(of: target),
                "." + fileName + "." + UUID().uuidString.prefix(8).lowercased() + ".part"
            )
            do {
                let sent = try await Self.send(localFile, to: partial, total: total, over: sftp, progress: progress)
                if exists {
                    try await sftp.remove(at: target)
                }
                try await sftp.rename(at: partial, to: target)
                return UploadResult(path: target, size: sent.size, sha256: sent.sha256)
            } catch {
                try? await sftp.remove(at: partial)
                if error is CancellationError {
                    throw error
                }
                throw FileError.from(error, path: target)
            }
        }
    }

    /// Sends a local file to a new remote file at `path`, a chunk at a time, and returns
    /// how many bytes went and their SHA-256.
    private static func send(
        _ localFile: URL,
        to path: String,
        total: Int64,
        over sftp: SFTPClient,
        progress: @Sendable (TransferProgress) -> Void
    ) async throws -> (size: Int64, sha256: String) {
        let input = try FileHandle(forReadingFrom: localFile)
        defer { try? input.close() }
        let file = try await sftp.openFile(filePath: path, flags: [.write, .create, .forceCreate])
        do {
            var hasher = SHA256()
            var offset: UInt64 = 0
            progress(TransferProgress(done: 0, total: total))
            while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
                try Task.checkCancellation()
                try await file.write(ByteBufferAllocator().buffer(bytes: chunk), at: offset)
                hasher.update(data: chunk)
                offset += UInt64(chunk.count)
                let done = Int64(offset)
                progress(TransferProgress(done: done, total: max(total, done)))
            }
            try await file.close()
            return (Int64(offset), hex(hasher.finalize()))
        } catch {
            try? await file.close()
            throw error
        }
    }

    /// Downloads the file at `path` into `folder` on the phone, under the name `path`
    /// ends with, replacing a file of that name there.
    ///
    /// - Parameters:
    ///   - path: the file: an absolute path, or one inside the home folder. A link is
    ///     followed to the file it leads to.
    ///   - folder: an existing folder on the phone.
    ///   - progress: told how many bytes have arrived, after each chunk.
    /// - Returns: the file on the phone, its size, and the SHA-256 of the bytes received.
    /// - Throws: `FileError.notAFile` for a folder, other `FileError`s, `CancellationError`
    ///   when the task is cancelled, and what `homeFolder()` throws. Nothing is left on
    ///   the phone when it fails.
    public func download(
        _ path: String,
        into folder: URL,
        progress: @escaping @Sendable (TransferProgress) -> Void = { _ in }
    ) async throws -> DownloadResult {
        let request = RemotePath.sftpPath(path)
        let local = folder.appending(path: RemotePath.name(of: path))
        return try await connection.withSFTP { sftp in
            let remote: String
            let total: Int64
            do {
                remote = try await sftp.getRealPath(atPath: request)
                let attributes = try await sftp.getAttributes(at: remote)
                guard FileMode.kind(attributes.permissions) == .file else {
                    throw FileError.notAFile(path: path)
                }
                total = Int64(attributes.size ?? 0)
            } catch {
                throw FileError.from(error, path: path)
            }
            do {
                let received = try await Self.receive(remote, to: local, total: total, over: sftp, progress: progress)
                return DownloadResult(file: local, size: received.size, sha256: received.sha256)
            } catch {
                try? FileManager.default.removeItem(at: local)
                if error is CancellationError {
                    throw error
                }
                throw FileError.from(error, path: path)
            }
        }
    }

    /// Copies the remote file at `path` into a new local file, a chunk at a time, and
    /// returns how many bytes came and their SHA-256.
    private static func receive(
        _ path: String,
        to local: URL,
        total: Int64,
        over sftp: SFTPClient,
        progress: @Sendable (TransferProgress) -> Void
    ) async throws -> (size: Int64, sha256: String) {
        guard FileManager.default.createFile(atPath: local.path(percentEncoded: false), contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: local)
        defer { try? output.close() }
        let file = try await sftp.openFile(filePath: path, flags: .read)
        do {
            var hasher = SHA256()
            var offset: UInt64 = 0
            progress(TransferProgress(done: 0, total: total))
            while true {
                try Task.checkCancellation()
                let buffer = try await file.read(from: offset, length: UInt32(chunkSize))
                guard buffer.readableBytes > 0 else { break }
                let bytes = Data(buffer.readableBytesView)
                try output.write(contentsOf: bytes)
                hasher.update(data: bytes)
                offset += UInt64(bytes.count)
                let done = Int64(offset)
                progress(TransferProgress(done: done, total: max(total, done)))
            }
            try await file.close()
            return (Int64(offset), hex(hasher.finalize()))
        } catch {
            try? await file.close()
            throw error
        }
    }

    /// A digest as lowercase hex digits, as `sha256sum` prints it.
    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
