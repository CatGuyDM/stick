import Foundation
import Observation
import StickCore

/// What the terminal model draws on: SwiftTerm's view in the app, a stand-in in tests.
/// SwiftTerm's `TerminalView` already has these three methods.
@MainActor
protocol TerminalDisplay: AnyObject {
    /// Draws bytes the shell printed.
    func feed(byteArray: ArraySlice<UInt8>)
    /// Draws text from Stick itself, such as the reset before a new shell.
    func feed(text: String)
    /// Sends text to the shell as a paste, bracketed when the program asked for that.
    func pasteText(_ text: String)
}

/// The Terminal screen's shell: opening it, what it prints, what is typed, and how it
/// ended.
///
/// Like the Run screen's block, the shell outlives the screen: leaving the Terminal screen
/// keeps it running, and coming back shows it as it is.
@Observable
final class TerminalModel {
    /// What the shell is doing, or how it ended.
    enum Phase: Equatable {
        /// No shell has been opened yet.
        case idle
        /// Stick is connecting and asking for a shell.
        case opening
        /// The shell is running.
        case open
        /// The shell ended, for the reason in `message`.
        case ended(message: String)
        /// The shell couldn't open, for the reason in `message`.
        case couldNotOpen(message: String)
    }

    /// RIS, which resets the terminal: a new shell starts on a clear screen, in normal modes,
    /// even if the last one ended inside a program such as less.
    static let reset = "\u{1b}c"

    /// What the shell is doing, or how it ended.
    private(set) var phase = Phase.idle

    /// The window title the shell set last, such as `user@host:~`, or empty.
    private(set) var title = ""

    /// Where the shell's output is drawn. The Terminal screen sets it to its terminal view,
    /// which the model keeps, so the screen and its scrollback survive leaving the screen.
    @ObservationIgnored var display: (any TerminalDisplay)?

    /// The terminal's size, as the view reported it last.
    @ObservationIgnored private(set) var size = TerminalSize.standard

    @ObservationIgnored private var session: TerminalSession?

    /// Whether a shell is opening or open, so no other can start.
    var isActive: Bool {
        phase == .opening || phase == .open
    }

    /// Opens a shell over `connection` and follows it, unless one is opening or open.
    /// A shell after an earlier one starts on a reset terminal.
    func open(on connection: ConnectionManager) {
        guard !isActive else { return }
        if phase != .idle {
            display?.feed(text: Self.reset)
        }
        phase = .opening
        title = ""
        Task {
            await self.run(on: connection)
        }
    }

    /// Opens the shell, then follows it until it ends.
    func run(on connection: ConnectionManager) async {
        phase = .opening
        let requested = size
        do {
            let session = try await connection.openTerminal(size: requested)
            self.session = session
            phase = .open
            // The view may have been laid out while the shell opened.
            if size != requested {
                session.resize(to: size)
            }
            await follow(session.events)
        } catch {
            phase = .couldNotOpen(message: Self.message(for: error))
        }
        session = nil
    }

    /// Takes a session's events in order: its output for the display, then how it ended.
    func follow(_ events: AsyncStream<TerminalSession.Event>) async {
        for await event in events {
            switch event {
            case .output(let bytes):
                display?.feed(byteArray: bytes[...])
            case .ended(let ending):
                phase = .ended(message: ending.message)
            }
        }
        if isActive {
            phase = .ended(message: TerminalSession.Ending.closed.message)
        }
    }

    /// Sends typed bytes to the shell.
    func send(_ bytes: [UInt8]) {
        session?.write(bytes)
    }

    /// Pastes text into the shell while it runs. The display sends it back through `send`,
    /// bracketed when the program asked for that, so a shell doesn't run a pasted line
    /// before Return.
    func paste(_ text: String) {
        guard phase == .open, !text.isEmpty else { return }
        display?.pasteText(text)
    }

    /// Keeps the view's new size, and tells the shell.
    func resize(columns: Int, rows: Int) {
        let newSize = TerminalSize(columns: columns, rows: rows)
        guard newSize != size else { return }
        size = newSize
        session?.resize(to: newSize)
    }

    /// Keeps the window title the shell set.
    func setTitle(_ text: String) {
        title = text
    }

    /// Ends the shell. The phase moves to `.ended` once the session reports it.
    func close() {
        session?.close()
    }

    /// One or two sentences for an error that kept the shell from opening.
    static func message(for error: any Error) -> String {
        if let error = error as? HostKeyError {
            if case .firstConnection = error {
                return "Stick hasn’t checked this cluster’s host key yet. Open Connection and run hostname first."
            }
            return error.message + " Open Connection to review it."
        }
        return AppModel.message(for: error)
    }
}
