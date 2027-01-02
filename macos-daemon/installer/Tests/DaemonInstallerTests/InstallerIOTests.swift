import XCTest
@testable import DaemonInstaller

final class InstallerIOTests: XCTestCase {
    func testInstallCopiesDaemonAndRunsSetupCommandsInOrder() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let commandLog = temporaryDirectory.appendingPathComponent("commands.log")
        let bundledBinary = temporaryDirectory.appendingPathComponent("daemon")
        let script = """
        #!/bin/sh
        echo "$@" >> "\(commandLog.path)"
        """
        try script.write(to: bundledBinary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: bundledBinary.path
        )

        let installDirectory = temporaryDirectory
            .appendingPathComponent("installed", isDirectory: true)
        let installer = InstallerIO(
            bundledBinary: bundledBinary,
            installDirectory: installDirectory
        )

        _ = try await installer.installDaemon()

        let installedBinary = installDirectory
            .appendingPathComponent("agent-please-daemon")
        XCTAssertTrue(
            FileManager.default.isExecutableFile(atPath: installedBinary.path)
        )
        let commands = try String(contentsOf: commandLog, encoding: .utf8)
        XCTAssertEqual(
            commands,
            "login\napprove-remote-access\ninstall\n"
        )
    }

    func testInstallCopiesBundledStatusAppWithoutLaunchingIt() async throws {
        let temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }

        let bundledBinary = temporaryDirectory.appendingPathComponent("daemon")
        try "#!/bin/sh\nexit 0\n".write(
            to: bundledBinary,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: bundledBinary.path
        )
        let statusApp = temporaryDirectory
            .appendingPathComponent("Agent Please Daemon Status.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: statusApp.appendingPathComponent("Contents"),
            withIntermediateDirectories: true
        )
        let marker = statusApp.appendingPathComponent("Contents/marker")
        try "status".write(to: marker, atomically: true, encoding: .utf8)
        let applicationsDirectory = temporaryDirectory
            .appendingPathComponent("Applications", isDirectory: true)
        let installer = InstallerIO(
            bundledBinary: bundledBinary,
            installDirectory: temporaryDirectory.appendingPathComponent("daemon-bin"),
            statusApp: statusApp,
            applicationsDirectory: applicationsDirectory,
            launchStatusApp: false,
            verifyStatusAppSignature: false
        )

        _ = try await installer.installDaemon()

        let installedMarker = applicationsDirectory
            .appendingPathComponent("Agent Please Daemon Status.app")
            .appendingPathComponent("Contents/marker")
        XCTAssertEqual(
            try String(contentsOf: installedMarker, encoding: .utf8),
            "status"
        )
    }
}
