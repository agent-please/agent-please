import Foundation

@MainActor
@Observable
public final class DaemonStatusModel {
    public private(set) var state: DaemonStatusState = .loading
    public let isDebug: Bool

    private let machine: DaemonStatusMachine
    private let io: DaemonStatusIO
    private var pollingTask: Task<Void, Never>?

    public init(
        machine: DaemonStatusMachine = DaemonStatusMachine(),
        io: DaemonStatusIO = DaemonStatusIO(),
        isDebug: Bool = DaemonStatusIO.isDebugBundle
    ) {
        self.machine = machine
        self.io = io
        self.isDebug = isDebug
    }

    public func start() {
        guard pollingTask == nil else {
            return
        }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else {
                    break
                }
                await self.refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    public func stop() {
        pollingTask?.cancel()
        pollingTask = nil
    }

    public func send(_ event: DaemonStatusEvent) {
        Task {
            await dispatch(event)
        }
    }

    private func refresh() async {
        do {
            let status = try await io.status()
            await dispatch(.statusReceived(status))
        } catch {
            await dispatch(.statusFailed(error.localizedDescription))
        }
    }

    private func dispatch(_ event: DaemonStatusEvent) async {
        let transition = await machine.send(event)
        state = transition.state
        for effect in transition.effects {
            switch effect {
            case .refresh:
                await refresh()
            case .reconnect:
                do {
                    try await io.reconnect()
                    try? await Task.sleep(for: .milliseconds(500))
                    await refresh()
                } catch {
                    await dispatch(.statusFailed(error.localizedDescription))
                }
            case let .installUpdate(tag):
                do {
                    try await io.installUpdate(tag: tag)
                } catch {
                    await dispatch(.statusFailed(error.localizedDescription))
                }
            case .openDevices:
                io.openDevices()
            case .openLogs:
                io.openLogs()
            case .relaunch:
                io.relaunch()
            }
        }
    }
}