#if os(iOS)
import ActivityKit
import AgentPleaseLiveActivity
import Foundation

public actor LiveActivityCoordinator {
    /// * ActivityKit does not annotate Activity as Sendable. Access stays
    /// serialized by this actor even though ActivityKit's async methods run
    /// on their own executor.
    private nonisolated(unsafe) var activity:
        Activity<AgentPleaseActivityAttributes>?
    private var machine = LiveActivityMachine()
    private var handler: (@MainActor (
        AgentPleaseActivityAttributes.ContentState
    ) -> Void)?
    private var observationTask: Task<Void, Never>?
    private var endNotificationObserver: NSObjectProtocol?

    public init() {}

    public func updateStatus(_ status: String, isMuted: Bool) async {
        let effects = machine.transition(
            .statusUpdated(status: status, isMuted: isMuted)
        )
        await run(effects)
    }

    public func updateVisual(
        isScreenSharing: Bool,
        isCameraSharing: Bool
    ) async {
        let effects = machine.transition(
            .visualUpdated(
                isScreenSharing: isScreenSharing,
                isCameraSharing: isCameraSharing
            )
        )
        await run(effects)
    }

    public func end() async {
        let effects = machine.transition(.endRequested)
        await run(effects)
    }

    public func observe(
        _ handler: @escaping @MainActor (
            AgentPleaseActivityAttributes.ContentState
        ) -> Void
    ) {
        self.handler = handler
        if endNotificationObserver == nil {
            endNotificationObserver =
                NotificationCenter.default.addObserver(
                    forName: .agentPleaseEndRequested,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { await self?.deliverEndRequested() }
                }
        }
        startObserving()
    }

    private func deliverEndRequested() async {
        let effects = machine.transition(.endRequested)
        await run(effects)
    }

    private func run(_ effects: [LiveActivityMachine.Effect]) async {
        for effect in effects {
            switch effect {
            case .requestActivity:
                await requestActivity()
            case .updateActivity:
                await updateActivity()
            case .endActivity:
                await endActivity()
            case .notifyEndRequested:
                await handler?(activityState)
            }
        }
    }

    private func requestActivity() async {
        guard machine.state == .idle else {
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            let effects = machine.transition(.activityStartFailed)
            await run(effects)
            return
        }
        do {
            let activity = try Activity.request(
                attributes: AgentPleaseActivityAttributes(),
                content: ActivityContent(
                    state: activityState,
                    staleDate: nil
                )
            )
            self.activity = activity
            let effects = machine.transition(.activityStarted)
            await run(effects)
            if machine.state == .active {
                startObserving()
            }
        } catch {
            let effects = machine.transition(.activityStartFailed)
            await run(effects)
        }
    }

    private func updateActivity() async {
        guard let activity else {
            return
        }
        await activity.update(
            ActivityContent(state: activityState, staleDate: nil)
        )
    }

    private func endActivity() async {
        observationTask?.cancel()
        observationTask = nil
        if let endNotificationObserver {
            NotificationCenter.default.removeObserver(
                endNotificationObserver
            )
        }
        endNotificationObserver = nil
        let activity = self.activity
        self.activity = nil
        if let activity {
            await activity.end(
                ActivityContent(state: activityState, staleDate: nil),
                dismissalPolicy: .immediate
            )
        }
        handler = nil
        let effects = machine.transition(.activityEnded)
        await run(effects)
    }

    private func startObserving() {
        observationTask?.cancel()
        guard let activity, let handler else {
            return
        }
        observationTask = Task { [activity, handler, weak self] in
            for await content in activity.contentUpdates {
                if content.state.endRequested {
                    await self?.deliverEndRequested()
                } else {
                    await handler(content.state)
                }
            }
        }
    }

    private var activityState:
        AgentPleaseActivityAttributes.ContentState {
        AgentPleaseActivityAttributes.ContentState(
            status: machine.content.status,
            isMuted: machine.content.isMuted,
            isScreenSharing: machine.content.isScreenSharing,
            isCameraSharing: machine.content.isCameraSharing,
            endRequested: machine.content.endRequested
        )
    }
}
#endif