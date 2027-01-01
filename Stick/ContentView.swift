import StickCore
import SwiftUI

/// The home screen: running a block, files on the cluster, the SSH key and the cluster
/// connection.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        RunView()
                    } label: {
                        LabeledContent("Run a Block", value: model.blockRun.isActive ? "Running" : "")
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

    private var connectionStatus: String {
        guard model.profile.isComplete else { return "Not set up" }
        return model.isConnected ? "Connected" : "Not connected"
    }
}

#Preview {
    ContentView()
        .environment(AppModel(store: InMemoryKeyStore()))
}
