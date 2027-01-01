import Foundation
import StickCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Stick in the share sheet. It saves what another app shares into the shared inbox,
/// where Stick picks it up to upload once the user opens it. It never connects anywhere.
final class ShareViewController: UIViewController {
    private let progress = ShareProgress()

    override func viewDidLoad() {
        super.viewDidLoad()
        let sheet = UIHostingController(rootView: ShareSheet(progress: progress) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(sheet)
        sheet.view.frame = view.bounds
        sheet.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(sheet.view)
        sheet.didMove(toParent: self)
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        Task {
            await save(providers)
        }
    }

    /// Saves each shared item into the inbox, then shows how many made it.
    private func save(_ providers: [NSItemProvider]) async {
        guard let inbox = SharedInbox.inAppGroup() else {
            progress.state = .unavailable
            return
        }
        var saved = 0
        for provider in providers {
            if (try? await Self.save(provider, into: inbox)) != nil {
                saved += 1
            }
        }
        progress.state = .done(saved: saved, of: providers.count)
    }

    /// Copies one shared item into the inbox, under the name the sharing app suggests.
    private static func save(_ provider: NSItemProvider, into inbox: SharedInbox) async throws {
        let type = provider.registeredContentTypes.first { $0.conforms(to: .data) } ?? .data
        let suggested = provider.suggestedName
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            _ = provider.loadFileRepresentation(for: type, openInPlace: false) { url, _, error in
                guard let url else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    return
                }
                // The file is deleted once this handler returns, so copy it now.
                do {
                    try inbox.save(copyOf: url, as: name(suggested: suggested, file: url))
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// The sharing app's suggested name with the file's extension, or the file's own name.
    private nonisolated static func name(suggested: String?, file: URL) -> String {
        guard let suggested, !suggested.isEmpty else {
            return file.lastPathComponent
        }
        let type = file.pathExtension
        if type.isEmpty || suggested.lowercased().hasSuffix("." + type.lowercased()) {
            return suggested
        }
        return suggested + "." + type
    }
}

/// How far saving the shared items has got.
@Observable
final class ShareProgress {
    enum State: Equatable {
        case saving
        case done(saved: Int, of: Int)
        /// The extension isn't signed into Stick's App Group, so it can't reach the inbox.
        case unavailable
    }

    var state = State.saving
}

/// What the share sheet shows: saving, then how many files Stick has waiting.
struct ShareSheet: View {
    let progress: ShareProgress
    let done: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                switch progress.state {
                case .saving:
                    ProgressView("Saving for Stick…")
                case .done(let saved, let total):
                    Image(systemName: saved == total ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(saved == total ? Color.green : Color.orange)
                    Text(summary(saved: saved, total: total))
                        .multilineTextAlignment(.center)
                case .unavailable:
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(Color.orange)
                    Text("Stick’s shared folder isn’t available. Check that Stick and its share extension are in the same App Group.")
                        .multilineTextAlignment(.center)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Stick")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done)
                        .disabled(progress.state == .saving)
                }
            }
        }
    }

    private func summary(saved: Int, total: Int) -> String {
        let files = saved == 1 ? "1 file" : "\(saved) files"
        let missed = saved == total ? "" : " \(total - saved) couldn’t be read."
        return "Saved \(files) for Stick.\(missed) Open Stick to choose a folder and upload."
    }
}
