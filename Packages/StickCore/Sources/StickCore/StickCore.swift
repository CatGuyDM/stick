import Citadel

/// Stick's testable core.
///
/// In M0 the package holds only this placeholder, which proves that it builds
/// and links Citadel. Later milestones add the SSH, key, Slurm and text code in
/// subfolders next to this file: `SSH/`, `Security/`, `Slurm/` and `Text/`.
public enum StickCore {
    /// Version of the core package, shown on the app's placeholder screen.
    public static let version = "0.1.0"

    /// The name of Citadel's SSH client type. Referencing the type makes the
    /// build fail if Citadel stops compiling or linking.
    public static let sshClientTypeName = String(describing: SSHClient.self)
}
