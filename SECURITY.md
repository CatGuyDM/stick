# Security policy

Stick holds SSH keys to shared research clusters, so security reports are welcome and taken seriously.

## Reporting a vulnerability

Please report privately through GitHub: open this repository's **Security** tab and choose **Report a vulnerability**. Do not open a public issue for a security problem.

Say what you found, how to reproduce it, and which version or commit you tested. **Never include private keys, passwords, tokens, or the hostnames and usernames of a real account.** Use placeholders such as `<username>` instead.

Stick is a personal open-source project maintained in spare time. I aim to reply within a week and to fix confirmed problems as quickly as their severity calls for.

## Supported versions

Only the latest release, and `main` before the first release, receive security fixes.

## Scope

In scope: how Stick stores and uses private keys, host key checking, what it sends to a server, the share extension and clipboard handling, and anything that could run a command the user did not tap.

Out of scope: weaknesses in a cluster or SSH server itself (report those to the cluster's operators), and problems that need a jailbroken or already compromised device.

## Security model

These are the design commitments for version 1. Each one is checked before release.

- **Private keys** live only in the iOS Keychain, as this-device-only items that need Face ID or the passcode to use. They are never exported, logged or synced; only the public key can be shown or copied.
- **Passwords** are never stored. A password or second-factor prompt is typed for each session.
- **Host keys** are pinned on first use, with the SHA-256 fingerprint shown. A changed key blocks the connection.
- **Nothing runs on its own.** Every command starts with a tap. There are no background or scheduled commands.
- **No telemetry.** No analytics or crash reports leave the phone. Logs stay on the device, with secrets redacted.
- **The clipboard** is read only when you paste.

## Dependencies

Stick pins exact dependency versions in `Package.resolved` and reviews the changes before updating any of them. Its SSH library, Citadel 0.12.1, takes its SSH protocol code from a contributor's fork of Apple's SwiftNIO SSH rather than from Apple's release; that fork carries a security fix the previous fork lacked.
