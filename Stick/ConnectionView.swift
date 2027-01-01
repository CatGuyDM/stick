import Foundation
import StickCore
import SwiftUI
import UIKit

/// The cluster's connection profile, and `hostname` as a first command to check that
/// the connection works.
struct ConnectionView: View {
    @Environment(AppModel.self) private var model

    @State private var host = ""
    @State private var port = ""
    @State private var username = ""
    @State private var running = false
    @State private var output: String?
    @State private var note: String?
    @State private var detail: String?
    @State private var storeUnreadable = false
    @State private var prompt: HostKeyPrompt?
    @State private var confirmingForget = false

    var body: some View {
        Form {
            Section("Cluster") {
                TextField("Host", text: $host)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Port", text: $port)
                    .keyboardType(.numberPad)
                TextField("Username", text: $username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section {
                Button(running ? "Running hostname…" : "Run hostname") {
                    Task { await runHostname() }
                }
                .disabled(running || !editedProfile.isComplete || model.keyInfo == nil)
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
                    LabeledContent("Type", value: pinned.key.keyType)
                    FingerprintRow(title: "Fingerprint", fingerprint: pinned.key.fingerprint)
                    LabeledContent("Saved", value: pinned.pinnedAt.formatted(date: .abbreviated, time: .shortened))
                    Button("Forget Saved Host Key", role: .destructive) {
                        confirmingForget = true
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
            HostKeySheet(prompt: prompt) {
                Task { await trustAndRun(prompt) }
            } forget: {
                Task { await forgetSavedKey() }
            }
        }
        .confirmationDialog("Forget the saved host key?", isPresented: $confirmingForget, titleVisibility: .visible) {
            Button("Forget Host Key", role: .destructive) {
                Task { await forgetSavedKey() }
            }
        } message: {
            Text("The next connection shows the host’s fingerprint again for you to check.")
        }
        .task {
            host = model.profile.host
            port = String(model.profile.port)
            username = model.profile.username
            await model.refresh()
        }
    }

    /// The profile as the fields now read.
    private var editedProfile: ConnectionProfile {
        ConnectionProfile(
            host: host.trimmingCharacters(in: .whitespaces),
            port: Int(port.trimmingCharacters(in: .whitespaces)) ?? 0,
            username: username.trimmingCharacters(in: .whitespaces)
        )
    }

    private func runHostname() async {
        running = true
        defer { running = false }
        note = nil
        detail = nil
        storeUnreadable = false
        await model.saveProfile(editedProfile)
        do {
            output = try await model.run("hostname").trimmingCharacters(in: .whitespacesAndNewlines)
        } catch let error as HostKeyError {
            switch error {
            case .firstConnection(let host, let port, let presented):
                prompt = .firstConnection(host: host, port: port, key: presented)
            case .changedKey(let pinned, let presented):
                prompt = .changedKey(pinned: pinned, presented: presented)
            case .unreadableStore:
                note = error.message
                storeUnreadable = true
            }
        } catch let error as ConnectionError {
            note = error.message
            if case .unreachable(_, let text) = error {
                detail = text
            }
        } catch let error as KeyStoreError {
            note = error.message
        } catch {
            note = error.localizedDescription
        }
    }

    private func trustAndRun(_ prompt: HostKeyPrompt) async {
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
        await runHostname()
    }

    private func forgetSavedKey() async {
        do {
            try await model.forgetHostKey()
            note = "Forgot the saved host key. Run hostname to check the host’s fingerprint again."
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
                        Button("Trust and Run hostname") {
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
