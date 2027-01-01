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
        let command = try BlockCommand.command(for: heredocBlock, token: RunToken())
        let encoded = try encodedPart(of: command)
        let data = try #require(Data(base64Encoded: encoded))
        #expect(String(decoding: data, as: UTF8.self) == heredocBlock)
    }

    @Test("Around the base64 and the token, the command is the same for every block")
    func fixedWrapper() throws {
        let token = RunToken()
        let command = try BlockCommand.command(for: heredocBlock, token: token)
        let encoded = try encodedPart(of: command)
        let wrapper = command
            .replacingOccurrences(of: encoded, with: "BASE64")
            .replacingOccurrences(of: token.text, with: "TOKEN")
        #expect(wrapper == """
            bash -c 'S=$(printf %s BASE64 | base64 -d) || exit; trap : INT TERM; \
            printf "%s pgid %s\\n" TOKEN "$(ps -o pgid= -p $$)" >&2; bash -l -c "$S" < /dev/null; \
            s=$?; printf "%s exit %s\\n" TOKEN "$s" >&2; exit $s'
            """)
    }

    @Test("A token is 16 lowercase hex digits, new for each run")
    func tokens() {
        let token = RunToken()
        #expect(token.text.count == 16)
        #expect(token.text.allSatisfy { "0123456789abcdef".contains($0) })
        #expect(RunToken() != token)
    }

    @Test("An empty or blank block is refused")
    func emptyRefused() {
        #expect(throws: BlockError.empty) { try BlockCommand.command(for: "", token: RunToken()) }
        #expect(throws: BlockError.empty) { try BlockCommand.command(for: " \n\t\n", token: RunToken()) }
    }

    @Test("A block at the size limit is sent, and its command fits in one Linux argument")
    func sizeLimit() throws {
        let largest = String(repeating: "a", count: BlockCommand.maximumSize)
        let command = try BlockCommand.command(for: largest, token: RunToken())
        #expect(command.utf8.count < 131_072)
        #expect(throws: BlockError.tooLarge(size: BlockCommand.maximumSize + 1)) {
            try BlockCommand.command(for: largest + "a", token: RunToken())
        }
    }

    @Test("The limit counts bytes, not characters")
    func bytesNotCharacters() {
        let accents = String(repeating: "é", count: BlockCommand.maximumSize / 2 + 1)
        #expect(throws: BlockError.tooLarge(size: BlockCommand.maximumSize + 2)) {
            try BlockCommand.command(for: accents, token: RunToken())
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
    @Test("On a real shell, the block runs as pasted, with empty input, and reports its exit status")
    func runsOnRealShell() throws {
        let token = RunToken()
        let block = """
            \(heredocBlock)
            cat
            echo "input was empty"
            exit 3
            """
        let command = try BlockCommand.command(for: block, token: token)
        let result = try runOnShell(command)
        var markers = RunMarkers(token: token)
        _ = markers.filter(result.errors)
        _ = markers.finish()

        #expect(result.output == trickyLine + "\ninput was empty\n")
        #expect(markers.exitStatus == 3)
        #expect(markers.processGroup != nil)
        #expect(result.status == 3)
    }

    @Test("On a real shell, a block whose own shell is killed reports 137 instead of looking finished")
    func killedShell() throws {
        let token = RunToken()
        let command = try BlockCommand.command(for: "echo started\nkill -KILL $$\necho never", token: token)
        let result = try runOnShell(command)
        var markers = RunMarkers(token: token)
        _ = markers.filter(result.errors)

        #expect(result.output == "started\n")
        #expect(markers.exitStatus == 137)
    }

    @Test("On a real shell, INT to the block's process group stops it, and the last line still comes")
    func stopsOnInterrupt() throws {
        let token = RunToken()
        let command = try BlockCommand.command(for: "echo started\nsleep 30\necho never", token: token)
        let home = URL.temporaryDirectory.appending(path: "BlockCommandTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        // Job control gives the command a process group of its own, as sshd gives it a
        // session of its own, so the signal can't reach the test runner.
        let process = Process()
        process.executableURL = URL(filePath: "/bin/bash")
        process.arguments = ["-c", "set -m; /bin/sh -c \"$1\" & wait $!", "stick-test", command]
        process.environment = ["HOME": home.path(percentEncoded: false), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()

        var markers = RunMarkers(token: token)
        while markers.processGroup == nil {
            let data = errors.fileHandleForReading.availableData
            if data.isEmpty {
                break
            }
            _ = markers.filter(Array(data))
        }
        var printed = Data()
        while !String(decoding: printed, as: UTF8.self).contains("started") {
            let data = output.fileHandleForReading.availableData
            if data.isEmpty {
                break
            }
            printed += data
        }
        let group = try #require(markers.processGroup)
        try #require(group != Int(getpgrp()))

        let kill = Process()
        kill.executableURL = URL(filePath: "/bin/bash")
        kill.arguments = ["-c", "kill -INT -- -\(group)"]
        try kill.run()
        kill.waitUntilExit()

        let restOfErrors = try errors.fileHandleForReading.readToEnd() ?? Data()
        _ = markers.filter(Array(restOfErrors))
        printed += try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()

        #expect(String(decoding: printed, as: UTF8.self) == "started\n")
        #expect(markers.exitStatus == 130)
    }
    #endif
}

#if os(macOS)
/// Runs `command` with /bin/sh, the way an account's login shell runs what the server
/// receives. An empty home folder keeps the Mac's own startup files out of it.
///
/// Its standard input holds a line that a block able to read its input would print.
private func runOnShell(_ command: String) throws -> (output: String, errors: [UInt8], status: Int32) {
    let home = URL.temporaryDirectory.appending(path: "BlockCommandTests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }

    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", command]
    process.environment = ["HOME": home.path(percentEncoded: false), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]

    let input = Pipe()
    try input.fileHandleForWriting.write(contentsOf: Data("SHOULD-NOT-BE-READ\n".utf8))
    try input.fileHandleForWriting.close()
    let output = Pipe()
    let errors = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = errors

    try process.run()
    let printed = try output.fileHandleForReading.readToEnd() ?? Data()
    let errorBytes = try errors.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()
    return (String(decoding: printed, as: UTF8.self), Array(errorBytes), process.terminationStatus)
}
#endif
