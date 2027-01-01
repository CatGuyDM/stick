import SwiftUI

@main
struct StickApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .task { await model.watchNetwork() }
        }
        .onChange(of: scenePhase) { _, phase in
            // The five-minute rule: note when Stick leaves, check when it comes back.
            Task {
                switch phase {
                case .background:
                    await model.wentAway()
                case .active:
                    await model.cameBack()
                default:
                    break
                }
            }
        }
    }
}
