import Foundation
import StickCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Imports the SSH key from Files, shows it, unlocks it with Face ID and deletes it.
struct KeyView: View {
    @Environment(AppModel.self) private var model

    @State private var choosingFile = false
    @State private var fileText: String?
    @State private var fileURL: URL?
    @State private var askingPassphrase = false
    @State private var passphrase = ""
    @State private var readKey: ImportedKey?
    @State private var savedFileURL: URL?
    @State private var confirmingDelete = false
    @State private var note: String?

    var body: some View {
        List {
            if let readKey {
                Section("Key to save") {
                    LabeledContent("Type", value: readKey.file.keyType)
                    fingerprintRow(readKey.file.fingerprint)
                    Button("Save to Keychain") {
                        Task { await save(readKey) }
                    }
                    Button("Cancel", role: .cancel) {
                        self.readKey = nil
                        fileURL = nil
                    }
                }
            } else if let info = model.keyInfo {
                Section("Saved key") {
                    LabeledContent("Type", value: info.keyType)
                    fingerprintRow(info.fingerprint)
                    Button("Copy Public Key") {
                        UIPasteboard.general.string = info.publicKeyLine
                        note = "Copied the public key."
                    }
                }
                Section {
                    LabeledContent("Status", value: model.isUnlocked ? "Unlocked" : "Locked")
                    Button("Unlock with Face ID") {
                        Task { await unlock() }
                    }
                    .disabled(model.isUnlocked)
                } footer: {
                    Text("After more than five minutes away from Stick, the key locks again.")
                }
            } else {
                Section {
                    Text("No key yet. Import your private key from Files: the file without .pub.")
                }
            }

            if let savedFileURL {
                Section {
                    Button("Delete the Key File from Files", role: .destructive) {
                        deleteFile(at: savedFileURL)
                    }
                } footer: {
                    Text("The key is in the Keychain now, so the copy in Files isn’t needed.")
                }
            }

            Section {
                Button(model.keyInfo == nil ? "Import from Files" : "Replace from Files") {
                    choosingFile = true
                }
                if model.keyInfo != nil {
                    Button("Delete Saved Key", role: .destructive) {
                        confirmingDelete = true
                    }
                }
            }

            if let note {
                Section {
                    Text(note)
                }
            }
        }
        .navigationTitle("SSH Key")
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.item]) { result in
            readFile(result)
        }
        .alert("Passphrase", isPresented: $askingPassphrase) {
            SecureField("Passphrase", text: $passphrase)
            Button("Import") { importWithPassphrase() }
            Button("Cancel", role: .cancel) { clearFile() }
        } message: {
            Text("This key has a passphrase. Enter it to import the key.")
        }
        .confirmationDialog("Delete the saved key?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Key", role: .destructive) {
                Task { await deleteKey() }
            }
        } message: {
            Text("You can import it again from the cluster later.")
        }
        .task { await model.refresh() }
    }

    private func fingerprintRow(_ fingerprint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Fingerprint")
            Text(fingerprint)
                .font(.footnote.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private func readFile(_ result: Result<URL, any Error>) {
        note = nil
        let url: URL
        let text: String
        do {
            url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
            }
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            note = "Stick couldn’t read that file."
            return
        }
        fileURL = url
        fileText = text
        tryImport(passphrase: nil)
    }

    private func tryImport(passphrase: String?) {
        guard let fileText else { return }
        do {
            readKey = try KeyImporter.importKey(from: fileText, passphrase: passphrase)
            self.fileText = nil
        } catch KeyImportError.passphraseRequired {
            askingPassphrase = true
        } catch let error as KeyImportError {
            note = error.message
            clearFile()
        } catch {
            note = error.localizedDescription
            clearFile()
        }
    }

    private func importWithPassphrase() {
        let entered = passphrase
        passphrase = ""
        tryImport(passphrase: entered)
    }

    private func clearFile() {
        fileText = nil
        fileURL = nil
        passphrase = ""
    }

    private func save(_ key: ImportedKey) async {
        do {
            try await model.save(key)
            readKey = nil
            savedFileURL = fileURL
            fileURL = nil
            note = "Saved. Tap Unlock with Face ID once to check it."
        } catch let error as KeyStoreError {
            note = error.message
        } catch {
            note = error.localizedDescription
        }
    }

    private func unlock() async {
        do {
            try await model.unlock()
            note = nil
        } catch let error as KeyStoreError {
            note = error.message
        } catch {
            note = error.localizedDescription
        }
    }

    private func deleteKey() async {
        do {
            try await model.deleteKey()
            note = "Deleted the saved key."
        } catch let error as KeyStoreError {
            note = error.message
        } catch {
            note = error.localizedDescription
        }
    }

    private func deleteFile(at url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        do {
            try FileManager.default.removeItem(at: url)
            note = "Deleted the key file from Files."
        } catch {
            note = "Stick couldn’t delete it. Delete the file in the Files app instead."
        }
        savedFileURL = nil
    }
}

#Preview {
    NavigationStack {
        KeyView()
    }
    .environment(AppModel(store: InMemoryKeyStore()))
}
