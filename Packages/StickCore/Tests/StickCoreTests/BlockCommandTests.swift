import Foundation
import StickCore
import Testing

/// A line with what shells most often change: both quotes, a dollar sign, a backtick, a
/// backslash, an exclamation mark, a hash, a tab, curly quotes and an accented letter.
private let trickyLine = "\"double\" 'single' $HOME `date` \\n ! # \t “curly” é"

/// A block that prints `trickyLine` through a quoted heredoc, as pasted blocks do.
private let heredocBlock = """
    ( set -e
    cat << 'EOF'
    \(trickyLine)
    EOF
    )
    """

/// The base64 text inside a command, between `printf %s ` and ` | base64 -d`.
private func encodedPart(of command: String) throws -> String {
    let start = try #require(command.range(of: "printf %s "))
    let end = try #require(command.range(of: " | base64 -d"))
    return String(command[start.upperBound..<end.lowerBound])
}

@Suite("Block commands")
struct BlockCommandTests {
    @Test("The block arrives byte for byte")
    func roundTrip() throws {
        let command = try BlockCommand.command(for: heredocBlock)
        let encoded = try encodedPart(of: command)
        let data = try #require(Data(base64Encoded: encoded))
        #expect(String(decoding: data, as: UTF8.self) == heredocBlock)
    }

    @Test("Around the base64, the command is the same for every block")
    func fixedWrapper() throws {
        let command = try BlockCommand.command(for: heredocBlock)
        let encoded = try encodedPart(of: command)
        let wrapper = command.replacingOccurrences(of: encoded, with: "BASE64")
        #expect(wrapper == "bash -c 'S=$(printf %s BASE64 | base64 -d) && exec bash -l -c \"$S\" < /dev/null'")
    }

    @Test("An empty or blank block is refused")
    func emptyRefused() {
        #expect(throws: BlockError.empty) { try BlockCommand.command(for: "") }
        #expect(throws: BlockError.empty) { try BlockCommand.command(for: " \n\t\n") }
    }

    @Test("A block at the size limit is sent, and its command fits in one Linux argument")
    func sizeLimit() throws {
        let largest = String(repeating: "a", count: BlockCommand.maximumSize)
        let command = try BlockCommand.command(for: largest)
        #expect(command.utf8.count < 131_072)
        #expect(throws: BlockError.tooLarge(size: BlockCommand.maximumSize + 1)) {
            try BlockCommand.command(for: largest + "a")
        }
    }

    @Test("The limit counts bytes, not characters")
    func bytesNotCharacters() {
        let accents = String(repeating: "é", count: BlockCommand.maximumSize / 2 + 1)
        #expect(throws: BlockError.tooLarge(size: BlockCommand.maximumSize + 2)) {
            try BlockCommand.command(for: accents)
        }
    }

    @Test("Each message is one paragraph of whole sentences")
    func messages() {
        for error in [BlockError.empty, .tooLarge(size: 123_456)] {
            #expect(!error.message.contains("\n"))
            #expect(!error.message.contains("  "))
            #expect(error.message.hasSuffix("."))
        }
        #expect(BlockError.tooLarge(size: 90_001).message.contains("91 KB"))
    }

    #if os(macOS)
    @Test("On a real shell, the block runs as pasted, with empty input and its own exit status")
    func runsOnRealShell() throws {
        let block = """
            \(heredocBlock)
            cat
            echo "input was empty"
            exit 3
            """
        let home = URL.temporaryDirectory.appending(path: "BlockCommandTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        // /bin/sh stands in for the account's login shell, which runs what the server receives.
        // An empty home folder keeps the Mac's own startup files out of the test.
        let command = try BlockCommand.command(for: block)
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = ["HOME": home.path(percentEncoded: false), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]

        // If the block could read its input, `cat` would print this line.
        let input = Pipe()
        try input.fileHandleForWriting.write(contentsOf: Data("SHOULD-NOT-BE-READ\n".utf8))
        try input.fileHandleForWriting.close()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        try process.run()
        let printed = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()

        #expect(String(decoding: printed, as: UTF8.self) == trickyLine + "\ninput was empty\n")
        #expect(process.terminationStatus == 3)
    }
    #endif
}
