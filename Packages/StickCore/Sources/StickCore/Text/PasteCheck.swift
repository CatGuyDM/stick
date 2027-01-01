/// Something in a pasted block that could change what runs, found before it runs.
public enum PasteIssue: Hashable, Sendable {
    /// Curly quotes, such as “ and ’, which the shell doesn't read as quotes.
    case curlyQuotes(count: Int)
    /// A Markdown code fence line, such as ```bash, left over from copying a code block.
    case codeFences
    /// Windows line endings, whose carriage returns bash reads as part of each command.
    case windowsLineEndings
    /// Non-breaking spaces, which look like spaces but don't separate words for the shell.
    case nonBreakingSpaces(count: Int)

    /// One or two sentences for the Run screen.
    public var message: String {
        switch self {
        case .curlyQuotes(1):
            "1 curly quote. If it’s meant to quote something, the shell won’t read it as a quote."
        case .curlyQuotes(let count):
            "\(count) curly quotes. If one is meant to quote something, the shell won’t read it as a quote."
        case .codeFences:
            "A Markdown code fence (```) is in the block, and the shell would try to run it."
        case .windowsLineEndings:
            "The block has Windows line endings, and bash would read each line’s carriage return as part of it."
        case .nonBreakingSpaces(1):
            "1 non-breaking space. It looks like a space, but the shell doesn’t treat it as one."
        case .nonBreakingSpaces(let count):
            "\(count) non-breaking spaces. They look like spaces, but the shell doesn’t treat them as spaces."
        }
    }
}

/// Checks a pasted block for text that copying brings in and the shell misreads, and
/// fixes what can be fixed safely: code fences around the block, and line endings.
public enum PasteCheck {
    private static let curlyQuotes: Set<Unicode.Scalar> = ["\u{201C}", "\u{201D}", "\u{2018}", "\u{2019}"]
    private static let nonBreakingSpaces: Set<Unicode.Scalar> = ["\u{00A0}", "\u{202F}"]

    /// What in `block` could change what runs, in a fixed order.
    public static func issues(in block: String) -> [PasteIssue] {
        var issues: [PasteIssue] = []
        let quotes = block.unicodeScalars.filter { curlyQuotes.contains($0) }.count
        if quotes > 0 {
            issues.append(.curlyQuotes(count: quotes))
        }
        let text = block[...]
        if lineRanges(of: text).contains(where: { isFence(text[$0]) }) {
            issues.append(.codeFences)
        }
        if block.unicodeScalars.contains("\r") {
            issues.append(.windowsLineEndings)
        }
        let spaces = block.unicodeScalars.filter { nonBreakingSpaces.contains($0) }.count
        if spaces > 0 {
            issues.append(.nonBreakingSpaces(count: spaces))
        }
        return issues
    }

    /// `block` without the code fences around it: a fence on its first line that isn't
    /// blank, and one on its last. A fence anywhere else stays, since it may belong to
    /// the block, such as a heredoc that writes Markdown.
    public static func removingFences(from block: String) -> String {
        let text = block[...]
        let ranges = lineRanges(of: text)
        let written = ranges.indices.filter { !text[ranges[$0]].allSatisfy(\.isWhitespace) }
        guard let first = written.first, let last = written.last else {
            return block
        }
        let dropFirst = isFence(text[ranges[first]])
        let dropLast = last != first && isFence(text[ranges[last]])
        var result = ""
        for (index, range) in ranges.enumerated() {
            if (dropFirst && index == first) || (dropLast && index == last) {
                continue
            }
            result += text[range]
            if range.upperBound < text.endIndex {
                result.append(text[range.upperBound])
            }
        }
        return result
    }

    /// `block` with its Windows line endings, and any lone carriage returns, turned into
    /// plain line breaks.
    public static func fixingLineEndings(in block: String) -> String {
        let scalars = Array(block.unicodeScalars)
        var fixed = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            if scalars[index] == "\r" {
                fixed.append("\n")
                if index + 1 < scalars.count, scalars[index + 1] == "\n" {
                    index += 1
                }
            } else {
                fixed.append(scalars[index])
            }
            index += 1
        }
        return String(fixed)
    }

    /// Whether a line is a Markdown code fence: three backticks, and at most a language
    /// name after them, such as `bash` or `python`.
    static func isFence(_ line: Substring) -> Bool {
        let trimmed = line.drop(while: \.isWhitespace)
        guard trimmed.hasPrefix("```") else {
            return false
        }
        return trimmed.dropFirst(3).allSatisfy {
            $0.isLetter || $0.isNumber || $0.isWhitespace || "+-_.".contains($0)
        }
    }

    /// The range of each line of `text`, without its line break. A line break is `\n`,
    /// `\r\n` or `\r`.
    private static func lineRanges(of text: Substring) -> [Range<Substring.Index>] {
        var ranges: [Range<Substring.Index>] = []
        var start = text.startIndex
        while true {
            let end = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
            ranges.append(start..<end)
            guard end < text.endIndex else {
                return ranges
            }
            start = text.index(after: end)
        }
    }
}
