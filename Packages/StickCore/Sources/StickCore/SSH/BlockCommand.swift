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

/// The SSH command that runs a pasted block on the cluster.
///
/// The block travels inside the command as base64, so every byte arrives as pasted:
/// quotes, dollar signs, backslashes and heredocs need no escaping, whatever shell the
/// account logs in with. On the server, bash decodes the block and hands it to a login
/// shell, `bash -l`, which reads the same startup files as a terminal on the cluster.
/// The block's standard input is empty, so a command in it that reads input, such as
/// `srun` or `ssh`, gets the end of input at once instead of waiting for more.
public enum BlockCommand {
    /// The largest block Stick sends, in bytes of UTF-8.
    ///
    /// The server hands the whole command to the login shell as one argument, and Linux
    /// caps an argument at 128 KiB. Base64 makes the block a third longer, so a block of
    /// this size leaves room to spare.
    public static let maximumSize = 90_000

    /// The command that runs `block` in a login shell on the server.
    ///
    /// - Throws: `BlockError.empty` for a block with nothing to run, and
    ///   `BlockError.tooLarge` for one longer than `maximumSize`.
    public static func command(for block: String) throws -> String {
        guard block.contains(where: { !$0.isWhitespace }) else {
            throw BlockError.empty
        }
        let bytes = Data(block.utf8)
        guard bytes.count <= maximumSize else {
            throw BlockError.tooLarge(size: bytes.count)
        }
        let encoded = bytes.base64EncodedString()
        // The login shell passes the single-quoted part to bash, whichever shell it is.
        // If decoding fails, `&&` ends the command with base64's own error instead of
        // running an empty script.
        return "bash -c 'S=$(printf %s \(encoded) | base64 -d) && exec bash -l -c \"$S\" < /dev/null'"
    }
}
