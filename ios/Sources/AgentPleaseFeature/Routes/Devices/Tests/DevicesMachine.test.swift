import Foundation
import Testing
@testable import AgentPleaseFeature

@MainActor
struct DevicesMachineTests {
    private let mac = DaemonDevice(
        id: "mac-1",
        role: .desktop,
        name: "Studio Mac"
    )

    private func presenceFrame(devices: [[String: String]]) -> Data {
        let value: [String: Any] = [
            "type": "presence",
            "devices": devices
        ]
        return try! JSONSerialization.data(withJSONObject: value)
    }

    private func eventFrame(
        from device: DaemonDevice,
        sequence: UInt64,
        taskID: String?,
        event: [String: Any]
    ) -> Data {
        var payload: [String: Any] = [
            "version": 1,
            "sequence": sequence,
            "occurred_at_ms": 1234,
            "event": event
        ]
        if let taskID {
            payload["task_id"] = taskID
        }
        let value: [String: Any] = [
            "type": "agent.event",
            "from": [
                "id": device.id,
                "role": device.role.rawValue,
                "name": device.name
            ],
            "payload": payload
        ]
        return try! JSONSerialization.data(withJSONObject: value)
    }

    @Test
    func presenceOnlyListsDesktopDaemons() {
        let state = ConnectedDevicesMachine.State(
            connection: .connected,
            devices: []
        )
        let frame = presenceFrame(devices: [
            ["id": "phone", "role": "controller", "name": "iPhone"],
            ["id": "mac-1", "role": "desktop", "name": "Studio Mac"]
        ])
        let transition = ConnectedDevicesMachine.transition(
            from: state,
            on: .frameReceived(frame)
        )
        #expect(transition.state.devices == [mac])
    }

    @Test
    func connectingSubscribesAndPingsTheSelectedDaemon() {
        let state = RemoteDeviceMachine.State(device: mac)
        let transition = RemoteDeviceMachine.transition(
            from: state,
            on: .socketOpened
        )
        guard case let .send(commands) = transition.effect else {
            Issue.record("Expected a subscribe command")
            return
        }
        #expect(commands.count == 2)
        #expect(commands[0].command == .subscribe(afterSequence: 0))
        #expect(commands[1].command == .ping)
    }

    @Test
    func taskSnapshotSelectsTheTaskAndConnectsTheSession() {
        let state = RemoteDeviceMachine.State(device: mac)
        let frame = eventFrame(
            from: mac,
            sequence: 1,
            taskID: "task-1",
            event: [
                "task_snapshot": [
                    "task_id": "task-1",
                    "goal": "Check the deployment",
                    "state": "running",
                    "provider": "amazon-ergo",
                    "step_count": 2,
                    "tool_count": 6,
                    "message": NSNull()
                ]
            ]
        )
        let transition = RemoteDeviceMachine.transition(
            from: state,
            on: .frameReceived(frame)
        )
        #expect(transition.state.phase == .connected)
        #expect(transition.state.selectedTaskID == "task-1")
        #expect(transition.state.snapshots["task-1"]?.goal == "Check the deployment")
        #expect(transition.state.snapshots["task-1"]?.stepCount == 2)
    }

    @Test
    func startingATaskTargetsTheSelectedDaemon() {
        let state = RemoteDeviceMachine.State(
            device: mac,
            phase: .connected
        )
        let transition = RemoteDeviceMachine.transition(
            from: state,
            on: .taskStartRequested("  Check the deployment  ")
        )
        #expect(transition.state.selectedTaskID != nil)
        guard case let .send(commands) = transition.effect,
              let command = commands.first else {
            Issue.record("Expected a task-start command")
            return
        }
        #expect(command.taskId == transition.state.selectedTaskID)
        #expect(command.command == .taskStart(goal: "Check the deployment"))
    }

    @Test
    func taskOutputBecomesVisibleActivity() {
        let state = RemoteDeviceMachine.State(
            device: mac,
            phase: .connected
        )
        let frame = eventFrame(
            from: mac,
            sequence: 9,
            taskID: "task-1",
            event: ["task_output": ["text": "Build succeeded"]]
        )
        let transition = RemoteDeviceMachine.transition(
            from: state,
            on: .frameReceived(frame)
        )
        #expect(transition.state.activities.last?.text == "Build succeeded")
        #expect(transition.state.activities.last?.isError == false)
    }

    @Test
    func commandEncodingMatchesTheDaemonProtocol() throws {
        let envelope = DaemonCommandEnvelope(
            commandId: "command-1",
            taskId: "task-1",
            issuedAtMs: 1234,
            command: .taskStart(goal: "Check the deployment")
        )
        let data = try #require(DaemonProtocol.encodeCommand(envelope))
        let value = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        #expect(value["version"] as? Int == 1)
        #expect(value["command_id"] as? String == "command-1")
        #expect(value["task_id"] as? String == "task-1")
        #expect(value["issued_at_ms"] as? Int == 1234)
        let command = try #require(value["command"] as? [String: Any])
        let start = try #require(command["task_start"] as? [String: Any])
        #expect(start["goal"] as? String == "Check the deployment")
    }

    @Test
    func devicesTabIsPartOfNavigation() {
        let machine = AppNavigationMachine()
        machine.send(.sessionStarted)
        machine.send(.tabSelected(.devices))
        #expect(machine.selectedTab == .devices)
        #expect(machine.path.isEmpty)

        machine.send(
            .remoteDeviceRequested(userID: "user-1", device: mac)
        )
        #expect(
            machine.path == [
                .remoteDevice(userID: "user-1", device: mac)
            ]
        )
    }
}