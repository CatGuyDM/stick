import Foundation
import StickCore
import SwiftUI

/// The home screen: files shared to Stick, running a block, the terminal, Slurm jobs,
/// files on the cluster, the SSH key and the cluster connection.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                if !model.sharedFiles.isEmpty {
                    Section {
                        NavigationLink {
                            SharedFilesView()
                        } label: {
                            LabeledContent("Shared to Stick", value: "\(model.sharedFiles.count)")
                        }
                    }
                }
                Section {
                    NavigationLink {
                        RunView()
                    } label: {
                        LabeledContent("Run a Block", value: model.blockRun.isActive ? "Running" : "")
                    }
                    NavigationLink {
                        TerminalScreen()
                    } label: {
                        LabeledContent("Terminal", value: model.terminal.isActive ? "Open" : "")
                    }
                    NavigationLink {
                        JobsView()
                    } label: {
                        LabeledContent("Jobs", value: maintenanceStatus)
                    }
                }
                Section {
                    NavigationLink {
                        FilesView()
                    } label: {
                        Text("Files")
                    }
                }
                Section("SSH key") {
                    NavigationLink {
                        KeyView()
                    } label: {
                        LabeledContent("Key", value: keyStatus)
                    }
                }
                Section("Cluster") {
                    NavigationLink {
                        ConnectionView()
                    } label: {
                        LabeledContent("Connection", value: connectionStatus)
                    }
                }
                Section {
                    Text("Version \(StickCore.version)")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Stick")
            .task { await model.refresh() }
        }
    }

    private var keyStatus: String {
        guard model.keyInfo != nil else { return "None" }
        return model.isUnlocked ? "Unlocked" : "Locked"
    }

    /// Maintenance today or tomorrow on the cluster, when Stick knows its schedule.
    private var maintenanceStatus: String {
        switch MaintenanceSchedule.known(forHost: model.profile.host)?.notice(at: .now) {
        case .today:
            "Maintenance today"
        case .tomorrow:
            "Maintenance tomorrow"
        case nil:
            ""
        }
    }

    private var connectionStatus: String {
        guard model.profile.isComplete else { return "Not set up" }
        return model.isConnected ? "Connected" : "Not connected"
    }
}

#Preview {
    ContentView()
        .environment(AppModel(store: InMemoryKeyStore()))
}
