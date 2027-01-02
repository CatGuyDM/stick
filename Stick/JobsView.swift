import Foundation
import StickCore
import SwiftUI

/// The user's Slurm jobs on the cluster: those in the queue, and those that finished in
/// the last two days. The screen asks Slurm when it opens, then only when the user pulls
/// down or taps Refresh.
struct JobsView: View {
    @Environment(AppModel.self) private var model
    @State private var jobs = JobsModel()
    #if DEBUG
    /// A notice shown whatever the date, for checking its look on a device.
    @State private var previewNotice: MaintenanceNotice?
    #endif

    var body: some View {
        List {
            if let maintenance {
                Section {
                    Label(maintenance.schedule.message(for: maintenance.notice), systemImage: "wrench.and.screwdriver")
                        .foregroundStyle(maintenance.notice == .today ? Color.orange : Color.primary)
                }
            }
            if !canLoad {
                Section {
                    Text("Import your SSH key and set up the connection first.")
                        .foregroundStyle(.secondary)
                }
            } else if let problem = jobs.problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.orange)
                }
            }
            if jobs.updatedAt != nil || jobs.queueProblem != nil || jobs.recentProblem != nil {
                queueSection
                recentSection
            }
        }
        .overlay {
            if jobs.isLoading, jobs.updatedAt == nil {
                ProgressView()
            }
        }
        .navigationTitle("Jobs")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await load() }
                }
                .disabled(jobs.isLoading || !canLoad)
            }
            #if DEBUG
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Maintenance Notice", selection: $previewNotice) {
                        Text("As Scheduled").tag(MaintenanceNotice?.none)
                        Text("Maintenance Tomorrow").tag(MaintenanceNotice?.some(.tomorrow))
                        Text("Maintenance Today").tag(MaintenanceNotice?.some(.today))
                    }
                } label: {
                    Label("Preview", systemImage: "ladybug")
                }
            }
            #endif
        }
        .refreshable {
            await load()
        }
        .task {
            if jobs.updatedAt == nil, !jobs.isLoading, canLoad {
                await load()
            }
        }
    }

    /// The jobs in the queue, in squeue's order.
    private var queueSection: some View {
        Section {
            if jobs.queue.isEmpty, jobs.queueProblem == nil {
                Text("No jobs in the queue.")
                    .foregroundStyle(.secondary)
            }
            ForEach(jobs.queue) { job in
                NavigationLink {
                    JobDetailView(job: .queued(job))
                } label: {
                    QueueJobRow(job: job)
                }
            }
        } header: {
            Text("In the queue")
        } footer: {
            if let queueProblem = jobs.queueProblem {
                Text(queueProblem)
            }
        }
    }

    /// The jobs that finished lately, the latest to end first, and when Slurm last answered.
    private var recentSection: some View {
        Section {
            if jobs.recent.isEmpty, jobs.recentProblem == nil {
                Text("No jobs finished in the last \(JobsModel.recentDays) days.")
                    .foregroundStyle(.secondary)
            }
            ForEach(jobs.recent) { job in
                NavigationLink {
                    JobDetailView(job: .finished(job))
                } label: {
                    RecentJobRow(job: job)
                }
            }
        } header: {
            Text("Finished in the last \(JobsModel.recentDays) days")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let recentProblem = jobs.recentProblem {
                    Text(recentProblem)
                }
                if let updatedAt = jobs.updatedAt {
                    Text("Updated \(updatedAt.formatted(date: .omitted, time: .shortened)). Pull down or tap Refresh to update.")
                }
            }
        }
    }

    /// The maintenance notice to show, if today or tomorrow is the cluster's maintenance day.
    private var maintenance: (schedule: MaintenanceSchedule, notice: MaintenanceNotice)? {
        let schedule = MaintenanceSchedule.known(forHost: model.profile.host)
        #if DEBUG
        if let previewNotice {
            return (schedule ?? .explorer, previewNotice)
        }
        #endif
        guard let schedule, let notice = schedule.notice(at: .now) else { return nil }
        return (schedule, notice)
    }

    /// Whether Stick can ask the cluster: a key is saved and the profile is complete.
    private var canLoad: Bool {
        model.keyInfo != nil && model.profile.isComplete
    }

    /// Asks Slurm for both lists over the login host's connection. The first question
    /// connects, which asks for Face ID when the key is locked.
    private func load() async {
        guard canLoad else { return }
        await jobs.refresh(from: SlurmService(runner: model.connection))
        await model.refresh()
    }
}

/// A job in the queue: its name and state, then its ID, partition and times, and why it
/// waits or how much of its time limit it has used.
struct QueueJobRow: View {
    let job: QueueJob

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(job.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                JobStateBadge(state: job.state)
            }
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
            if job.state.kind == .running {
                if let fraction = job.fractionOfLimitUsed {
                    ProgressView(value: fraction)
                }
            } else if let reason = job.reason {
                Text(reason.code)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The ID and partition, then the time used of the limit and the nodes for a running
    /// job, or the limit for a job still waiting.
    private var summary: String {
        var parts = [job.id, job.partition]
        if job.state.kind == .running {
            parts.append("\(job.timeUsed) of \(job.timeLimit)")
            if let nodes = job.nodes {
                parts.append(nodes)
            }
        } else {
            parts.append("limit \(job.timeLimit)")
        }
        return parts.joined(separator: " · ")
    }
}

/// A job that finished: its name and state, then its ID, partition, how long it ran, an
/// exit code that wasn't 0:0, and when it ended.
struct RecentJobRow: View {
    let job: AccountingJob

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(job.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                JobStateBadge(state: job.state)
            }
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        var parts = [job.id, job.partition, "ran \(job.elapsed)"]
        if let code = job.exitCode, code.status != 0 || code.signal != 0 {
            parts.append(code.signal != 0 ? "signal \(code.signal)" : "exit \(code.status)")
        }
        if let end = job.end {
            parts.append("ended " + end.formatted(.relative(presentation: .named)))
        }
        return parts.joined(separator: " · ")
    }
}

/// A job's state in plain words, coloured by what it means: green while running, orange
/// while waiting or after a timeout, red after a failure.
struct JobStateBadge: View {
    let state: JobState

    var body: some View {
        Text(state.displayName)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
    }

    private var color: Color {
        switch state.kind {
        case .running:
            .green
        case .pending, .timedOut:
            .orange
        case .failed:
            .red
        case .completed, .cancelled, .other:
            .secondary
        }
    }
}

#Preview {
    NavigationStack {
        JobsView()
    }
    .environment(AppModel(store: InMemoryKeyStore()))
}
