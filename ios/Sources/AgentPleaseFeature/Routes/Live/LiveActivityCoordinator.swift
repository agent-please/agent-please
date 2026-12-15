#if os(iOS)
import ActivityKit
import AgentPleaseLiveActivity

public actor LiveActivityCoordinator {
    /// * ActivityKit does not annotate Activity as Sendable. Access stays
    /// serialized by this actor even though ActivityKit's async methods run
    /// on their own executor.
    private nonisolated(unsafe) var activity: Activity<AgentPleaseActivityAttributes>?
    private var contentState = AgentPleaseActivityAttributes.ContentState(
        status: "Starting…",
        isMuted: false
    )
    private var handler: (@MainActor (
        AgentPleaseActivityAttributes.ContentState
    ) -> Void)?
    private var observationTask: Task<Void, Never>?

    public init() {}

    public func updateStatus(_ status: String, isMuted: Bool) async {
        guard activity == nil
            || contentState.status != status
            || contentState.isMuted != isMuted
            || contentState.endRequested else {
            return
        }
        contentState.status = status
        contentState.isMuted = isMuted
        contentState.endRequested = false
        await publish()
    }

    public func updateVisual(
        isScreenSharing: Bool,
        isCameraSharing: Bool
    ) async {
        guard contentState.isScreenSharing != isScreenSharing
            || contentState.isCameraSharing != isCameraSharing else {
            return
        }
        contentState.isScreenSharing = isScreenSharing
        contentState.isCameraSharing = isCameraSharing
        if let activity {
            await activity.update(
                ActivityContent(state: contentState, staleDate: nil)
            )
        }
    }

    public func end() async {
        observationTask?.cancel()
        observationTask = nil
        if let activity {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        activity = nil
        handler = nil
    }

    public func observe(
        _ handler: @escaping @MainActor (
            AgentPleaseActivityAttributes.ContentState
        ) -> Void
    ) {
        self.handler = handler
        startObserving()
    }

    private func publish() async {
        if let activity {
            await activity.update(
                ActivityContent(state: contentState, staleDate: nil)
            )
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return
        }
        do {
            activity = try Activity.request(
                attributes: AgentPleaseActivityAttributes(),
                content: ActivityContent(
                    state: contentState,
                    staleDate: nil
                )
            )
            startObserving()
        } catch {
            activity = nil
        }
    }

    private func startObserving() {
        observationTask?.cancel()
        guard let activity, let handler else {
            return
        }
        observationTask = Task { [activity, handler] in
            for await content in activity.contentUpdates {
                await handler(content.state)
            }
        }
    }
}
#endif