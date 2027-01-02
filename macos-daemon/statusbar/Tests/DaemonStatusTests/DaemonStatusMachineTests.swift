import Foundation
import Testing
@testable import DaemonStatus

struct DaemonStatusMachineTests {
    @MainActor
    @Test
    func agentPFaceResourceLoads() {
        let image = StatusBarIcon.agentPFaceImage
        #expect(image.isValid)
        #expect(image.size.width > 0)
        #expect(image.size.height > 0)
        #expect(image.isTemplate == false)
    }

    private func snapshot(
        availableUpdate: DaemonUpdate? = nil,
        updateState: String = "idle"
    ) -> DaemonStatusSnapshot {
        DaemonStatusSnapshot(
            version: "82",
            pid: 42,
            startedAtMs: 1000,
            deviceName: "Saikats-MacBook-Pro",
            hostname: "Saikats-MacBook-Pro",
            relayState: "connected",
            lastConnectedAtMs: 2000,
            lastError: nil,
            activeTaskCount: 1,
            availableUpdate: availableUpdate,
            updateState: updateState,
            updateError: nil
        )
    }

    @Test
    func statusResponseDecodesTheDaemonContract() throws {
        let json = """
        {
          "type": "status",
          "status": {
            "version": "82",
            "pid": 42,
            "started_at_ms": 1000,
            "device_name": "Saikats-MacBook-Pro",
            "hostname": "Saikats-MacBook-Pro",
            "relay_state": "connected",
            "last_connected_at_ms": 2000,
            "last_error": null,
            "active_task_count": 1,
            "available_update": {
              "version": "83",
              "tag": "daemon-v83",
              "release_url": "https://example.com/releases/daemon-v83"
            },
            "update_state": "idle",
            "update_error": null
          }
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(
            LocalControlResponse.self,
            from: Data(json.utf8)
        )
        guard case let .status(status) = response else {
            Issue.record("Expected a status response")
            return
        }
        #expect(status.hostname == "Saikats-MacBook-Pro")
        #expect(status.availableUpdate?.tag == "daemon-v83")
    }

    @Test
    func statusRefreshesAndUpdatesThroughTheMachine() {
        let available = DaemonUpdate(
            version: "83",
            tag: "daemon-v83",
            releaseUrl: "https://example.com/releases/daemon-v83"
        )
        let ready = DaemonStatusMachine.transition(
            from: .loading,
            on: .statusReceived(snapshot(availableUpdate: available))
        )
        #expect(ready.state == .ready(snapshot(availableUpdate: available)))
        #expect(ready.effects.isEmpty)

        let confirming = DaemonStatusMachine.transition(
            from: ready.state,
            on: .updateRequested
        )
        #expect(
            confirming.state == .confirmingUpdate(
                snapshot(availableUpdate: available)
            )
        )

        let updating = DaemonStatusMachine.transition(
            from: confirming.state,
            on: .updateConfirmed
        )
        #expect(
            updating.state == .updating(
                snapshot(availableUpdate: available)
            )
        )
        #expect(updating.effects == [.installUpdate("daemon-v83")])

        let failed = DaemonStatusMachine.transition(
            from: .ready(snapshot()),
            on: .statusFailed("The daemon is offline.")
        )
        #expect(
            failed.state == .failed(
                "The daemon is offline.",
                previous: snapshot()
            )
        )
    }

    @Test
    func reconnectAndOpenRequestsAreEffects() {
        let reconnect = DaemonStatusMachine.transition(
            from: .loading,
            on: .reconnectRequested
        )
        #expect(reconnect.effects == [.reconnect])

        let open = DaemonStatusMachine.transition(
            from: .loading,
            on: .openDevicesRequested
        )
        #expect(open.effects == [.openDevices])
    }
}