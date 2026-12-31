import StickCore
import SwiftUI

/// The home screen. M1 adds the SSH key; later milestones add connections and runs.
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
}

#Preview {
    ContentView()
        .environment(AppModel(store: InMemoryKeyStore()))
}
