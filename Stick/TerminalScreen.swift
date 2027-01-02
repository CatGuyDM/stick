import StickCore
import SwiftTerm
import SwiftUI
import UIKit

/// SwiftTerm's view already has the three methods the terminal model draws with.
extension TerminalView: TerminalDisplay {}

/// An interactive shell on the cluster: SwiftTerm's terminal, with its key row above the
/// keyboard (Esc, Ctrl, Tab and the arrows), the system Paste button, and a size that
/// follows the phone as it turns.
struct TerminalScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let model = self.model
        let terminal = model.terminal
        VStack(spacing: 0) {
            TerminalContainer(terminal: terminal)
            status(of: terminal)
        }
        .navigationTitle(terminal.title.isEmpty ? "Terminal" : terminal.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                // The system's Paste button reads the clipboard only when tapped, and
                // without the prompt iOS shows when an app reads it on its own.
                PasteButton(payloadType: String.self) { @Sendable strings in
                    let text = strings.first ?? ""
                    Task { @MainActor in
                        terminal.paste(text)
                    }
                }
                .labelStyle(.iconOnly)
                .disabled(terminal.phase != .open)
                Button {
                    hideKeyboard()
                } label: {
                    Label("Hide Keyboard", systemImage: "keyboard.chevron.compact.down")
                }
                Menu {
                    if terminal.isActive {
                        Button("Close Session", role: .destructive) {
                            terminal.close()
                        }
                    } else {
                        Button("New Session") {
                            model.openTerminal()
                        }
                        .disabled(!canOpen)
                    }
                } label: {
                    Label("Session", systemImage: "ellipsis.circle")
                }
            }
        }
        .task {
            if terminal.phase == .idle, canOpen {
                model.openTerminal()
            }
        }
    }

    /// Whether a shell can open: a key is saved and the profile is complete.
    private var canOpen: Bool {
        model.keyInfo != nil && model.profile.isComplete
    }

    /// Hides the keyboard; a tap on the terminal brings it back.
    private func hideKeyboard() {
        _ = UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// What the shell is doing when it isn't simply running, or why it stopped.
    @ViewBuilder
    private func status(of terminal: TerminalModel) -> some View {
        switch terminal.phase {
        case .idle:
            if !canOpen {
                StatusBar {
                    Text("Import your SSH key and set up the connection first.")
                        .foregroundStyle(.secondary)
                }
            }
        case .opening:
            StatusBar {
                ProgressView()
                Text("Opening a shell…")
            }
        case .open:
            EmptyView()
        case .ended(let message):
            StatusBar {
                Label(message, systemImage: "info.circle")
                Spacer()
                Button("New Session") {
                    model.openTerminal()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canOpen)
            }
        case .couldNotOpen(let message):
            StatusBar {
                Label(message, systemImage: "xmark.octagon")
                    .foregroundStyle(Color.red)
                Spacer()
                Button("Try Again") {
                    model.openTerminal()
                }
                .buttonStyle(.bordered)
                .disabled(!canOpen)
            }
        }
    }
}

/// A strip under the terminal.
private struct StatusBar<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 12) {
            content
        }
        .font(.footnote)
        .padding(.horizontal)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }
}

/// SwiftTerm's view in SwiftUI. The terminal model keeps the view, so the screen and its
/// scrollback are still there when the Terminal screen comes back.
private struct TerminalContainer: UIViewRepresentable {
    let terminal: TerminalModel

    func makeUIView(context: Context) -> StickTerminalView {
        let view: StickTerminalView
        if let kept = terminal.display as? StickTerminalView {
            view = kept
        } else {
            view = StickTerminalView(frame: .zero, font: nil, options: TerminalOptions(scrollback: 5_000))
            terminal.display = view
        }
        view.terminalDelegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: StickTerminalView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(terminal: terminal)
    }

    /// Passes what the view reports to the terminal model: typed bytes, the view's size
    /// in characters, and the window title.
    final class Coordinator: NSObject, TerminalViewDelegate {
        let terminal: TerminalModel

        init(terminal: TerminalModel) {
            self.terminal = terminal
        }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            terminal.send(Array(data))
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            terminal.resize(columns: newCols, rows: newRows)
        }

        func setTerminalTitle(source: TerminalView, title: String) {
            terminal.setTitle(title)
        }

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func scrolled(source: TerminalView, position: Double) {}

        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

/// SwiftTerm's view, taking the keyboard as soon as it is on screen.
final class StickTerminalView: TerminalView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            _ = becomeFirstResponder()
        }
    }
}

#Preview {
    NavigationStack {
        TerminalScreen()
    }
    .environment(AppModel(store: InMemoryKeyStore()))
}
