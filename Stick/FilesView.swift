import Foundation
import StickCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The Files screen: the home folder, pinned folders and any folder by path, on the host
/// files move through.
struct FilesView: View {
    @Environment(AppModel.self) private var model
    @State private var askingForPath = false
    @State private var typedPath = ""
    @State private var goTo: String?

    var body: some View {
        List {
            Section {
                NavigationLink {
                    FolderView(path: "~")
                } label: {
                    Label("Home", systemImage: "house")
                }
                Button {
                    typedPath = ""
                    askingForPath = true
                } label: {
                    Label("Go to Folder…", systemImage: "arrow.right.circle")
                }
            } footer: {
                Text("Files move through \(model.profile.filesProfile.host).")
            }

            if !model.pinnedFolders.isEmpty {
                Section("Pinned") {
                    ForEach(model.pinnedFolders, id: \.self) { path in
                        NavigationLink {
                            FolderView(path: path)
                        } label: {
                            Label(path, systemImage: "pin")
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    .onDelete { offsets in
                        let paths = offsets.map { model.pinnedFolders[$0] }
                        for path in paths {
                            model.unpin(folder: path)
                        }
                    }
                }
            }
        }
        .navigationTitle("Files")
        .navigationDestination(item: $goTo) { path in
            FolderView(path: path)
        }
        .alert("Go to Folder", isPresented: $askingForPath) {
            TextField("Path", text: $typedPath)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Go") {
                let path = typedPath.trimmingCharacters(in: .whitespaces)
                if !path.isEmpty {
                    goTo = path
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("An absolute path, or one inside your home folder such as ~/runs.")
        }
    }
}

/// One folder on the files host: its entries, newest first or by name, and files
/// uploaded into it. Folders open, and every path can be copied.
struct FolderView: View {
    /// The folder as asked for: an absolute path, one inside the home folder, or `~`.
    let path: String

    @Environment(AppModel.self) private var model
    @AppStorage("filesNewestFirst") private var newestFirst = true
    @AppStorage("filesShowHidden") private var showHidden = false
    @State private var folder: RemoteFolder?
    @State private var loading = false
    @State private var problem: String?
    @State private var prompt: HostKeyPrompt?
    @State private var pickingFiles = false

    var body: some View {
        List {
            if let problem {
                Section {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color.orange)
                }
            }
            if let folder {
                uploadsSection(in: folder)
                entriesSection(of: folder)
            }
        }
        .overlay {
            if folder == nil, loading {
                ProgressView()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Upload", systemImage: "square.and.arrow.up") {
                    pickingFiles = true
                }
                .disabled(folder == nil)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $newestFirst) {
                        Text("Newest First").tag(true)
                        Text("Name").tag(false)
                    }
                    Toggle("Show Hidden Files", isOn: $showHidden)
                    if let folder {
                        Button(isPinned ? "Unpin Folder" : "Pin Folder", systemImage: isPinned ? "pin.slash" : "pin") {
                            if isPinned {
                                model.unpin(folder: folder.path)
                            } else {
                                model.pin(folder: folder.path)
                            }
                        }
                        copyPathButton(folder.path)
                    }
                } label: {
                    Label("Options", systemImage: "ellipsis.circle")
                }
            }
        }
        .refreshable {
            await load()
        }
        .task {
            if folder == nil {
                await load()
            }
        }
        .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, let target = folder?.path, !urls.isEmpty else { return }
            Task {
                await model.upload(files: urls, to: target)
                await load()
            }
        }
        .sheet(item: $prompt) { prompt in
            HostKeySheet(prompt: prompt, trustTitle: "Trust and Open Folder") {
                Task { await trustAndLoad(prompt) }
            } forget: {
                Task { await forgetKeyAndLoad() }
            }
        }
    }

    /// The files uploaded into this folder since Stick started, until cleared.
    @ViewBuilder
    private func uploadsSection(in folder: RemoteFolder) -> some View {
        let uploads = model.uploads.filter { $0.folder == folder.path }
        if !uploads.isEmpty {
            Section {
                ForEach(uploads) { item in
                    UploadRow(item: item) {
                        await load()
                    }
                }
            } header: {
                Text("Uploads")
            } footer: {
                if uploads.contains(where: { !$0.isSending }) {
                    Button("Clear Finished Uploads") {
                        model.clearUploads()
                    }
                    .font(.footnote)
                }
            }
        }
    }

    /// The folder's entries in the chosen order. Folders open; every path can be copied.
    @ViewBuilder
    private func entriesSection(of folder: RemoteFolder) -> some View {
        let entries = folder.sortedEntries(by: newestFirst ? .newestFirst : .name, includingHidden: showHidden)
        Section {
            ForEach(entries) { entry in
                if entry.kind == .folder {
                    NavigationLink {
                        FolderView(path: entry.path)
                    } label: {
                        RemoteEntryRow(entry: entry)
                    }
                    .contextMenu { copyPathButton(entry.path) }
                } else {
                    RemoteEntryRow(entry: entry)
                        .contextMenu { copyPathButton(entry.path) }
                }
            }
        } footer: {
            if entries.isEmpty {
                Text(folder.entries.isEmpty ? "This folder is empty." : "Only hidden files are here.")
            }
        }
    }

    /// The folder's name, or Home for the home folder.
    private var title: String {
        if path == "~" || path == "." {
            return "Home"
        }
        let shown = folder?.path ?? path
        return shown.split(separator: "/").last.map(String.init) ?? shown
    }

    /// Whether the listed folder is pinned to the Files screen.
    private var isPinned: Bool {
        guard let folder else { return false }
        return model.pinnedFolders.contains(folder.path)
    }

    private func copyPathButton(_ path: String) -> some View {
        Button("Copy Path", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = path
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            folder = try await model.listFolder(path)
            problem = nil
        } catch let error as HostKeyError {
            switch error {
            case .firstConnection(let host, let port, let presented):
                prompt = .firstConnection(host: host, port: port, key: presented)
            case .changedKey(let pinned, let presented):
                prompt = .changedKey(pinned: pinned, presented: presented)
            case .unreadableStore:
                problem = error.message
            }
        } catch {
            problem = AppModel.message(for: error)
        }
    }

    /// Pins the key the user checked, then lists the folder again.
    private func trustAndLoad(_ prompt: HostKeyPrompt) async {
        guard case .firstConnection(let host, let port, let key) = prompt else { return }
        do {
            try await model.trust(key, host: host, port: port)
        } catch {
            problem = AppModel.message(for: error)
            return
        }
        await load()
    }

    /// Forgets a changed key once the user has checked it, then lists the folder again,
    /// which shows the new key to check.
    private func forgetKeyAndLoad() async {
        do {
            try await model.forgetFilesHostKey()
        } catch {
            problem = AppModel.message(for: error)
            return
        }
        await load()
    }
}

/// One upload: a bar while it goes, the SHA-256 once it has arrived, or what stopped it.
struct UploadRow: View {
    @Environment(AppModel.self) private var model
    let item: UploadItem
    /// Lists the folder again, once a replaced or retried upload ends.
    let reload: () async -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(item.name)
                .lineLimit(1)
                .truncationMode(.middle)
            switch item.status {
            case .sending(let fraction):
                ProgressView(value: fraction)
            case .finished(let result):
                Text(result.size.formatted(.byteCount(style: .file)) + " sent · SHA-256")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(result.sha256)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                Button("Copy SHA-256", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = result.sha256
                }
                .font(.caption)
                .buttonStyle(.borderless)
            case .exists:
                Text("This folder already has a file with this name.")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
                Button("Replace It") {
                    Task {
                        await model.replace(item)
                        await reload()
                    }
                }
                .font(.caption)
                .buttonStyle(.borderless)
            case .failed(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(Color.orange)
                if item.localCopy != nil {
                    Button("Try Again") {
                        Task {
                            await model.retry(item)
                            await reload()
                        }
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                }
            }
        }
    }
}

/// An entry's icon and name, with its size, date and whether it is a link.
struct RemoteEntryRow: View {
    let entry: RemoteEntry

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !details.isEmpty {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(entry.kind == .folder ? Color.accentColor : Color.secondary)
        }
    }

    /// A folder, a picture, a document, or something else.
    private var symbol: String {
        switch entry.kind {
        case .folder:
            return "folder"
        case .other:
            return "questionmark.square.dashed"
        case .file:
            let type = (entry.name as NSString).pathExtension.lowercased()
            return ["png", "jpg", "jpeg", "gif", "heic", "tif", "tiff"].contains(type) ? "photo" : "doc"
        }
    }

    /// Whether it is a link, a file's size, and when it last changed.
    private var details: String {
        var parts: [String] = []
        if entry.isLink {
            parts.append(entry.kind == .other ? "Broken link" : "Link")
        }
        if entry.kind == .file, let size = entry.size {
            parts.append(Int64(clamping: size).formatted(.byteCount(style: .file)))
        }
        if let modified = entry.modified {
            parts.append(modified.formatted(date: .abbreviated, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }
}
