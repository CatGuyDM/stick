import StickCore
import Testing

/// Error output as the server sends it: Stick's first line, a warning from the block, a
/// progress line with no line break, and Stick's last line.
private func sampleOutput(_ token: RunToken) -> [UInt8] {
    Array("\(token.text) pgid  4242\nwarning: low disk\n50%\r\(token.text) exit 2\n".utf8)
}

/// What Stick shows of `sampleOutput`.
private let sampleShown = Array("warning: low disk\n50%\r".utf8)

@Suite("Run markers")
struct RunMarkersTests {
    @Test("Stick's lines are read and taken out, and the rest passes through")
    func readsAndRemoves() {
        let token = RunToken()
        var markers = RunMarkers(token: token)
        let shown = markers.filter(sampleOutput(token)) + markers.finish()
        #expect(shown == sampleShown)
        #expect(markers.processGroup == 4242)
        #expect(markers.exitStatus == 2)
    }

    @Test("A line split across two pieces is read, wherever the split falls")
    func everySplit() {
        let token = RunToken()
        let output = sampleOutput(token)
        for split in 0...output.count {
            var markers = RunMarkers(token: token)
            let shown = markers.filter(Array(output[..<split])) + markers.filter(Array(output[split...]))
                + markers.finish()
            #expect(shown == sampleShown, "split at \(split)")
            #expect(markers.processGroup == 4242, "split at \(split)")
            #expect(markers.exitStatus == 2, "split at \(split)")
        }
    }

    @Test("Output that arrives one byte at a time is read the same way")
    func byteByByte() {
        let token = RunToken()
        var markers = RunMarkers(token: token)
        var shown: [UInt8] = []
        for byte in sampleOutput(token) {
            shown += markers.filter([byte])
        }
        shown += markers.finish()
        #expect(shown == sampleShown)
        #expect(markers.exitStatus == 2)
    }

    @Test("Without the last line there's no exit status")
    func noExitStatus() {
        let token = RunToken()
        var markers = RunMarkers(token: token)
        let shown = markers.filter(Array("\(token.text) pgid 77\npartial output".utf8)) + markers.finish()
        #expect(shown == Array("partial output".utf8))
        #expect(markers.processGroup == 77)
        #expect(markers.exitStatus == nil)
    }

    @Test("Bytes held back because they might start a line are shown at the end")
    func heldBytesShown() {
        let token = RunToken()
        var markers = RunMarkers(token: token)
        let start = String(token.text.prefix(4))
        let shown = markers.filter(Array("value \(start)".utf8)) + markers.finish()
        #expect(shown == Array("value \(start)".utf8))
    }

    @Test("Process group 0 or 1 is never taken, since signalling it would reach far more than the block")
    func unsafeGroupIgnored() {
        let token = RunToken()
        var markers = RunMarkers(token: token)
        _ = markers.filter(Array("\(token.text) pgid 1\n\(token.text) pgid 0\n".utf8))
        #expect(markers.processGroup == nil)
    }

    @Test("Another run's lines are left in the output")
    func otherTokenKept() {
        let other = RunToken()
        var markers = RunMarkers(token: RunToken())
        let text = Array("\(other.text) exit 0\n".utf8)
        let shown = markers.filter(text) + markers.finish()
        #expect(shown == text)
        #expect(markers.exitStatus == nil)
    }
}
