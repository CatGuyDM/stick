import StickCore
import SwiftUI

/// Placeholder screen for M0: proves the app builds, links StickCore and runs on the phone.
struct ContentView: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "terminal")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Stick")
                .font(.largeTitle.bold())
            Text("Run your cluster work from your phone.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("Version \(StickCore.version), skeleton build")
                .font(.footnote)
                .foregroundStyle(.tertiary)
        }
        .padding()
    }
}

#Preview {
    ContentView()
}
