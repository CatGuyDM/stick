import Foundation

/// Why Stick won't send a block. `message` explains it for the Run screen.
public enum BlockError: Error, Equatable, Sendable {
    /// The block holds nothing but spaces and line breaks.
    case empty
    /// The block is longer than `BlockCommand.maximumSize`, in bytes of UTF-8.
    case tooLarge(size: Int)

    /// One or two sentences for the Run screen.
    public var message: String {
        switch self {
        case .empty:
            "The block is empty. Paste the commands to run."
        case .tooLarge(let size):
            """
            This block is \((size + 999) / 1000) KB, and Stick sends blocks of up to \
            \(BlockCommand.maximumSize / 1000) KB. Split it into smaller blocks.
            """
        }
    }
}

/// The random tag on Stick's own lines in one run's error output.
public struct RunToken: Hashable, Sendable {
    /// 16 lowercase hex digits: safe in a shell command without quotes, and too random
    /// to turn up in a block's own output.
    public let text: String

    /// A new random token.
    public init() {
        text = String(format: "%016llx", UInt64.random(in: .min ... .max))
    }
}

/// The SSH command that runs a pasted block on the cluster.
///
/// The block travels inside the command as base64, so every byte arrives as pasted:
/// quotes, dollar signs, backslashes and heredocs need no escaping, whatever shell the
/// account logs in with. On the server, bash decodes the block and hands it to a login
/// shell, `bash -l`, which reads the same startup files as a terminal on the cluster.
/// The block's standard input is empty, so a command in it that reads input, such as
/// `srun` or `ssh`, gets the end of input at once instead of waiting for more.
///
/// Around the block, the command prints two lines of its own to standard error, each
/// starting with the run's token: the block's process group before it starts, which a
/// Stop button can signal, and the block's exit status after it ends. `RunMarkers`
/// reads them and takes them out of what Stick shows. When the last line never comes,
/// the block didn't report how it ended: the connection dropped, or the command was
/// killed first. A separate bash waits for the block, so a block whose own shell is
/// killed still reports, as 128 plus the signal number. That bash also lives through
/// INT and TERM, so when Stop signals the block's process group, the last line still
/// comes: 130 after INT, 143 after TERM.
public enum BlockCommand {
    /// The largest block Stick sends, in bytes of UTF-8.
    ///
    /// The server hands the whole command to the login shell as one argument, and Linux
    /// caps an argument at 128 KiB. Base64 makes the block a third longer, so a block of
    /// this size leaves room to spare.
    public static let maximumSize = 90_000

    /// The command that runs `block` in a login shell on the server, with its two
    /// lines tagged with `token`.
    ///
    /// - Throws: `BlockError.empty` for a block with nothing to run, and
    ///   `BlockError.tooLarge` for one longer than `maximumSize`.
    public static func command(for block: String, token: RunToken) throws -> String {
        guard block.contains(where: { !$0.isWhitespace }) else {
            throw BlockError.empty
        }
        let bytes = Data(block.utf8)
        guard bytes.count <= maximumSize else {
            throw BlockError.tooLarge(size: bytes.count)
        }
        let encoded = bytes.base64EncodedString()
        let tag = token.text
        // The login shell passes the single-quoted script to bash, whichever shell it is.
        // If decoding fails, the script ends with base64's own error and no lines of its own.
        let script = [
            "S=$(printf %s \(encoded) | base64 -d) || exit",
            "trap : INT TERM",
            "printf \"%s pgid %s\\n\" \(tag) \"$(ps -o pgid= -p $$)\" >&2",
            "bash -l -c \"$S\" < /dev/null",
            "s=$?",
            "printf \"%s exit %s\\n\" \(tag) \"$s\" >&2",
            "exit $s",
        ].joined(separator: "; ")
        return "bash -c '\(script)'"
    }
}
