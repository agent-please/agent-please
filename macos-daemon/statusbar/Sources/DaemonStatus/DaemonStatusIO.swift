import AppKit
import Darwin
import Foundation

public enum DaemonStatusIOError: LocalizedError {
    case socketUnavailable
    case invalidSocketPath
    case requestFailed(String)
    case invalidResponse
    case daemon(String)

    public var errorDescription: String? {
        switch self {
        case .socketUnavailable:
            "The daemon is not running or its status socket is unavailable."
        case .invalidSocketPath:
            "The daemon status socket path is invalid."
        case let .requestFailed(message):
            message
        case .invalidResponse:
            "The daemon returned an invalid status response."
        case let .daemon(message):
            message
        }
    }
}

private struct LocalControlRequest: Encodable {
    let type: String
    let tag: String?

    init(type: String, tag: String? = nil) {
        self.type = type
        self.tag = tag
    }
}

enum LocalControlResponse: Decodable {
    case status(DaemonStatusSnapshot)
    case accepted(String)
    case error(String)

    private enum CodingKeys: String, CodingKey {
        case type
        case status
        case message
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "status":
            self = .status(
                try container.decode(DaemonStatusSnapshot.self, forKey: .status)
            )
        case "accepted":
            self = .accepted(
                try container.decode(String.self, forKey: .message)
            )
        case "error":
            self = .error(try container.decode(String.self, forKey: .message))
        default:
            throw DaemonStatusIOError.invalidResponse
        }
    }
}

public actor DaemonStatusIO {
    public nonisolated let isDebug: Bool

    private let socketPath: String
    private let webBaseURL: URL
    private let logDirectoryURL: URL

    public static var isDebugBundle: Bool {
        (Bundle.main.object(
            forInfoDictionaryKey: "AgentPleaseDaemonChannel"
        ) as? String) == "debug"
    }

    public init(
        socketPath: String? = nil,
        webBaseURL: URL? = nil,
        logDirectoryURL: URL? = nil
    ) {
        let environment = ProcessInfo.processInfo.environment
        let channel = environment["AGENT_PLEASE_DAEMON_CHANNEL"]
            ?? (Bundle.main.object(
                forInfoDictionaryKey: "AgentPleaseDaemonChannel"
            ) as? String)
            ?? "production"
        let isDebug = channel == "debug"
        self.isDebug = isDebug
        let dataDirectory = (environment["AGENT_PLEASE_DAEMON_DATA_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("agent-please", isDirectory: true)
            .appendingPathComponent(
                isDebug ? "daemon-debug" : "daemon",
                isDirectory: true
            )).standardizedFileURL
        self.socketPath = socketPath
            ?? dataDirectory.appendingPathComponent("daemon.sock").path
        self.webBaseURL = webBaseURL
            ?? environment["AGENT_PLEASE_DEBUG_WEB_BASE_URL"]
                .flatMap(URL.init(string:))
            ?? URL(
                string: isDebug
                    ? "http://localhost:8082"
                    : "https://agentp.lease"
            )!
        self.logDirectoryURL = logDirectoryURL
            ?? dataDirectory.appendingPathComponent("logs", isDirectory: true)
    }

    public func status() async throws -> DaemonStatusSnapshot {
        switch try await request(LocalControlRequest(type: "status")) {
        case let .status(status):
            return status
        case let .error(message):
            throw DaemonStatusIOError.daemon(message)
        case .accepted:
            throw DaemonStatusIOError.invalidResponse
        }
    }

    public func reconnect() async throws {
        switch try await request(LocalControlRequest(type: "reconnect")) {
        case .accepted, .status:
            return
        case let .error(message):
            throw DaemonStatusIOError.daemon(message)
        }
    }

    public func installUpdate(tag: String) async throws {
        switch try await request(
            LocalControlRequest(type: "update_install", tag: tag)
        ) {
        case .accepted, .status:
            return
        case let .error(message):
            throw DaemonStatusIOError.daemon(message)
        }
    }

    @MainActor
    public func openDevices() {
        NSWorkspace.shared.open(
            webBaseURL.appendingPathComponent("devices")
        )
    }

    @MainActor
    public func openLogs() {
        try? FileManager.default.createDirectory(
            at: logDirectoryURL,
            withIntermediateDirectories: true
        )
        NSWorkspace.shared.activateFileViewerSelecting([logDirectoryURL])
    }

    @MainActor
    public func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", Bundle.main.bundlePath]
        try? process.run()
        NSApplication.shared.terminate(nil)
    }

    private func request(
        _ request: LocalControlRequest
    ) async throws -> LocalControlResponse {
        let requestData = try JSONEncoder().encode(request)
        let responseData = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let data = try Self.exchange(
                        request: requestData,
                        socketPath: self.socketPath
                    )
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(LocalControlResponse.self, from: responseData)
    }

    private static func exchange(request: Data, socketPath: String) throws -> Data {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw DaemonStatusIOError.socketUnavailable
        }
        defer { close(descriptor) }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count < pathCapacity else {
            throw DaemonStatusIOError.invalidSocketPath
        }
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.copyBytes(from: pathBytes)
        }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &timeout,
            socklen_t(MemoryLayout<timeval>.size)
        )
        let addressLength = socklen_t(
            MemoryLayout<sa_family_t>.size + pathBytes.count + 1
        )
        let connectResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                connect(descriptor, address, addressLength)
            }
        }
        guard connectResult == 0 else {
            throw DaemonStatusIOError.socketUnavailable
        }

        var payload = request
        payload.append(0x0A)
        try payload.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = write(
                    descriptor,
                    bytes.baseAddress!.advanced(by: offset),
                    bytes.count - offset
                )
                guard written > 0 else {
                    throw DaemonStatusIOError.requestFailed(
                        "Could not send the daemon status request."
                    )
                }
                offset += written
            }
        }

        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count > 0 {
                response.append(contentsOf: buffer[..<count])
                if response.contains(0x0A) {
                    break
                }
            } else if count == 0 {
                break
            } else {
                throw DaemonStatusIOError.requestFailed(
                    "The daemon did not respond to the status request."
                )
            }
        }
        guard let newline = response.firstIndex(of: 0x0A) else {
            throw DaemonStatusIOError.invalidResponse
        }
        return response.prefix(upTo: newline)
    }
}