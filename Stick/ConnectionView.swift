import Foundation
import StickCore
import SwiftUI
import UIKit

/// The cluster's connection profile, `hostname` as a first command to check that the
/// connection works, and a check that files can move through the files host.
struct ConnectionView: View {
    @Environment(AppModel.self) private var model

    @State private var host = ""
    @State private var port = ""
    @State private var username = ""
    @State private var filesHost = ""
    @State private var running = false
    @State private var checkingFiles = false
    @State private var output: String?
    @State private var homeFolder: String?
    @State private var note: String?
    @State private var detail: String?
    @State private var storeUnreadable = false
    @State private var prompt: HostKeyPrompt?
    /// Whether `prompt` came from the files host, so trusting it checks files next.
    @State private var promptIsForFiles = false
    @State private var forgetting: HostRole?

    var body: some View {
        Form {
            Section {
                TextField("Host", text: $host)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Port", text: $port)
                    .keyboardType(.numberPad)
                TextField("Username", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Files host (optional)", text: $filesHost)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Cluster")
            } footer: {
                Text("""
                Blocks run on the host. Files move through the files host, such as a \
                cluster’s transfer node, with the same port, username and key. Leave it \
                blank to move files through the host.
                """)
            }

            Section {
                Button(running ? "Running hostname…" : "Run hostname") {
                    Task { await runHostname() }
                }
                .disabled(busy || !editedProfile.isComplete || model.keyInfo == nil)
                LabeledContent("Network", value: model.network?.label ?? "Checking…")
                LabeledContent("Status", value: model.isConnected ? "Connected" : "Not connected")
                if model.isConnected {
                    Button("Disconnect") {
                        Task { await model.disconnect() }
                    }
                }
            } footer: {
                if model.keyInfo == nil {
                    Text("Import your SSH key first.")
                }
            }

            if let output {
                Section("Output") {
                    Text(output)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                }
            }

            Section {
                LabeledContent("Files host", value: editedProfile.filesProfile.host)
                Button(checkingFiles ? "Checking files host…" : "Check Files Host") {
                    Task { await checkFiles() }
                }
                .disabled(busy || !editedProfile.isComplete || model.keyInfo == nil)
                if let homeFolder {
                    LabeledContent("Home folder") {
                        Text(homeFolder)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                    }
                }
            } header: {
                Text("Files")
            } footer: {
                Text("Opens SFTP on the files host and shows the folder where uploads start.")
            }

            if let note {
                Section {
                    Text(note)
                    if let detail {
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    if storeUnreadable {
                        Button("Forget All Saved Host Keys", role: .destructive) {
                            Task { await forgetAll() }
                        }
                    }
                }
            }

            if let pinned = model.pinnedHostKey {
                Section("Saved host key") {
                    SavedHostKeyRows(pinned: pinned) {
                        forgetting = .host
                    }
                }
            }

            if let pinned = model.pinnedFilesHostKey {
                Section("Saved host key, files host") {
                    SavedHostKeyRows(pinned: pinned) {
                        forgetting = .filesHost
                    }
                }
            }

            #if DEBUG
            Section {
                Button("Pin a Wrong Host Key") {
                    Task { await pinWrongKey() }
                }
            } header: {
                Text("Testing")
            } footer: {
                Text("Debug builds only. The next run should show the changed-key warning.")
            }
            #endif
        }
        .navigationTitle("Connection")
        .sheet(item: $prompt) { prompt in
            HostKeySheet(
                prompt: prompt,
                trustTitle: promptIsForFiles ? "Trust and Check Files Host" : "Trust and Run hostname"
            ) {
                Task { await trustAndRetry(prompt) }
            } forget: {
                Task { await forgetSavedKey(promptIsForFiles ? .filesHost : .host) }
            }
        }
        .confirmationDialog(
            "Forget the saved host key?",
            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
            titleVisibility: .visible,
            presenting: forgetting
        ) { role in
            Button("Forget Host Key", role: .destructive) {
                Task { await forgetSavedKey(role) }
            }
        } message: { _ in
            Text("The next connection shows the host’s fingerprint again for you to check.")
        }
        .task {
            host = model.profile.host
            port = String(model.profile.port)
            username = model.profile.username
            filesHost = model.profile.filesHost ?? ""
            await model.refresh()
        }
    }

    /// The profile as the fields now read.
    private var editedProfile: ConnectionProfile {
        let files = filesHost.trimmingCharacters(in: .whitespaces)
        return ConnectionProfile(
            host: host.trimmingCharacters(in: .whitespaces),
            port: Int(port.trimmingCharacters(in: .whitespaces)) ?? 0,
            username: username.trimmingCharacters(in: .whitespaces),
            filesHost: files.isEmpty ? nil : files
        )
    }

    /// Whether a check is under way, so no other can start.
    private var busy: Bool {
        running || checkingFiles
    }

    private func runHostname() async {
        running = true
        defer { running = false }
        clearNote()
        await model.saveProfile(editedProfile)
        do {
            output = try await model.run("hostname").trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            show(error, for: .host)
        }
    }

    private func checkFiles() async {
        checkingFiles = true
        defer { checkingFiles = false }
        clearNote()
        homeFolder = nil
        await model.saveProfile(editedProfile)
        do {
            homeFolder = try await model.homeFolder()
        } catch {
            show(error, for: .filesHost)
        }
    }

    private func clearNote() {
        note = nil
        detail = nil
        storeUnreadable = false
    }

    /// Shows what went wrong: a sheet for a host key to check, or a note.
    private func show(_ error: any Error, for role: HostRole) {
        switch error {
        case let error as HostKeyError:
            switch error {
            case .firstConnection(let host, let port, let presented):
                promptIsForFiles = role == .filesHost
                prompt = .firstConnection(host: host, port: port, key: presented)
            case .changedKey(let pinned, let presented):
                promptIsForFiles = role == .filesHost
                prompt = .changedKey(pinned: pinned, presented: presented)
            case .unreadableStore:
                note = error.message
                storeUnreadable = true
            }
        case let error as ConnectionError:
            note = error.message
            if case .unreachable(_, let text) = error {
                detail = text
            }
        case let error as KeyStoreError:
            note = error.message
        default:
            note = error.localizedDescription
        }
    }

    /// Pins the key the user checked, then runs again the check that stopped at it.
    private func trustAndRetry(_ prompt: HostKeyPrompt) async {
        guard case .firstConnection(let host, let port, let key) = prompt else { return }
        do {
            try await model.trust(key, host: host, port: port)
        } catch let error as HostKeyError {
            note = error.message
            return
        } catch {
            note = error.localizedDescription
            return
        }
        if promptIsForFiles {
            await checkFiles()
        } else {
            await runHostname()
        }
    }

    private func forgetSavedKey(_ role: HostRole) async {
        do {
            switch role {
            case .host:
                try await model.forgetHostKey()
                note = "Forgot the saved host key. Run hostname to check the host’s fingerprint again."
            case .filesHost:
                try await model.forgetFilesHostKey()
                note = "Forgot the files host’s saved key. Check Files Host to check its fingerprint again."
            }
        } catch let error as HostKeyError {
            note = error.message
        } catch {
            note = error.localizedDescription
        }
    }

    private func forgetAll() async {
        do {
            try await model.forgetAllHostKeys()
            note = "Forgot all saved host keys. Run hostname to check the host’s fingerprint again."
            storeUnreadable = false
        } catch {
            note = error.localizedDescription
        }
    }

    #if DEBUG
    private func pinWrongKey() async {
        do {
            try await model.pinWrongHostKeyForTesting()
            note = "Pinned a wrong host key. Run hostname: Stick should refuse to connect."
        } catch {
            note = error.localizedDescription
        }
    }
    #endif
}

/// Which of the profile's hosts something is about.
enum HostRole {
    /// The login host, where blocks run.
    case host
    /// The files host, when it is separate.
    case filesHost
}

/// A host key decision for the user: trust a first connection's key, or read the
/// warning about a changed one.
enum HostKeyPrompt: Identifiable {
    case firstConnection(host: String, port: Int, key: SSHPublicKey)
    case changedKey(pinned: PinnedHostKey, presented: SSHPublicKey)

    var id: String {
        switch self {
        case .firstConnection(_, _, let key):
            "first " + key.fingerprint
        case .changedKey(_, let presented):
            "changed " + presented.fingerprint
        }
    }
}

/// Shows a host's key for the user to check, or warns that it has changed.
struct HostKeySheet: View {
    let prompt: HostKeyPrompt
    /// The button that trusts the key, named for what happens next.
    let trustTitle: String
    let trust: () -> Void
    let forget: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                switch prompt {
                case .firstConnection(let host, let port, let key):
                    Section {
                        Text(HostKeyError.firstConnection(host: host, port: port, presented: key).message)
                    }
                    Section {
                        LabeledContent("Host", value: port == 22 ? host : "\(host):\(port)")
                        LabeledContent("Type", value: key.keyType)
                        FingerprintRow(title: "Fingerprint", fingerprint: key.fingerprint)
                    } header: {
                        Text("Host key")
                    } footer: {
                        Text("""
                        Compare it with a fingerprint you trust, such as the one \
                        ssh-keygen -lF \(host) prints on a computer that has connected before.
                        """)
                    }
                    Section {
                        Button(trustTitle) {
                            dismiss()
                            trust()
                        }
                    }
                case .changedKey(let pinned, let presented):
                    Section {
                        Text(HostKeyError.changedKey(pinned: pinned, presented: presented).message)
                    }
                    Section("Saved \(pinned.pinnedAt.formatted(date: .abbreviated, time: .omitted))") {
                        FingerprintRow(title: pinned.key.keyType, fingerprint: pinned.key.fingerprint)
                    }
                    Section("Shown now") {
                        FingerprintRow(title: presented.keyType, fingerprint: presented.fingerprint)
                    }
                    Section {
                        Button("Forget the Saved Key", role: .destructive) {
                            dismiss()
                            forget()
                        }
                    } footer: {
                        Text("""
                        Only once the cluster’s operators confirm the new key. The next \
                        connection then shows it for you to check.
                        """)
                    }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private var title: String {
        switch prompt {
        case .firstConnection:
            "Check the Host Key"
        case .changedKey:
            "Host Key Changed"
        }
    }
}

/// A saved host key's type, fingerprint and date, and a button to forget it.
struct SavedHostKeyRows: View {
    let pinned: PinnedHostKey
    let forget: () -> Void

    var body: some View {
        LabeledContent("Type", value: pinned.key.keyType)
        FingerprintRow(title: "Fingerprint", fingerprint: pinned.key.fingerprint)
        LabeledContent("Saved", value: pinned.pinnedAt.formatted(date: .abbreviated, time: .shortened))
        Button("Forget Saved Host Key", role: .destructive) {
            forget()
        }
    }
}

/// A fingerprint in monospaced text that can be selected and copied.
struct FingerprintRow: View {
    let title: String
    let fingerprint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            Text(fingerprint)
                .font(.footnote.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}
