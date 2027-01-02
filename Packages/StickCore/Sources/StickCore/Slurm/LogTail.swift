import Foundation

/// The end of a job's log, as the job's screen shows it.
///
/// Training logs redraw progress bars in place with carriage returns and colour them with
/// terminal codes, so a raw tail is one very long line of escape codes. Each line here is
/// what a terminal would show for it instead: only the last drawing of a progress bar,
/// and no codes.
public struct LogTail: Hashable, Sendable {
    /// How many bytes from the end of the file Stick reads: 64 KiB.
    public static let byteLimit = 65_536
    /// How many lines Stick keeps from those bytes.
    public static let lineLimit = 200
    /// How many characters of one line Stick keeps.
    public static let maximumLineLength = 2_000

    /// The file on the cluster.
    public let path: String
    /// The file's size in bytes, when it was read.
    public let size: Int
    /// The last lines, oldest first.
    public let lines: [String]
    /// Whether the file holds more than `lines`.
    public let isPartial: Bool

    public init(path: String, size: Int, lines: [String], isPartial: Bool) {
        self.path = path
        self.size = size
        self.lines = lines
        self.isPartial = isPartial
    }

    /// The lines as one text, for copying.
    public var text: String {
        lines.joined(separator: "\n")
    }

    /// Reads what `command(path:)` printed: the file's size on the first line, then its
    /// last bytes. When the file is longer than what came, the first line, cut off by the
    /// byte limit, is dropped. `nil` when the first line isn't a size.
    public static func parse(_ output: [UInt8], path: String, lineLimit: Int = LogTail.lineLimit) -> LogTail? {
        guard let newline = output.firstIndex(of: 0x0A) else { return nil }
        let sizeText = String(decoding: output[..<newline], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        guard let size = Int(sizeText), size >= 0 else { return nil }
        var content = output[(newline + 1)...]
        let cut = size > content.count
        if cut, let firstBreak = content.firstIndex(of: 0x0A) {
            content = content[(firstBreak + 1)...]
        }
        var pieces = content.split(separator: 0x0A, omittingEmptySubsequences: false)
        if pieces.last?.isEmpty == true {
            pieces.removeLast()
        }
        let kept = pieces.suffix(max(0, lineLimit))
        return LogTail(
            path: path,
            size: size,
            lines: kept.map { cleaned(String(decoding: $0, as: UTF8.self)) },
            isPartial: cut || kept.count < pieces.count
        )
    }

    /// One line as a terminal would show it: a carriage return starts writing over the
    /// line again, a backspace steps back, a tab moves to the next multiple of eight,
    /// `ESC [ K` erases, and other terminal codes and control characters are dropped.
    static func cleaned(_ line: String) -> String {
        let scalars = Array(line.unicodeScalars)
        var cells: [Unicode.Scalar] = []
        var column = 0

        func put(_ scalar: Unicode.Scalar) {
            while cells.count < column {
                cells.append(" ")
            }
            if column < cells.count {
                cells[column] = scalar
            } else {
                cells.append(scalar)
            }
            column += 1
        }

        func erase(_ parameter: String) {
            switch parameter {
            case "", "0":
                if column < cells.count {
                    cells.removeSubrange(column...)
                }
            case "1":
                for index in 0..<min(column + 1, cells.count) {
                    cells[index] = " "
                }
            case "2":
                cells = cells.map { _ in " " }
            default:
                break
            }
        }

        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            switch scalar.value {
            case 0x1B:
                guard index < scalars.count else { break }
                switch scalars[index] {
                case "[":
                    // Parameters, then a final character from @ to ~.
                    var end = index + 1
                    while end < scalars.count, !(0x40...0x7E).contains(scalars[end].value) {
                        end += 1
                    }
                    if end < scalars.count, scalars[end] == "K" {
                        var parameter = String.UnicodeScalarView()
                        parameter.append(contentsOf: scalars[(index + 1)..<end])
                        erase(String(parameter))
                    }
                    index = min(end + 1, scalars.count)
                case "]", "P", "X", "^", "_":
                    // A string that runs to BEL or to ESC \.
                    var end = index + 1
                    while end < scalars.count {
                        if scalars[end].value == 0x07 {
                            end += 1
                            break
                        }
                        if scalars[end].value == 0x1B, end + 1 < scalars.count, scalars[end + 1] == "\\" {
                            end += 2
                            break
                        }
                        end += 1
                    }
                    index = end
                case "(", ")", "*", "+", "-", ".", "/":
                    // A character set: one more character follows.
                    index = min(index + 2, scalars.count)
                default:
                    index += 1
                }
            case 0x0D:
                column = 0
            case 0x08:
                column = max(0, column - 1)
            case 0x09:
                let stop = (column / 8 + 1) * 8
                while column < stop {
                    put(" ")
                }
            case 0x00..<0x20, 0x7F, 0x80..<0xA0:
                break
            default:
                put(scalar)
            }
        }

        while cells.last == " " {
            cells.removeLast()
        }
        var text = String.UnicodeScalarView()
        text.append(contentsOf: cells.prefix(maximumLineLength))
        return cells.count > maximumLineLength ? String(text) + "…" : String(text)
    }
}
