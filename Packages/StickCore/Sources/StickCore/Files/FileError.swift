@preconcurrency import Citadel
import Foundation

/// Why a file operation on the cluster failed. `message` explains it for the screen.
public enum FileError: Error, Equatable, Sendable {
    /// Nothing exists at the path.
    case notFound(path: String)
    /// The user's account isn't allowed to do this with the path.
    case permissionDenied(path: String)
    /// The path is a file, where a folder was needed.
    case notAFolder(path: String)
    /// The path is a folder or something else, where a file was needed.
    case notAFile(path: String)
    /// Something already has the name a new file was to take.
    case alreadyExists(path: String)
    /// The server refused for another reason, given in its own words.
    case failed(path: String, detail: String)

    /// One or two sentences for the screen.
    public var message: String {
        switch self {
        case .notFound(let path):
            "\(path) doesn’t exist on the cluster."
        case .permissionDenied(let path):
            "Your account doesn’t have permission for \(path)."
        case .notAFolder(let path):
            "\(path) is a file, not a folder."
        case .notAFile(let path):
            "\(path) isn’t a file."
        case .alreadyExists(let path):
            "\(path) already exists on the cluster."
        case .failed(let path, let detail):
            "The cluster reported a problem with \(path): \(detail.hasSuffix(".") ? String(detail.dropLast()) : detail)."
        }
    }
}

extension FileError {
    /// Explains an error from an SFTP request about `path`. Errors that aren't about
    /// the path, such as a dropped connection, pass through unchanged.
    static func from(_ error: any Error, path: String) -> any Error {
        switch error {
        case let status as SFTPMessage.Status:
            return explaining(status, path: path)
        case SFTPError.errorStatus(let status):
            return explaining(status, path: path)
        default:
            return error
        }
    }

    private static func explaining(_ status: SFTPMessage.Status, path: String) -> FileError {
        switch status.errorCode {
        case .noSuchFile:
            return .notFound(path: path)
        case .permissionDenied:
            return .permissionDenied(path: path)
        default:
            let detail = status.message.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed(path: path, detail: detail.isEmpty ? status.errorCode.debugDescription : detail)
        }
    }
}
