import AppKit
import Foundation

public actor InstallerMachine {
    public enum State: Equatable, Sendable {
        case ready
        case installing
        case completed
        case failed(String)
    }

    public enum Event: Equatable, Sendable {
        case installRequested
        case installSucceeded
        case installFailed(String)
        case openDevicesRequested
        case cancelRequested
    }

    public enum Effect: Equatable, Sendable {
        case installDaemon
        case openDevices
        case quit
    }

    public struct Transition: Equatable, Sendable {
        public let state: State
        public let effects: [Effect]

        public init(state: State, effects: [Effect] = []) {
            self.state = state
            self.effects = effects
        }
    }

    public private(set) var state: State = .ready

    public init() {}

    @discardableResult
    public func send(_ event: Event) -> Transition {
        let transition = Self.transition(from: state, on: event)
        state = transition.state
        return transition
    }

    public static func transition(from state: State, on event: Event) -> Transition {
        switch (state, event) {
        case (.ready, .installRequested), (.failed, .installRequested):
            return Transition(state: .installing, effects: [.installDaemon])
        case (.installing, .installSucceeded):
            return Transition(state: .completed, effects: [.openDevices])
        case let (.installing, .installFailed(message)):
            return Transition(state: .failed(message))
        case (.completed, .openDevicesRequested):
            return Transition(state: .completed, effects: [.openDevices])
        case (.ready, .cancelRequested), (.failed, .cancelRequested), (.completed, .cancelRequested):
            return Transition(state: state, effects: [.quit])
        default:
            return Transition(state: state)
        }
    }
}

struct InstallerError: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}

actor InstallerIO {
    private let bundledBinaryOverride: URL?
    private let installDirectoryOverride: URL?
    private let statusAppOverride: URL?
    private let applicationsDirectoryOverride: URL?
    private let launchStatusApp: Bool
    private let verifyStatusAppSignature: Bool

    init(
        bundledBinary: URL? = nil,
        installDirectory: URL? = nil,
        statusApp: URL? = nil,
        applicationsDirectory: URL? = nil,
        launchStatusApp: Bool = true,
        verifyStatusAppSignature: Bool = true
    ) {
        self.bundledBinaryOverride = bundledBinary
        self.installDirectoryOverride = installDirectory
        self.statusAppOverride = statusApp
        self.applicationsDirectoryOverride = applicationsDirectory
        self.launchStatusApp = launchStatusApp
        self.verifyStatusAppSignature = verifyStatusAppSignature
    }

    func installDaemon() throws -> String {
        let fileManager = FileManager.default
        let installDirectory: URL
        if let installDirectoryOverride {
            installDirectory = installDirectoryOverride
        } else {
            let applicationSupport = try fileManager.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            installDirectory = applicationSupport
                .appendingPathComponent("Agent Please", isDirectory: true)
                .appendingPathComponent("Daemon", isDirectory: true)
        }
        try fileManager.createDirectory(
            at: installDirectory,
            withIntermediateDirectories: true
        )

        let bundledBinary = bundledBinaryOverride ?? Bundle.main.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("agent-please-daemon")
        guard fileManager.isReadableFile(atPath: bundledBinary.path) else {
            throw InstallerError(
                message: "The installer could not find its bundled daemon."
            )
        }

        let installedBinary = installDirectory
            .appendingPathComponent("agent-please-daemon")
        if fileManager.fileExists(atPath: installedBinary.path) {
            try fileManager.removeItem(at: installedBinary)
        }
        try fileManager.copyItem(at: bundledBinary, to: installedBinary)
        try fileManager.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: installedBinary.path
        )

        let environment = Self.productionEnvironment()
        var output = ""
        output += try run(installedBinary, arguments: ["login"], environment: environment)
        output += try run(
            installedBinary,
            arguments: ["approve-remote-access"],
            environment: environment
        )
        output += try run(
            installedBinary,
            arguments: ["install"],
            environment: environment
        )
        try installStatusApp(fileManager: fileManager)
        return output
    }

    private func installStatusApp(fileManager: FileManager) throws {
        let bundledStatusApp = statusAppOverride ?? Bundle.main.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent(
                "Agent Please Daemon Status.app",
                isDirectory: true
            )
        guard fileManager.fileExists(atPath: bundledStatusApp.path) else {
            return
        }
        if verifyStatusAppSignature {
            let verification = Process()
            verification.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            verification.arguments = [
                "--verify",
                "--strict",
                "--verbose=2",
                bundledStatusApp.path
            ]
            try verification.run()
            verification.waitUntilExit()
            guard verification.terminationStatus == 0 else {
                throw InstallerError(
                    message: "The bundled status app signature is invalid."
                )
            }
        }
        let applicationsDirectory = applicationsDirectoryOverride
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications", isDirectory: true)
        try fileManager.createDirectory(
            at: applicationsDirectory,
            withIntermediateDirectories: true
        )
        let installedStatusApp = applicationsDirectory
            .appendingPathComponent(
                "Agent Please Daemon Status.app",
                isDirectory: true
            )
        for application in NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.atmzaiinformationtechnologyltd.agentplease.daemon.status"
        ) {
            application.terminate()
        }
        if fileManager.fileExists(atPath: installedStatusApp.path) {
            try fileManager.removeItem(at: installedStatusApp)
        }
        let copy = Process()
        copy.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        copy.arguments = [bundledStatusApp.path, installedStatusApp.path]
        try copy.run()
        copy.waitUntilExit()
        guard copy.terminationStatus == 0 else {
            throw InstallerError(
                message: "The status app could not be installed."
            )
        }
        guard launchStatusApp else {
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", installedStatusApp.path]
        try process.run()
    }

    private static func productionEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        for key in [
            "AGENT_PLEASE_DATA_DIR",
            "AGENT_PLEASE_API_BASE_URL",
            "AGENT_PLEASE_WEB_BASE_URL",
            "AGENT_PLEASE_DEVICE_NAME"
        ] {
            environment.removeValue(forKey: key)
        }
        environment["AGENT_PLEASE_DAEMON_CHANNEL"] = "production"
        return environment
    }

    private func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]
    ) throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        try process.run()
        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: outputData, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw InstallerError(
                message: output.isEmpty
                    ? "The daemon installer exited with status \(process.terminationStatus)."
                    : output
            )
        }
        return output
    }
}
