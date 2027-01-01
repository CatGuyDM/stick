import StickCore
import SwiftUI
import UIKit

/// Paste a block, run it on the cluster, watch what it prints, stop it, copy the output.
struct RunView: View {
    /// Which copy button was tapped last, to label it Copied.
    private enum Copied {
        case output
        case report
    }

    @Environment(AppModel.self) private var model
    @State private var copied: Copied?
    @State private var showingHistory = false

    var body: some View {
        let model = self.model
        let run = model.blockRun
        let issues = run.issues
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                ScrollView {
                    Text(run.block.isEmpty ? "Copy a block, then tap Paste." : run.block)
                        .font(.caption.monospaced())
                        .foregroundStyle(run.block.isEmpty ? Color.secondary : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 140)
            } label: {
                Text("Block")
            }

            if !issues.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(issues, id: \.self) { issue in
                        Label(issue.message, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(Color.orange)
                    }
                    HStack {
                        if issues.contains(.codeFences) {
                            Button("Remove Fences") { run.removeFences() }
                        }
                        if issues.contains(.windowsLineEndings) {
                            Button("Fix Line Endings") { run.fixLineEndings() }
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(run.isActive)
                }
            }

            HStack {
                // The system's Paste button reads the clipboard only when tapped, and
                // without the prompt iOS shows when an app reads it on its own.
                PasteButton(payloadType: String.self) { @Sendable strings in
                    let text = strings.first ?? ""
                    Task { @MainActor in
                        run.setBlock(text)
                    }
                }
                .disabled(run.isActive)
                Spacer()
                if run.phase == .running, run.processGroup != nil {
                    Button("Stop", role: .destructive) {
                        Task { await run.stop(on: model.connection) }
                    }
                    .buttonStyle(.bordered)
                }
                Button("Run") {
                    Task { await model.runBlock() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(run.isActive || run.block.isEmpty || model.keyInfo == nil || !model.profile.isComplete)
            }

            status(of: run)

            GroupBox {
                ScrollView {
                    Text(Self.styled(run.output))
                        .font(.caption.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .defaultScrollAnchor(.bottom)
            } label: {
                Text("Output")
            }

            HStack {
                Button(copied == .output ? "Copied" : "Copy Output") {
                    UIPasteboard.general.string = run.output
                    copied = .output
                }
                .disabled(run.output.isEmpty)
                Button(copied == .report ? "Copied" : "Copy with Status") {
                    UIPasteboard.general.string = run.report
                    copied = .report
                }
                .disabled(run.report == nil)
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .navigationTitle("Run")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingHistory = true
                } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
            }
        }
        .sheet(isPresented: $showingHistory) {
            NavigationStack {
                HistoryView()
            }
            .environment(model)
        }
        .onChange(of: run.output) {
            copied = nil
        }
    }

    /// The output with each line that starts with `STOP:` in bold red: a block's way of
    /// saying it refused to go on.
    static func styled(_ output: String) -> AttributedString {
        var styled = AttributedString()
        var rest = output[...]
        while !rest.isEmpty {
            let lineEnd = rest.firstIndex(of: "\n").map { rest.index(after: $0) } ?? rest.endIndex
            let line = rest[..<lineEnd]
            var piece = AttributedString(String(line))
            if line.hasPrefix("STOP:") {
                piece.foregroundColor = .red
                piece.inlinePresentationIntent = .stronglyEmphasized
            }
            styled += piece
            rest = rest[lineEnd...]
        }
        return styled
    }

    /// What the run is doing, or how it ended, and what Stop did.
    @ViewBuilder
    private func status(of run: RunModel) -> some View {
        switch run.phase {
        case .idle:
            if model.keyInfo == nil || !model.profile.isComplete {
                Text("Import your SSH key and set up the connection first.")
                    .foregroundStyle(.secondary)
            }
        case .running:
            Label("Running…", systemImage: "hourglass")
        case .stopping:
            Label("Stopping…", systemImage: "stop.circle")
        case .finished(let exitStatus):
            Label(
                "Finished, exit status \(exitStatus)",
                systemImage: exitStatus == 0 ? "checkmark.circle" : "xmark.circle"
            )
            .foregroundStyle(exitStatus == 0 ? Color.green : Color.red)
        case .endedWithoutStatus(let reason):
            Label(
                reason ?? "Ended without an exit status. The block may have been killed.",
                systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(Color.orange)
        case .couldNotStart(let message):
            Label(message, systemImage: "xmark.octagon")
                .foregroundStyle(Color.red)
        }
        if let note = run.stopNote {
            Text(note)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

#Preview {
    NavigationStack {
        RunView()
    }
    .environment(AppModel(store: InMemoryKeyStore()))
}
