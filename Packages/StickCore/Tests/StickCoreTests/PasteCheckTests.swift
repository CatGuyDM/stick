import StickCore
import Testing

/// The doc's sample block, which has nothing to warn about.
private let sampleBlock = """
    ( set -e
    echo "host: $(hostname)"
    python3 - << 'PY'
    s = 'quotes "double" and \\'single\\', a $dollar and a `backtick`'
    print(s)
    PY
    echo "done"
    )
    """

@Suite("Paste checks")
struct PasteCheckTests {
    @Test("A clean block has nothing to warn about")
    func cleanBlock() {
        #expect(PasteCheck.issues(in: sampleBlock).isEmpty)
    }

    @Test("A block with curly quotes is flagged, with how many")
    func curlyQuotes() {
        #expect(PasteCheck.issues(in: "echo “hello” and ‘bye’") == [.curlyQuotes(count: 4)])
    }

    @Test("Code fences are flagged, and removing them keeps every other line as it was")
    func fencesRemoved() {
        let block = "\n```bash\necho a\necho b\n```\n"
        #expect(PasteCheck.issues(in: block) == [.codeFences])
        #expect(PasteCheck.removingFences(from: block) == "\necho a\necho b\n")
    }

    @Test("A fence in the middle is flagged, but Remove Fences leaves it")
    func middleFenceKept() {
        let block = "echo a\n```\necho b"
        #expect(PasteCheck.issues(in: block) == [.codeFences])
        #expect(PasteCheck.removingFences(from: block) == block)
    }

    @Test("Removing fences keeps Windows line endings as they were")
    func fencesRemovedWithCRLF() {
        #expect(PasteCheck.removingFences(from: "```sh\r\necho hi\r\n```\r\n") == "echo hi\r\n")
    }

    @Test("Windows line endings and lone carriage returns are flagged and fixed")
    func lineEndings() {
        #expect(PasteCheck.issues(in: "echo a\r\necho b\r\n") == [.windowsLineEndings])
        #expect(PasteCheck.fixingLineEndings(in: "echo a\r\necho b\r\n") == "echo a\necho b\n")
        #expect(PasteCheck.fixingLineEndings(in: "a\rb") == "a\nb")
    }

    @Test("Non-breaking spaces are flagged, with how many")
    func nonBreakingSpaces() {
        #expect(PasteCheck.issues(in: "ls\u{00A0}-l\u{202F}~") == [.nonBreakingSpaces(count: 2)])
    }

    @Test("Several issues come in a fixed order")
    func fixedOrder() {
        let block = "```\r\necho “a”\u{00A0}\r\n```"
        #expect(PasteCheck.issues(in: block) == [
            .curlyQuotes(count: 2), .codeFences, .windowsLineEndings, .nonBreakingSpaces(count: 1),
        ])
    }

    @Test("Each message is one paragraph of whole sentences")
    func messages() {
        let issues: [PasteIssue] = [
            .curlyQuotes(count: 1), .curlyQuotes(count: 3), .codeFences, .windowsLineEndings,
            .nonBreakingSpaces(count: 1), .nonBreakingSpaces(count: 2),
        ]
        for issue in issues {
            #expect(!issue.message.contains("\n"))
            #expect(!issue.message.contains("  "))
            #expect(issue.message.hasSuffix("."))
        }
    }
}
