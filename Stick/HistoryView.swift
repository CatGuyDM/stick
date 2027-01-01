import Foundation
import StickCore
import SwiftUI
import UIKit

/// Past runs, newest first: search them, open one to read or copy it, or put its block
/// back on the Run screen.
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var confirmingClear = false

    var body: some View {
        let shown = matching(search)
        List {
            ForEach(shown) { record in
                NavigationLink {
                    HistoryDetailView(record: record) {
                        model.blockRun.setBlock(record.block)
                        dismiss()
                    }
                } label: {
                    HistoryRow(record: record)
                }
            }
            .onDelete { offsets in
                let removed = offsets.map { shown[$0] }
                Task {
                    for record in removed {
                        await model.deleteRecord(record)
                    }
                }
            }
        }
        .overlay {
            if model.records.isEmpty {
                ContentUnavailableView(
                    "No Runs Yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Blocks you run show up here.")
                )
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .searchable(text: $search, prompt: "Search blocks and output")
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear", role: .destructive) { confirmingClear = true }
                    .disabled(model.records.isEmpty)
            }
        }
        .confirmationDialog("Clear the history?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) {
                Task { await model.clearHistory() }
            }
        } message: {
            Text("Every saved block and its output is deleted from this phone.")
        }
        .task { await model.loadHistory() }
    }

    /// The runs whose block or output contains `text`, or every run when it's blank.
    private func matching(_ text: String) -> [RunRecord] {
        let words = text.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { return model.records }
        return model.records.filter {
            $0.block.localizedCaseInsensitiveContains(words) || $0.output.localizedCaseInsensitiveContains(words)
        }
    }
}

/// One run in the list: the block's first telling line, when it ended, and how.
private struct HistoryRow: View {
    let record: RunRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(summary)
                .font(.footnote.monospaced())
                .lineLimit(1)
            HStack {
                Text(record.endedAt.formatted(date: .abbreviated, time: .shortened))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(record.exitStatus.map { "exit \($0)" } ?? "no status")
                    .foregroundStyle(statusColor)
            }
            .font(.caption)
        }
    }

    /// The block's first line that says something, skipping a bare `( set -e` or `(`.
    private var summary: String {
        let lines = record.block.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        let skipped: Set<String> = ["", "(", ")", "( set -e", "(set -e", "set -e"]
        return lines.first { !skipped.contains($0) } ?? lines.first ?? ""
    }

    private var statusColor: Color {
        switch record.exitStatus {
        case 0?:
            .green
        case nil:
            .orange
        default:
            .red
        }
    }
}

/// One saved run: how it ended, the block and the output, with buttons to copy them or
/// to put the block back on the Run screen.
private struct HistoryDetailView: View {
    let record: RunRecord
    let useBlock: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                LabeledContent("Ended", value: record.endedAt.formatted(date: .abbreviated, time: .standard))
                LabeledContent("Status", value: record.exitStatus.map { "Exit status \($0)" } ?? "No exit status")
                LabeledContent("Host", value: record.host)
            }
            Section("Block") {
                Text(record.block)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            Section("Output") {
                Text(RunView.styled(record.output))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            Section {
                Button("Copy Output") { UIPasteboard.general.string = record.output }
                Button("Copy Block") { UIPasteboard.general.string = record.block }
                Button("Use This Block") { useBlock() }
                    .disabled(model.blockRun.isActive)
            } footer: {
                Text("Use This Block puts it on the Run screen. It runs only when you tap Run.")
            }
        }
        .navigationTitle("Saved Run")
        .navigationBarTitleDisplayMode(.inline)
    }
}
