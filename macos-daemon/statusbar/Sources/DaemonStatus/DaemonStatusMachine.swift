import Foundation

public struct DaemonUpdate: Codable, Equatable, Sendable {
    public let version: String
    public let tag: String
    public let releaseUrl: String
}

public struct DaemonStatusSnapshot: Codable, Equatable, Sendable {
    public let version: String
    public let pid: UInt32
    public let startedAtMs: Int64
    public let deviceName: String
    public let hostname: String
    public let relayState: String
    public let lastConnectedAtMs: Int64?
    public let lastError: String?
    public let activeTaskCount: Int
    public let availableUpdate: DaemonUpdate?
    public let updateState: String
    public let updateError: String?

    public var isOnline: Bool {
        relayState == "connected"
    }
}

public enum DaemonStatusState: Equatable, Sendable {
    case loading
    case ready(DaemonStatusSnapshot)
    case confirmingUpdate(DaemonStatusSnapshot)
    case updating(DaemonStatusSnapshot)
    case failed(String, previous: DaemonStatusSnapshot?)
}

public enum DaemonStatusEvent: Equatable, Sendable {
    case appeared
    case refreshRequested
    case statusReceived(DaemonStatusSnapshot)
    case statusFailed(String)
    case reconnectRequested
    case updateRequested
    case updateConfirmed
    case updateCancelled
    case openDevicesRequested
    case openLogsRequested
    case relaunchRequested
}

public enum DaemonStatusEffect: Equatable, Sendable {
    case refresh
    case reconnect
    case installUpdate(String)
    case openDevices
    case openLogs
    case relaunch
}

public struct DaemonStatusTransition: Equatable, Sendable {
    public let state: DaemonStatusState
    public let effects: [DaemonStatusEffect]
}

public actor DaemonStatusMachine {
    public private(set) var state: DaemonStatusState = .loading

    public init() {}

    @discardableResult
    public func send(_ event: DaemonStatusEvent) -> DaemonStatusTransition {
        let transition = Self.transition(from: state, on: event)
        state = transition.state
        return transition
    }

    public static func transition(
        from state: DaemonStatusState,
        on event: DaemonStatusEvent
    ) -> DaemonStatusTransition {
        switch event {
        case .appeared, .refreshRequested:
            return DaemonStatusTransition(state: state, effects: [.refresh])

        case let .statusReceived(status):
            switch state {
            case .confirmingUpdate:
                return DaemonStatusTransition(
                    state: .confirmingUpdate(status),
                    effects: []
                )
            case .updating:
                return DaemonStatusTransition(
                    state: .updating(status),
                    effects: []
                )
            case .loading, .ready, .failed:
                return DaemonStatusTransition(state: .ready(status), effects: [])
            }

        case let .statusFailed(message):
            let previous: DaemonStatusSnapshot?
            switch state {
            case .loading:
                previous = nil
            case let .ready(status), let .confirmingUpdate(status), let .updating(status):
                previous = status
            case let .failed(_, previousStatus):
                previous = previousStatus
            }
            return DaemonStatusTransition(
                state: .failed(message, previous: previous),
                effects: []
            )

        case .reconnectRequested:
            return DaemonStatusTransition(state: state, effects: [.reconnect])

        case .updateRequested:
            let status: DaemonStatusSnapshot
            switch state {
            case let .ready(current):
                status = current
            case let .failed(_, previous?):
                status = previous
            case .loading, .confirmingUpdate, .updating, .failed:
                return DaemonStatusTransition(state: state, effects: [])
            }
            guard status.availableUpdate != nil else {
                return DaemonStatusTransition(state: state, effects: [])
            }
            return DaemonStatusTransition(
                state: .confirmingUpdate(status),
                effects: []
            )

        case .updateConfirmed:
            guard case let .confirmingUpdate(status) = state,
                  let update = status.availableUpdate else {
                return DaemonStatusTransition(state: state, effects: [])
            }
            return DaemonStatusTransition(
                state: .updating(status),
                effects: [.installUpdate(update.tag)]
            )

        case .updateCancelled:
            guard case let .confirmingUpdate(status) = state else {
                return DaemonStatusTransition(state: state, effects: [])
            }
            return DaemonStatusTransition(state: .ready(status), effects: [])

        case .openDevicesRequested:
            return DaemonStatusTransition(state: state, effects: [.openDevices])

        case .openLogsRequested:
            return DaemonStatusTransition(state: state, effects: [.openLogs])

        case .relaunchRequested:
            return DaemonStatusTransition(state: state, effects: [.relaunch])
        }
    }
}