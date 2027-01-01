import StickCore
import SwiftUI

/// The home screen: the SSH key and the cluster connection. Later milestones add runs.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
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
