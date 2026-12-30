# Stick

Stick is an iPhone app for doing everyday work on an HPC cluster over SSH: paste a block of shell commands, run it on the cluster, read the output, and copy it back cleanly. Commands come in and results go out through the clipboard and the share sheet; the app itself only ever talks to your cluster.

> **Status: early development.** Milestone M0 (project skeleton) is in progress. Nothing is usable yet. ,,,,,,

## Planned for version 1

- **Connection profiles** for any SSH server, with host, user and port.
- **Key login.** Import an OpenSSH private key; generating an Ed25519 pair is planned too. The private key stays in the iPhone's Keychain behind Face ID.
- **Host key checks.** Trust on first use, show the SHA-256 fingerprint, and refuse a changed key.
- **Run blocks.** Paste multi-line shell, preview it, run it, watch the output stream, see the exit status, and stop it.
- **Paste checks** for curly quotes, Markdown code fences, Windows line endings and non-breaking spaces.
- **Clean copying.** Copy only what the commands printed, without the echoed block, or copy it as a fenced block with the exit status and the time.
- **Files.** Upload from the Files app or the share sheet with a SHA-256 checksum, browse and download remote folders, and view PNG and JPEG results.

After that: an interactive terminal, a Slurm jobs view (`squeue`, `sacct`), run history and saved snippets.

## Why

Browser terminals, such as the one in Open OnDemand, often don't work in a phone's browser, so cluster work usually needs a laptop. Stick aims to make the phone enough for the daily loop.

## Responsible use

Login nodes are shared. Keep heavy work in Slurm jobs, follow your cluster's usage policies, and read every block before you run it. Stick runs commands only when you tap Run, and it does not bypass any login control.

## Build from source

You need a Mac with Xcode 26.6 or later (CI uses 26.6) and an iPhone on iOS 17 or later.

1. Clone the repository and open `Stick.xcodeproj`.
2. In the Stick target's Signing & Capabilities tab, choose your own team. A free Apple account works, but apps signed with one stop opening after 7 days until you run them from Xcode again.
3. Select your iPhone as the run destination and press Command-R. On first launch, trust the developer in Settings > General > VPN & Device Management.

The first build asks you to trust SwiftTerm's build plugin, which generates SwiftTerm's version information.

The core logic has its own tests, which run on the Mac without a simulator:

```sh
cd Packages/StickCore
swift test
```

## Project layout

| Path | Contents |
| --- | --- |
| `Stick/` | The SwiftUI app: screens and, later, the terminal view |
| `Packages/StickCore/` | A Swift package with all testable logic: SSH, keys, Slurm parsing and text checks. No UIKit. |
| `StickTests/`, `StickUITests/` | App unit tests and UI tests |
| `.github/workflows/ci.yml` | CI: package tests with `swift test`, then the app's tests on an iPhone simulator |

## Security

See [SECURITY.md](SECURITY.md) for how Stick handles keys and how to report a vulnerability privately.

## Acknowledgments

Stick is built on [Citadel](https://github.com/orlandos-nl/Citadel) (MIT) for SSH and SFTP, which in turn builds on Apple's [SwiftNIO](https://github.com/apple/swift-nio) and [SwiftNIO SSH](https://github.com/apple/swift-nio-ssh) (Apache-2.0), and on [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT) for the terminal.

Slurm is a registered trademark of SchedMD LLC. Stick is an independent project and is not affiliated with SchedMD or with any university.

## License

MIT. See [LICENSE](LICENSE).
