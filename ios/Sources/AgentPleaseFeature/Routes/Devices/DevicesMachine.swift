import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

public enum DaemonDeviceRole: String, Codable, Equatable, Sendable {
    case desktop
    case controller
}

public struct DaemonDevice: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let role: DaemonDeviceRole
    public let name: String
    public let hostname: String?

    public init(
        id: String,
        role: DaemonDeviceRole,
        name: String,
        hostname: String? = nil
    ) {
        self.id = id
        self.role = role
        self.name = name
        self.hostname = hostname
    }
}

public enum DaemonTaskState: String, Codable, Equatable, Sendable {
    case queued
    case preparing
    case running
    case stopping
    case stopped
    case succeeded
    case failed

    public var isTerminal: Bool {
        switch self {
        case .stopped, .succeeded, .failed:
            true
        case .queued, .preparing, .running, .stopping:
            false
        }
    }
}

public struct DaemonTaskSnapshot: Codable, Equatable, Identifiable, Sendable {
    public let taskId: String
    public let goal: String
    public let state: DaemonTaskState
    public let provider: String?
    public let stepCount: Int
    public let toolCount: Int
    public let message: String?

    public var id: String { taskId }

    public init(
        taskId: String,
        goal: String,
        state: DaemonTaskState,
        provider: String? = nil,
        stepCount: Int = 0,
        toolCount: Int = 0,
        message: String? = nil
    ) {
        self.taskId = taskId
        self.goal = goal
        self.state = state
        self.provider = provider
        self.stepCount = stepCount
        self.toolCount = toolCount
        self.message = message
    }

    private enum CodingKeys: String, CodingKey {
        case taskId = "task_id"
        case goal
        case state
        case provider
        case stepCount = "step_count"
        case toolCount = "tool_count"
        case message
    }
}

public struct DaemonUpdate: Equatable, Sendable {
    public let version: String
    public let tag: String
    public let releaseURL: URL

    public init(version: String, tag: String, releaseURL: URL) {
        self.version = version
        self.tag = tag
        self.releaseURL = releaseURL
    }
}

public enum DaemonUpdateStatus: String, Equatable, Sendable {
    case idle
    case installing
    case installed
    case failed
}

public enum DaemonEvent: Equatable, Sendable {
    case taskSnapshot(DaemonTaskSnapshot)
    case taskOutput(String)
    case taskCompleted(String)
    case taskFailed(String)
    case taskStopped
    case permissionRequested(requestId: String, title: String, detail: String)
    case toolStarted(callId: String, name: String)
    case toolCompleted(callId: String, name: String, output: String, isError: Bool)
    case updateAvailable(DaemonUpdate)
    case updateInstalling(String)
    case updateInstalled(String)
    case updateFailed(String)
    case commandRejected(commandId: String, message: String)
    case pong
}

extension DaemonEvent: Decodable {
    private struct TaskOutputPayload: Decodable {
        let text: String
    }

    private struct TaskCompletedPayload: Decodable {
        let summary: String
    }

    private struct TaskFailedPayload: Decodable {
        let message: String
    }

    private struct PermissionPayload: Decodable {
        let requestId: String
        let title: String
        let detail: String

        private enum CodingKeys: String, CodingKey {
            case requestId = "request_id"
            case title
            case detail
        }
    }

    private struct ToolStartedPayload: Decodable {
        let callId: String
        let name: String

        private enum CodingKeys: String, CodingKey {
            case callId = "call_id"
            case name
        }
    }

    private struct ToolCompletedPayload: Decodable {
        let callId: String
        let name: String
        let output: String
        let isError: Bool

        private enum CodingKeys: String, CodingKey {
            case callId = "call_id"
            case name
            case output
            case isError = "is_error"
        }
    }

    private struct UpdateAvailablePayload: Decodable {
        let version: String
        let tag: String
        let releaseURL: URL

        private enum CodingKeys: String, CodingKey {
            case version
            case tag
            case releaseURL = "release_url"
        }
    }

    private struct UpdateVersionPayload: Decodable {
        let version: String
    }

    private struct UpdateFailedPayload: Decodable {
        let message: String
    }

    private struct CommandRejectedPayload: Decodable {
        let commandId: String
        let message: String

        private enum CodingKeys: String, CodingKey {
            case commandId = "command_id"
            case message
        }
    }

    private enum CodingKeys: String, CodingKey {
        case taskSnapshot = "task_snapshot"
        case taskOutput = "task_output"
        case taskCompleted = "task_completed"
        case taskFailed = "task_failed"
        case permissionRequested = "permission_requested"
        case toolStarted = "tool_started"
        case toolCompleted = "tool_completed"
        case updateAvailable = "update_available"
        case updateInstalling = "update_installing"
        case updateInstalled = "update_installed"
        case updateFailed = "update_failed"
        case commandRejected = "command_rejected"
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let value = try? single.decode(String.self) {
            switch value {
            case "task_stopped":
                self = .taskStopped
                return
            case "pong":
                self = .pong
                return
            default:
                break
            }
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let snapshot = try container.decodeIfPresent(
            DaemonTaskSnapshot.self,
            forKey: .taskSnapshot
        ) {
            self = .taskSnapshot(snapshot)
        } else if let output = try container.decodeIfPresent(
            TaskOutputPayload.self,
            forKey: .taskOutput
        ) {
            self = .taskOutput(output.text)
        } else if let completed = try container.decodeIfPresent(
            TaskCompletedPayload.self,
            forKey: .taskCompleted
        ) {
            self = .taskCompleted(completed.summary)
        } else if let failed = try container.decodeIfPresent(
            TaskFailedPayload.self,
            forKey: .taskFailed
        ) {
            self = .taskFailed(failed.message)
        } else if let permission = try container.decodeIfPresent(
            PermissionPayload.self,
            forKey: .permissionRequested
        ) {
            self = .permissionRequested(
                requestId: permission.requestId,
                title: permission.title,
                detail: permission.detail
            )
        } else if let tool = try container.decodeIfPresent(
            ToolStartedPayload.self,
            forKey: .toolStarted
        ) {
            self = .toolStarted(callId: tool.callId, name: tool.name)
        } else if let tool = try container.decodeIfPresent(
            ToolCompletedPayload.self,
            forKey: .toolCompleted
        ) {
            self = .toolCompleted(
                callId: tool.callId,
                name: tool.name,
                output: tool.output,
                isError: tool.isError
            )
        } else if let update = try container.decodeIfPresent(
            UpdateAvailablePayload.self,
            forKey: .updateAvailable
        ) {
            self = .updateAvailable(
                DaemonUpdate(
                    version: update.version,
                    tag: update.tag,
                    releaseURL: update.releaseURL
                )
            )
        } else if let update = try container.decodeIfPresent(
            UpdateVersionPayload.self,
            forKey: .updateInstalling
        ) {
            self = .updateInstalling(update.version)
        } else if let update = try container.decodeIfPresent(
            UpdateVersionPayload.self,
            forKey: .updateInstalled
        ) {
            self = .updateInstalled(update.version)
        } else if let update = try container.decodeIfPresent(
            UpdateFailedPayload.self,
            forKey: .updateFailed
        ) {
            self = .updateFailed(update.message)
        } else if let rejected = try container.decodeIfPresent(
            CommandRejectedPayload.self,
            forKey: .commandRejected
        ) {
            self = .commandRejected(
                commandId: rejected.commandId,
                message: rejected.message
            )
        } else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Unknown daemon event")
            )
        }
    }
}

public struct DaemonEventEnvelope: Decodable, Equatable, Sendable {
    public let version: Int
    public let sequence: UInt64
    public let taskId: String?
    public let occurredAtMs: Int64
    public let event: DaemonEvent

    private enum CodingKeys: String, CodingKey {
        case version
        case sequence
        case taskId = "task_id"
        case occurredAtMs = "occurred_at_ms"
        case event
    }
}

public enum DaemonCommand: Equatable, Sendable {
    case subscribe(afterSequence: UInt64?)
    case taskStart(goal: String)
    case taskStop
    case taskInput(text: String)
    case permissionDecision(requestId: String, approved: Bool)
    case updateInstall(tag: String)
    case ping
}

public struct DaemonCommandEnvelope: Equatable, Sendable {
    public let commandId: String
    public let taskId: String?
    public let issuedAtMs: Int64
    public let command: DaemonCommand

    public init(
        commandId: String = UUID().uuidString,
        taskId: String? = nil,
        issuedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
        command: DaemonCommand
    ) {
        self.commandId = commandId
        self.taskId = taskId
        self.issuedAtMs = issuedAtMs
        self.command = command
    }
}

public enum DaemonIncomingFrame: Equatable, Sendable {
    case presence([DaemonDevice])
    case event(from: DaemonDevice, envelope: DaemonEventEnvelope)
    case error(code: String, message: String)
}

public enum DaemonProtocol {
    public static func decodeFrame(_ data: Data) -> DaemonIncomingFrame? {
        struct Frame: Decodable {
            let type: String
            let devices: [DaemonDevice]?
            let from: DaemonDevice?
            let payload: DaemonEventEnvelope?
            let error: ErrorPayload?
        }
        struct ErrorPayload: Decodable {
            let code: String
            let message: String
        }

        guard let frame = try? JSONDecoder().decode(Frame.self, from: data) else {
            return nil
        }
        switch frame.type {
        case "presence":
            return frame.devices.map(DaemonIncomingFrame.presence)
        case "agent.event":
            guard let from = frame.from, let envelope = frame.payload else {
                return nil
            }
            return .event(from: from, envelope: envelope)
        case "error":
            guard let error = frame.error else {
                return nil
            }
            return .error(code: error.code, message: error.message)
        default:
            return nil
        }
    }

    public static func encodeCommand(_ envelope: DaemonCommandEnvelope) -> Data? {
        struct CommandEnvelopePayload: Encodable {
            let version: Int
            let commandId: String
            let taskId: String?
            let issuedAtMs: Int64
            let command: CommandPayload

            private enum CodingKeys: String, CodingKey {
                case version
                case commandId = "command_id"
                case taskId = "task_id"
                case issuedAtMs = "issued_at_ms"
                case command
            }
        }

        struct SubscribePayload: Encodable {
            let afterSequence: UInt64?

            private enum CodingKeys: String, CodingKey {
                case afterSequence = "after_sequence"
            }
        }

        struct GoalPayload: Encodable {
            let goal: String
        }

        struct TextPayload: Encodable {
            let text: String
        }

        struct PermissionPayload: Encodable {
            let requestId: String
            let approved: Bool

            private enum CodingKeys: String, CodingKey {
                case requestId = "request_id"
                case approved
            }
        }

        struct UpdateInstallPayload: Encodable {
            let tag: String
        }

        enum CommandPayload: Encodable {
            case subscribe(SubscribePayload)
            case taskStart(GoalPayload)
            case taskStop
            case taskInput(TextPayload)
            case permissionDecision(PermissionPayload)
            case updateInstall(UpdateInstallPayload)
            case ping

            private enum CodingKeys: String, CodingKey {
                case subscribe
                case taskStart = "task_start"
                case taskInput = "task_input"
                case permissionDecision = "permission_decision"
                case updateInstall = "update_install"
            }

            func encode(to encoder: Encoder) throws {
                switch self {
                case let .subscribe(payload):
                    var container = encoder.container(keyedBy: CodingKeys.self)
                    try container.encode(payload, forKey: .subscribe)
                case let .taskStart(payload):
                    var container = encoder.container(keyedBy: CodingKeys.self)
                    try container.encode(payload, forKey: .taskStart)
                case .taskStop:
                    var container = encoder.singleValueContainer()
                    try container.encode("task_stop")
                case let .taskInput(payload):
                    var container = encoder.container(keyedBy: CodingKeys.self)
                    try container.encode(payload, forKey: .taskInput)
                case let .permissionDecision(payload):
                    var container = encoder.container(keyedBy: CodingKeys.self)
                    try container.encode(payload, forKey: .permissionDecision)
                case let .updateInstall(payload):
                    var container = encoder.container(keyedBy: CodingKeys.self)
                    try container.encode(payload, forKey: .updateInstall)
                case .ping:
                    var container = encoder.singleValueContainer()
                    try container.encode("ping")
                }
            }
        }

        let command: CommandPayload
        switch envelope.command {
        case let .subscribe(afterSequence):
            command = .subscribe(SubscribePayload(afterSequence: afterSequence))
        case let .taskStart(goal):
            command = .taskStart(GoalPayload(goal: goal))
        case .taskStop:
            command = .taskStop
        case let .taskInput(text):
            command = .taskInput(TextPayload(text: text))
        case let .permissionDecision(requestId, approved):
            command = .permissionDecision(
                PermissionPayload(requestId: requestId, approved: approved)
            )
        case let .updateInstall(tag):
            command = .updateInstall(UpdateInstallPayload(tag: tag))
        case .ping:
            command = .ping
        }
        return try? JSONEncoder().encode(
            CommandEnvelopePayload(
                version: 1,
                commandId: envelope.commandId,
                taskId: envelope.taskId,
                issuedAtMs: envelope.issuedAtMs,
                command: command
            )
        )
    }
}

@MainActor
public protocol DeviceSignalingConnection: AnyObject {
    func send(_ data: Data) async throws
    func cancel()
}

public struct DeviceSignalingActors: Sendable {
    public typealias Open = @MainActor (
        String,
        @escaping @MainActor () -> Void,
        @escaping @MainActor (Data) -> Void,
        @escaping @MainActor (String?) -> Void
    ) -> any DeviceSignalingConnection

    public var open: Open
    public var send: @MainActor (any DeviceSignalingConnection, Data) async throws -> Void
    public var cancel: @MainActor (any DeviceSignalingConnection) -> Void

    public init(
        open: @escaping Open,
        send: @escaping @MainActor (any DeviceSignalingConnection, Data) async throws -> Void,
        cancel: @escaping @MainActor (any DeviceSignalingConnection) -> Void
    ) {
        self.open = open
        self.send = send
        self.cancel = cancel
    }

    public static func live(
        baseURL: URL,
        controllerID: String,
        controllerName: String
    ) -> DeviceSignalingActors {
        DeviceSignalingActors(
            open: { userID, onOpen, onFrame, onClose in
                let resource = DeviceSignalingResource(
                    baseURL: baseURL,
                    userID: userID,
                    controllerID: controllerID,
                    controllerName: controllerName,
                    onOpen: onOpen,
                    onFrame: onFrame,
                    onClose: onClose
                )
                resource.start()
                return resource
            },
            send: { connection, data in
                try await connection.send(data)
            },
            cancel: { connection in
                connection.cancel()
            }
        )
    }
}

@MainActor
@Observable
public final class ConnectedDevicesMachine {
    public enum ConnectionState: Equatable, Sendable {
        case idle
        case connecting
        case connected
        case failed(String)
    }

    public struct State: Equatable, Sendable {
        public var connection: ConnectionState = .idle
        public var devices: [DaemonDevice] = []

        public init(
            connection: ConnectionState = .idle,
            devices: [DaemonDevice] = []
        ) {
            self.connection = connection
            self.devices = devices
        }
    }

    public enum Event: Equatable, Sendable {
        case startRequested(userID: String)
        case socketOpened
        case frameReceived(Data)
        case socketClosed(String?)
        case stopRequested
    }

    public enum Effect: Equatable, Sendable {
        case open(userID: String)
        case close
    }

    public struct Transition: Equatable, Sendable {
        public let state: State
        public let effect: Effect?

        public init(state: State, effect: Effect? = nil) {
            self.state = state
            self.effect = effect
        }
    }

    public private(set) var state: State

    private let controllerID: String
    private let controllerName: String
    private let baseURL: URL
    private let actors: DeviceSignalingActors
    private var connection: (any DeviceSignalingConnection)?

    public init(
        state: State = State(),
        baseURL: URL? = nil,
        controllerID: String = UUID().uuidString,
        controllerName: String = ConnectedDevicesMachine.defaultControllerName,
        actors: DeviceSignalingActors? = nil
    ) {
        self.state = state
        self.controllerID = controllerID
        self.controllerName = controllerName
        self.baseURL = baseURL ?? Self.defaultBaseURL
        self.actors = actors ?? DeviceSignalingActors.live(
            baseURL: self.baseURL,
            controllerID: controllerID,
            controllerName: controllerName
        )
    }

    public func send(_ event: Event) {
        let transition = Self.transition(from: state, on: event)
        state = transition.state
        run(transition.effect)
    }

    public static func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch event {
        case let .startRequested(userID):
            switch state.connection {
            case .connecting, .connected:
                return Transition(state: state)
            case .idle, .failed:
                return Transition(
                    state: State(connection: .connecting, devices: state.devices),
                    effect: .open(userID: userID)
                )
            }

        case .socketOpened:
            switch state.connection {
            case .connecting, .failed:
                return Transition(state: State(connection: .connected, devices: state.devices))
            case .idle, .connected:
                return Transition(state: state)
            }

        case let .frameReceived(data):
            let canReceivePresence: Bool
            switch state.connection {
            case .connecting, .connected, .failed:
                canReceivePresence = true
            case .idle:
                canReceivePresence = false
            }
            guard canReceivePresence,
                  let frame = DaemonProtocol.decodeFrame(data),
                  case let .presence(devices) = frame else {
                return Transition(state: state)
            }
            let daemons = devices
                .filter { $0.role == .desktop }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return Transition(state: State(connection: .connected, devices: daemons))

        case let .socketClosed(message):
            switch state.connection {
            case .idle:
                return Transition(state: state)
            case .connecting, .connected, .failed:
                return Transition(
                    state: State(
                        connection: .failed(message ?? "The devices connection closed."),
                        devices: []
                    )
                )
            }

        case .stopRequested:
            return Transition(
                state: State(connection: .idle, devices: []),
                effect: .close
            )
        }
    }

    private func run(_ effect: Effect?) {
        guard let effect else {
            return
        }
        switch effect {
        case let .open(userID):
            connection?.cancel()
            connection = actors.open(
                userID,
                { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.send(.socketOpened)
                    }
                },
                { [weak self] data in
                    Task { @MainActor [weak self] in
                        self?.send(.frameReceived(data))
                    }
                },
                { [weak self] message in
                    Task { @MainActor [weak self] in
                        self?.send(.socketClosed(message))
                    }
                }
            )
        case .close:
            connection?.cancel()
            connection = nil
        }
    }

    public static var defaultBaseURL: URL {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment[
            "AGENT_PLEASE_API_BASE_URL"
        ],
            let url = URL(string: value) {
            return url
        }
        #endif
        return URL(string: "https://api.agentp.lease")!
    }

    public static var defaultControllerName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        "Apple device"
        #endif
    }
}

@MainActor
@Observable
public final class RemoteDeviceMachine {
    public enum Phase: Equatable, Sendable {
        case connecting
        case connected
        case failed(String)
        case disconnected
    }

    public struct Activity: Equatable, Identifiable, Sendable {
        public let id: String
        public let text: String
        public let isError: Bool
    }

    public struct State: Equatable, Sendable {
        public let device: DaemonDevice
        public var phase: Phase
        public var snapshots: [String: DaemonTaskSnapshot]
        public var taskOrder: [String]
        public var selectedTaskID: String?
        public var activities: [Activity]
        public var lastSequence: UInt64?
        public var availableUpdate: DaemonUpdate?
        public var updateStatus: DaemonUpdateStatus
        public var updateError: String?

        public init(
            device: DaemonDevice,
            phase: Phase = .connecting,
            snapshots: [String: DaemonTaskSnapshot] = [:],
            taskOrder: [String] = [],
            selectedTaskID: String? = nil,
            activities: [Activity] = [],
            lastSequence: UInt64? = nil,
            availableUpdate: DaemonUpdate? = nil,
            updateStatus: DaemonUpdateStatus = .idle,
            updateError: String? = nil
        ) {
            self.device = device
            self.phase = phase
            self.snapshots = snapshots
            self.taskOrder = taskOrder
            self.selectedTaskID = selectedTaskID
            self.activities = activities
            self.lastSequence = lastSequence
            self.availableUpdate = availableUpdate
            self.updateStatus = updateStatus
            self.updateError = updateError
        }
    }

    public enum Event: Equatable, Sendable {
        case startRequested
        case socketOpened
        case frameReceived(Data)
        case socketClosed(String?)
        case taskStartRequested(String)
        case taskStopRequested
        case taskSelected(String)
        case updateInstallRequested
        case updateDismissed
        case retryRequested
        case disconnectRequested
    }

    public enum Effect: Equatable, Sendable {
        case open
        case close
        case send([DaemonCommandEnvelope])
    }

    public struct Transition: Equatable, Sendable {
        public let state: State
        public let effect: Effect?

        public init(state: State, effect: Effect? = nil) {
            self.state = state
            self.effect = effect
        }
    }

    public private(set) var state: State

    private let controllerID: String
    private let controllerName: String
    private let userID: String
    private let baseURL: URL
    private let actors: DeviceSignalingActors
    private var connection: (any DeviceSignalingConnection)?

    public init(
        device: DaemonDevice,
        userID: String,
        state: State? = nil,
        baseURL: URL? = nil,
        controllerID: String = UUID().uuidString,
        controllerName: String = RemoteDeviceMachine.defaultControllerName,
        actors: DeviceSignalingActors? = nil
    ) {
        self.state = state ?? State(device: device)
        self.userID = userID
        self.controllerID = controllerID
        self.controllerName = controllerName
        self.baseURL = baseURL ?? Self.defaultBaseURL
        self.actors = actors ?? DeviceSignalingActors.live(
            baseURL: self.baseURL,
            controllerID: controllerID,
            controllerName: controllerName
        )
    }

    public func send(_ event: Event) {
        let transition = Self.transition(from: state, on: event)
        state = transition.state
        run(transition.effect)
    }

    public static func transition(
        from state: State,
        on event: Event
    ) -> Transition {
        switch event {
        case .startRequested:
            guard case .disconnected = state.phase else {
                return Transition(state: state)
            }
            var next = state
            next.phase = .connecting
            return Transition(state: next, effect: .open)

        case .socketOpened:
            let commands = [
                DaemonCommandEnvelope(
                    taskId: nil,
                    command: .subscribe(afterSequence: state.lastSequence ?? 0)
                ),
                DaemonCommandEnvelope(command: .ping)
            ]
            return Transition(state: state, effect: .send(commands))

        case let .frameReceived(data):
            guard let frame = DaemonProtocol.decodeFrame(data) else {
                return Transition(state: state)
            }
            switch frame {
            case .presence:
                return Transition(state: state)
            case let .error(_, message):
                var next = state
                next.phase = .failed(message)
                return Transition(state: next)
            case let .event(from, envelope):
                guard from.id == state.device.id else {
                    return Transition(state: state)
                }
                var next = state
                if next.phase != .disconnected {
                    next.phase = .connected
                }
                if envelope.sequence > (next.lastSequence ?? 0) {
                    next.lastSequence = envelope.sequence
                }
                switch envelope.event {
                case let .taskSnapshot(snapshot):
                    if next.snapshots[snapshot.taskId] == nil {
                        next.taskOrder.append(snapshot.taskId)
                    }
                    next.snapshots[snapshot.taskId] = snapshot
                    if next.selectedTaskID == nil {
                        next.selectedTaskID = snapshot.taskId
                    }
                case let .taskOutput(text):
                    next.activities = appendActivity(
                        to: next.activities,
                        sequence: envelope.sequence,
                        text: text,
                        isError: false
                    )
                case let .taskCompleted(summary):
                    next.activities = appendActivity(
                        to: next.activities,
                        sequence: envelope.sequence,
                        text: summary,
                        isError: false
                    )
                case let .taskFailed(message):
                    next.activities = appendActivity(
                        to: next.activities,
                        sequence: envelope.sequence,
                        text: message,
                        isError: true
                    )
                case .taskStopped:
                    next.activities = appendActivity(
                        to: next.activities,
                        sequence: envelope.sequence,
                        text: "The task was stopped.",
                        isError: false
                    )
                case let .permissionRequested(_, title, detail):
                    next.activities = appendActivity(
                        to: next.activities,
                        sequence: envelope.sequence,
                        text: "\(title): \(detail)",
                        isError: false
                    )
                case let .toolStarted(_, name):
                    next.activities = appendActivity(
                        to: next.activities,
                        sequence: envelope.sequence,
                        text: "Using \(name)…",
                        isError: false
                    )
                case let .toolCompleted(_, name, output, isError):
                    let text = output.isEmpty
                        ? (isError ? "\(name) failed." : "\(name) completed.")
                        : output
                    next.activities = appendActivity(
                        to: next.activities,
                        sequence: envelope.sequence,
                        text: text,
                        isError: isError
                    )
                case let .updateAvailable(update):
                    next.availableUpdate = update
                    next.updateStatus = .idle
                    next.updateError = nil
                case .updateInstalling:
                    next.updateStatus = .installing
                    next.updateError = nil
                case .updateInstalled:
                    next.updateStatus = .installed
                    next.updateError = nil
                case let .updateFailed(message):
                    next.updateStatus = .failed
                    next.updateError = message
                case let .commandRejected(_, message):
                    next.activities = appendActivity(
                        to: next.activities,
                        sequence: envelope.sequence,
                        text: message,
                        isError: true
                    )
                case .pong:
                    break
                }
                return Transition(state: next)
            }

        case let .socketClosed(message):
            guard state.phase != .disconnected else {
                return Transition(state: state)
            }
            var next = state
            next.phase = .failed(message ?? "The device connection closed.")
            return Transition(state: next)

        case let .taskStartRequested(goal):
            let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, state.phase == .connected else {
                return Transition(state: state)
            }
            let taskID = UUID().uuidString
            var next = state
            next.selectedTaskID = taskID
            return Transition(
                state: next,
                effect: .send([
                    DaemonCommandEnvelope(
                        taskId: taskID,
                        command: .taskStart(goal: trimmed)
                    )
                ])
            )

        case .taskStopRequested:
            guard state.phase == .connected,
                  let taskID = state.selectedTaskID ?? state.taskOrder.last else {
                return Transition(state: state)
            }
            return Transition(
                state: state,
                effect: .send([
                    DaemonCommandEnvelope(taskId: taskID, command: .taskStop)
                ])
            )

        case let .taskSelected(taskID):
            guard state.snapshots[taskID] != nil else {
                return Transition(state: state)
            }
            var next = state
            next.selectedTaskID = taskID
            return Transition(state: next)

        case .updateInstallRequested:
            guard state.phase == .connected,
                  let update = state.availableUpdate else {
                return Transition(state: state)
            }
            var next = state
            next.updateStatus = .installing
            next.updateError = nil
            return Transition(
                state: next,
                effect: .send([
                    DaemonCommandEnvelope(command: .updateInstall(tag: update.tag))
                ])
            )

        case .updateDismissed:
            var next = state
            next.availableUpdate = nil
            next.updateStatus = .idle
            next.updateError = nil
            return Transition(state: next)

        case .retryRequested:
            var next = state
            next.phase = .connecting
            next.lastSequence = nil
            if next.updateStatus == .installed {
                next.availableUpdate = nil
                next.updateStatus = .idle
                next.updateError = nil
            } else if next.updateStatus == .installing {
                next.updateStatus = .idle
            }
            return Transition(state: next, effect: .open)

        case .disconnectRequested:
            var next = state
            next.phase = .disconnected
            return Transition(state: next, effect: .close)
        }
    }

    private static func appendActivity(
        to activities: [Activity],
        sequence: UInt64,
        text: String,
        isError: Bool
    ) -> [Activity] {
        let id = "event-\(sequence)"
        guard !activities.contains(where: { $0.id == id }) else {
            return activities
        }
        var next = activities
        next.append(Activity(id: id, text: text, isError: isError))
        if next.count > 200 {
            next.removeFirst(next.count - 200)
        }
        return next
    }

    private func run(_ effect: Effect?) {
        guard let effect else {
            return
        }
        switch effect {
        case .open:
            connection?.cancel()
            connection = actors.open(
                userID,
                { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.send(.socketOpened)
                    }
                },
                { [weak self] data in
                    Task { @MainActor [weak self] in
                        self?.send(.frameReceived(data))
                    }
                },
                { [weak self] message in
                    Task { @MainActor [weak self] in
                        self?.send(.socketClosed(message))
                    }
                }
            )
        case .close:
            connection?.cancel()
            connection = nil
        case let .send(commands):
            guard let connection else {
                send(.socketClosed("The device connection is unavailable."))
                return
            }
            Task {
                do {
                    for command in commands {
                        guard let data = DaemonProtocol.encodeCommand(command) else {
                            continue
                        }
                        try await connection.send(data)
                    }
                } catch {
                    send(.socketClosed(error.localizedDescription))
                }
            }
        }
    }

    public static var defaultBaseURL: URL {
        #if DEBUG
        if let value = ProcessInfo.processInfo.environment[
            "AGENT_PLEASE_API_BASE_URL"
        ],
            let url = URL(string: value) {
            return url
        }
        #endif
        return URL(string: "https://api.agentp.lease")!
    }

    public static var defaultControllerName: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        "Apple device"
        #endif
    }
}

@MainActor
private final class DeviceSignalingResource: DeviceSignalingConnection {
    private let session: URLSession
    private let task: URLSessionWebSocketTask
    private let delegate: DeviceSignalingDelegate
    private var didClose = false

    init(
        baseURL: URL,
        userID: String,
        controllerID: String,
        controllerName: String,
        onOpen: @escaping @MainActor () -> Void,
        onFrame: @escaping @MainActor (Data) -> Void,
        onClose: @escaping @MainActor (String?) -> Void
    ) {
        var components = URLComponents(
            url: baseURL,
            resolvingAgainstBaseURL: false
        )
        components?.scheme = baseURL.scheme?.lowercased() == "https" ? "wss" : "ws"
        components?.path = "/user/\(userID)/signaling"
        components?.queryItems = [
            URLQueryItem(name: "role", value: "controller"),
            URLQueryItem(name: "deviceId", value: controllerID),
            URLQueryItem(name: "deviceName", value: controllerName)
        ]
        let url = components?.url ?? URL(string: "ws://127.0.0.1")!
        let delegate = DeviceSignalingDelegate(
            onOpen: onOpen,
            onFrame: onFrame,
            onClose: onClose
        )
        self.delegate = delegate
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = .shared
        configuration.httpShouldSetCookies = true
        let session = URLSession(
            configuration: configuration,
            delegate: delegate,
            delegateQueue: nil
        )
        self.session = session
        self.task = session.webSocketTask(with: url)
    }

    func start() {
        task.resume()
        receive()
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.send(.data(data)) { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func cancel() {
        guard !didClose else {
            return
        }
        didClose = true
        task.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate()
    }

    private func receive() {
        task.receive { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else {
                    return
                }
                switch result {
                case let .success(message):
                    switch message {
                    case let .string(text):
                        self.delegate.onFrame(Data(text.utf8))
                    case let .data(data):
                        self.delegate.onFrame(data)
                    @unknown default:
                        break
                    }
                    self.receive()
                case let .failure(error):
                    self.finish(error.localizedDescription)
                }
            }
        }
    }

    private func finish(_ message: String?) {
        guard !didClose else {
            return
        }
        didClose = true
        delegate.onClose(message)
    }
}

private final class DeviceSignalingDelegate: NSObject,
    URLSessionWebSocketDelegate,
    @unchecked Sendable
{
    let onOpen: @MainActor () -> Void
    let onFrame: @MainActor (Data) -> Void
    let onClose: @MainActor (String?) -> Void

    init(
        onOpen: @escaping @MainActor () -> Void,
        onFrame: @escaping @MainActor (Data) -> Void,
        onClose: @escaping @MainActor (String?) -> Void
    ) {
        self.onOpen = onOpen
        self.onFrame = onFrame
        self.onClose = onClose
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        Task { @MainActor in
            onOpen()
        }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let message = reason.flatMap { String(data: $0, encoding: .utf8) }
        Task { @MainActor in
            onClose(message)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        guard let error else {
            return
        }
        Task { @MainActor in
            onClose(error.localizedDescription)
        }
    }
}