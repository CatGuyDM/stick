@preconcurrency import Citadel
import NIOCore

/// What a running block reports, in the order it happens.
public enum RunEvent: Equatable, Sendable {
    /// The block started. Stop can signal this process group on the server.
    case started(processGroup: Int)
    /// Bytes the block printed to standard output.
    case output([UInt8])
    /// Bytes the block printed to standard error, without Stick's own lines.
    case errorOutput([UInt8])
    /// The block ended with this exit status. Nothing comes after it.
    case finished(exitStatus: Int)
    /// The output ended without an exit status, so the block may not have finished.
    /// `reason` says why when Stick knows, such as a dropped connection; without one,
    /// the block was most likely killed before it could report. Nothing comes after it.
    case endedWithoutStatus(reason: ConnectionError?)
}

/// Turns the output of a block's command into `RunEvent`s.
///
/// Standard output passes straight through. Standard error goes through `RunMarkers`,
/// which reads and takes out the lines the command prints about the block.
struct RunReader {
    private var markers: RunMarkers
    private var startReported = false

    init(token: RunToken) {
        markers = RunMarkers(token: token)
    }

    /// The events for one piece of output.
    mutating func read(_ chunk: ExecCommandOutput) -> [RunEvent] {
        switch chunk {
        case .stdout(let buffer):
            let bytes = Array(buffer.readableBytesView)
            return bytes.isEmpty ? [] : [.output(bytes)]
        case .stderr(let buffer):
            let shown = markers.filter(Array(buffer.readableBytesView))
            var events: [RunEvent] = []
            if !startReported, let group = markers.processGroup {
                startReported = true
                events.append(.started(processGroup: group))
            }
            if !shown.isEmpty {
                events.append(.errorOutput(shown))
            }
            return events
        }
    }

    /// The last events, once the output has ended.
    ///
    /// - Parameters:
    ///   - reportedStatus: the exit status the server sent, if any. The block's own last
    ///     line wins over it; it counts only when the block never printed one, such as
    ///     when the server couldn't decode the block at all.
    ///   - reason: why the output ended early, if Stick knows.
    mutating func end(reportedStatus: Int?, reason: ConnectionError?) -> [RunEvent] {
        var events: [RunEvent] = []
        let rest = markers.finish()
        if !rest.isEmpty {
            events.append(.errorOutput(rest))
        }
        if let status = markers.exitStatus ?? reportedStatus {
            events.append(.finished(exitStatus: status))
        } else {
            events.append(.endedWithoutStatus(reason: reason))
        }
        return events
    }
}
