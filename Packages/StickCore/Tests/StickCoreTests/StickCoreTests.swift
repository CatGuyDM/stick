import StickCore
import Testing

@Suite("StickCore skeleton")
struct StickCoreTests {
    @Test("Citadel builds and links")
    func citadelLinks() {
        #expect(StickCore.sshClientTypeName == "SSHClient")
    }

    @Test("Version is set")
    func versionIsSet() {
        #expect(!StickCore.version.isEmpty)
    }
}
