import Foundation
import StickCore
import SwiftUI
import UIKit

/// One job: its state and why it waits, its times, and the end of its log, which can be
/// copied as it is or with a line about the job. The screen reads the job when it opens,
/// then only when the user taps Refresh.
struct JobDetailView: View {
    /// Which copy button was tapped last, to label it Copied.
    private enum Copied {
        case log
        case report
    }

    @Environment(AppModel.self) private var model
    @State private var jobModel: JobDetailModel
    @State private var copied: Copied?
    @State private var showingFields = false

    init(job summary: JobSummary) {
        _jobModel = State(initialValue: JobDetailModel(job: summary))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            facts
            if let problem = jobModel.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(Color.orange)
            }
            if jobModel.paths?.errors != nil {
                Picker("Log", selection: $jobModel.stream) {
                    Text("Output").tag(JobDetailModel.Stream.output)
                    Text("Errors").tag(JobDetailModel.Stream.errors)
                }
                .pickerStyle(.segmented)
            }
            logBox
            HStack {
                Button(copied == .log ? "Copied" : "Copy Log") {
                    UIPasteboard.general.string = jobModel.tail?.text
                    copied = .log
                }
                .disabled(jobModel.tail == nil)
                Button(copied == .report ? "Copied" : "Copy with Job Info") {
                    UIPasteboard.general.string = jobModel.report()
                    copied = .report
                }
                .disabled(jobModel.tail == nil)
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .navigationTitle(jobModel.job.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await load() }
                }
                .disabled(jobModel.isLoading)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Copy Job ID", systemImage: "number") {
                        UIPasteboard.general.string = jobModel.job.id
                    }
                    if let path = jobModel.shownPath {
                        Button("Copy Log Path", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = path
                        }
                    }
                    if jobModel.detail != nil {
                        Button("All Fields", systemImage: "list.bullet") {
                            showingFields = true
                        }
                    }
                } label: {
                    Label("Options", systemImage: "ellipsis.circle")
                }
            }
        }
        .task {
            if jobModel.updatedAt == nil, !jobModel.isLoading {
                await load()
            }
        }
        .onChange(of: jobModel.stream) {
            Task { await jobModel.loadLog(from: SlurmService(runner: model.connection)) }
        }
        .onChange(of: jobModel.tail) {
            copied = nil
        }
        .sheet(isPresented: $showingFields) {
            if let detail = jobModel.detail {
                NavigationStack {
                    JobFieldsView(detail: detail)
                }
            }
        }
    }

    /// The job's state, why it waits, and its times, in a few short lines.
    private var facts: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                JobStateBadge(state: jobModel.state)
                Text("\(jobModel.job.id) · \(jobModel.job.partition)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let reason = jobModel.detail?.reason ?? queued?.reason, jobModel.state.kind == .pending {
                Text(reason.explanation.map { "\(reason.code): \($0)" } ?? reason.text)
                    .font(.footnote)
            }
            ForEach(timeLines, id: \.self) { line in
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if jobModel.state.kind == .running, let fraction = fractionUsed {
                ProgressView(value: fraction)
            }
            if let note = jobModel.detailNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// The end of the log on show, scrolled to its last line, or why there's none.
    private var logBox: some View {
        GroupBox {
            ScrollView {
                if let tail = jobModel.tail {
                    Text(tail.lines.isEmpty ? "The log is empty." : tail.text)
                        .font(.caption.monospaced())
                        .foregroundStyle(tail.lines.isEmpty ? Color.secondary : Color.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                } else if let logProblem = jobModel.logProblem {
                    Label(logProblem, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                } else if jobModel.isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
            }
            .defaultScrollAnchor(.bottom)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Log")
                if let tail = jobModel.tail {
                    Text(logCaption(for: tail))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.head)
                }
            }
        }
    }

    /// The job as squeue listed it, when it was in the queue.
    private var queued: QueueJob? {
        if case .queued(let job) = jobModel.job {
            return job
        }
        return nil
    }

    /// The job as sacct listed it, when it had finished.
    private var finished: AccountingJob? {
        if case .finished(let job) = jobModel.job {
            return job
        }
        return nil
    }

    /// How long the job ran or may run, where, when, and how it ended.
    private var timeLines: [String] {
        var lines: [String] = []
        let detail = jobModel.detail
        switch jobModel.state.kind {
        case .running:
            let used = detail?.timeUsed ?? queued?.timeUsed ?? ""
            let limit = detail?.timeLimit ?? queued?.timeLimit ?? ""
            var line = "\(used) of \(limit)"
            if let nodes = detail?.nodes ?? queued?.nodes {
                line += " on \(nodes)"
            }
            lines.append(line)
        case .pending:
            if let limit = detail?.timeLimit ?? queued?.timeLimit {
                lines.append("Time limit \(limit)")
            }
            if let start = detail?.startTime {
                lines.append("Expected to start \(JobDetailModel.clusterTime(start))")
            }
        default:
            if let finished {
                lines.append("Ran \(finished.elapsed)")
                if let end = finished.end {
                    lines.append("Ended \(end.formatted(date: .abbreviated, time: .shortened))")
                }
                if let code = finished.exitCode {
                    lines.append("Exit code \(code.text)")
                }
                if let by = finished.cancelledBy {
                    lines.append("Cancelled by user ID \(by)")
                }
            }
        }
        if let submitted = detail?.submitTime {
            lines.append("Submitted \(JobDetailModel.clusterTime(submitted))")
        }
        if let gpus = detail?.gpusPerNode {
            lines.append("GPUs per node: \(JobDetailModel.gpuText(gpus))")
        }
        return lines
    }

    /// How much of its time limit the running job has used, from Slurm's latest details.
    private var fractionUsed: Double? {
        if let used = jobModel.detail?.timeUsed.flatMap({ SlurmDuration($0)?.totalSeconds }),
           let limit = jobModel.detail?.timeLimit.flatMap({ SlurmDuration($0)?.totalSeconds }),
           limit > 0 {
            return min(1, Double(used) / Double(limit))
        }
        return queued?.fractionOfLimitUsed
    }

    /// The log's path, its size, and how much of it is on show.
    private func logCaption(for tail: LogTail) -> String {
        let size = Int64(tail.size).formatted(.byteCount(style: .file))
        let extent = tail.isPartial ? "last \(tail.lines.count) lines" : "\(tail.lines.count) lines"
        return "\(tail.path) · \(size) · \(extent)"
    }

    /// Reads the job and its log over the login host's connection, remembering the log's
    /// path for when Slurm has let the job go.
    private func load() async {
        await jobModel.load(from: SlurmService(runner: model.connection), logs: model.jobLogs, host: model.profile.host)
        await model.refresh()
    }
}

/// Every field scontrol printed for a job, in its order, for anything the job's screen
/// doesn't show.
struct JobFieldsView: View {
    let detail: JobDetail

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(Array(detail.fields.enumerated()), id: \.offset) { _, field in
            VStack(alignment: .leading, spacing: 2) {
                Text(field.key)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(field.value.isEmpty ? " " : field.value)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            }
        }
        .navigationTitle("All Fields")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
}
