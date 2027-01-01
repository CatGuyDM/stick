import Foundation
import StickCore

/// A file picked for the cluster: on its way, there, or stopped.
struct UploadItem: Identifiable, Equatable {
    /// Where the upload has got to.
    enum Status: Equatable {
        /// Bytes are going, and `fraction` of the file has gone.
        case sending(fraction: Double)
        /// The file arrived.
        case finished(UploadResult)
        /// The folder already has a file of that name, so nothing was sent.
        case exists
        /// The upload stopped, for the reason given.
        case failed(message: String)
    }

    let id = UUID()
    /// The file's name, here and on the cluster.
    let name: String
    /// The folder it goes to, as an absolute path on the files host.
    let folder: String
    /// Stick's own copy of the file, kept until it has arrived, or `nil` when the
    /// picked file couldn't be read.
    let localCopy: URL?
    var status: Status

    /// Whether bytes are going now.
    var isSending: Bool {
        if case .sending = status {
            return true
        }
        return false
    }
}
