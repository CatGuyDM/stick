/// Reads Stick's own lines in a run's error output, and takes them out of it.
///
/// `BlockCommand` has the server print two lines to standard error, each starting with
/// the run's token: the block's process group when it starts, and its exit status when
/// it ends. Pass each piece of error output through `filter(_:)`, which returns what to
/// show without those lines, even when one arrives split across pieces. Call `finish()`
/// once the output has ended, for any bytes still held back.
public struct RunMarkers: Sendable {
    /// The block's process group on the server, once the first line has arrived.
    /// Never 0 or 1, which would signal far more than the block.
    public private(set) var processGroup: Int?
    /// The block's exit status, once the last line has arrived. Still `nil` when the
    /// output has ended means the block didn't report how it ended.
    public private(set) var exitStatus: Int?

    private let marker: [UInt8]
    private var pending: [UInt8] = []

    /// Reads the lines tagged with `token`.
    public init(token: RunToken) {
        marker = Array((token.text + " ").utf8)
    }

    /// Takes the next piece of error output and returns the part to show.
    ///
    /// A few bytes at the end may be held back until the next piece shows whether they
    /// start one of Stick's lines.
    public mutating func filter(_ bytes: [UInt8]) -> [UInt8] {
        pending += bytes
        var shown: [UInt8] = []
        while true {
            guard let start = Self.firstIndex(of: marker, in: pending) else {
                let held = Self.partialMarkerLength(at: pending, marker: marker)
                shown += pending.dropLast(held)
                pending = Array(pending.suffix(held))
                return shown
            }
            shown += pending[..<start]
            guard let end = pending[start...].firstIndex(of: UInt8(ascii: "\n")) else {
                pending = Array(pending[start...])
                return shown
            }
            read(pending[(start + marker.count)..<end])
            pending = Array(pending[(end + 1)...])
        }
    }

    /// Returns the bytes still held back, once the output has ended. An unfinished line
    /// of Stick's own is dropped.
    public mutating func finish() -> [UInt8] {
        defer { pending = [] }
        return Self.firstIndex(of: marker, in: pending) == 0 ? [] : pending
    }

    /// Reads what follows the token on one of Stick's lines, such as `pgid 4242`.
    private mutating func read(_ line: ArraySlice<UInt8>) {
        let words = String(decoding: line, as: UTF8.self).split(separator: " ")
        guard words.count == 2, let value = Int(words[1]) else {
            return
        }
        switch words[0] {
        case "pgid" where value > 1:
            processGroup = value
        case "exit" where (0...255).contains(value):
            exitStatus = value
        default:
            break
        }
    }

    /// Where `marker` first appears in `bytes`, if it does.
    private static func firstIndex(of marker: [UInt8], in bytes: [UInt8]) -> Int? {
        guard bytes.count >= marker.count else {
            return nil
        }
        for start in 0...(bytes.count - marker.count)
        where bytes[start..<(start + marker.count)].elementsEqual(marker) {
            return start
        }
        return nil
    }

    /// How many bytes at the end of `bytes` could be the start of a marker still arriving.
    private static func partialMarkerLength(at bytes: [UInt8], marker: [UInt8]) -> Int {
        var length = min(bytes.count, marker.count - 1)
        while length > 0 {
            if bytes.suffix(length).elementsEqual(marker.prefix(length)) {
                return length
            }
            length -= 1
        }
        return 0
    }
}
