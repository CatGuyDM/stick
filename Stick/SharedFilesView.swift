import Foundation
import StickCore
import SwiftUI

/// Files shared to Stick from other apps: pick a folder, then upload them there.
struct SharedFilesView: View {
    @Environment(AppModel.self) private var model
    @State private var destination = "~"
    @State private var uploadedTo: String?
    @State private var starting = false
    @State private var problem: String?

    var body: some View {
        List {
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.orange)
                }
            }
            if !model.sharedFiles.isEmpty {
                waitingSections
            }
            if let uploadedTo {
                Section {
                    ForEach(model.uploads.filter { $0.folder == uploadedTo }) { item in
                        UploadRow(item: item) {}
                    }
                } header: {
                    Text("Uploads to \(uploadedTo)")
                }
            }
            if model.sharedFiles.isEmpty, uploadedTo == nil {
                ContentUnavailableView(
                    "Nothing Shared Yet",
                    systemImage: "square.and.arrow.down",
                    description: Text("Share a file to Stick from another app, then come back here.")
                )
            }
        }
        .navigationTitle("Shared to Stick")
        .onAppear {
            model.loadSharedFiles()
        }
    }

    /// The files waiting, the folder to upload them to, and the button that starts.
    @ViewBuilder
    private var waitingSections: some View {
        Section {
            ForEach(model.sharedFiles, id: \.self) { file in
                Label(file.lastPathComponent, systemImage: "doc")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .onDelete { offsets in
                let discarded = offsets.map { model.sharedFiles[$0] }
                for file in discarded {
                    model.discardShared(file)
                }
            }
        } header: {
            Text("Waiting")
        } footer: {
            Text("Swipe left on a file to delete it without uploading.")
        }
        Section("Upload to") {
            Picker("Folder", selection: $destination) {
                Text("Home").tag("~")
                ForEach(model.pinnedFolders, id: \.self) { path in
                    Text(path)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .tag(path)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        Section {
            Button(starting ? "Starting…" : uploadTitle) {
                Task { await start() }
            }
            .disabled(starting)
        }
    }

    private var uploadTitle: String {
        model.sharedFiles.count == 1 ? "Upload 1 File" : "Upload \(model.sharedFiles.count) Files"
    }

    private func start() async {
        starting = true
        defer { starting = false }
        problem = nil
        do {
            uploadedTo = try await model.uploadShared(to: destination)
        } catch {
            problem = AppModel.message(for: error)
        }
    }
}
