import Testing

@testable import AgentPleaseMacFeature

@Test
func handoffExportsThenSavesAndDismisses() {
    let exporting = HandoffMachine.transition(
        from: .idle,
        on: .exportRequested
    )
    #expect(exporting.state == .exporting)
    #expect(exporting.effects == [.export])

    let exported = HandoffMachine.transition(
        from: exporting.state,
        on: .exportCompleted(.success("{\"manifest\":{}}"))
    )
    #expect(exported.state == .exported(json: "{\"manifest\":{}}"))

    let saving = HandoffMachine.transition(
        from: exported.state,
        on: .saveRequested
    )
    #expect(saving.state == .saving)
    #expect(saving.effects == [.saveFile("{\"manifest\":{}}")])

    let saved = HandoffMachine.transition(
        from: saving.state,
        on: .saveCompleted(.success("/tmp/handoff.json"))
    )
    #expect(saved.state == .saved(path: "/tmp/handoff.json"))

    let dismissed = HandoffMachine.transition(
        from: saved.state,
        on: .dismissed
    )
    #expect(dismissed.state == .idle)
}

@Test
func handoffSaveCancellationReturnsToIdle() {
    let saving = HandoffMachine.transition(
        from: .exported(json: "{}"),
        on: .saveRequested
    )
    let cancelled = HandoffMachine.transition(
        from: saving.state,
        on: .saveCompleted(.success(nil))
    )
    #expect(cancelled.state == .idle)
}

@Test
func handoffImportsAndReportsFailures() {
    let importing = HandoffMachine.transition(
        from: .idle,
        on: .importRequested
    )
    #expect(importing.state == .importing)
    #expect(importing.effects == [.pickAndImport])

    let imported = HandoffMachine.transition(
        from: importing.state,
        on: .importCompleted(.success(2))
    )
    #expect(imported.state == .imported(count: 2))

    let cancelled = HandoffMachine.transition(
        from: importing.state,
        on: .importCompleted(.success(nil))
    )
    #expect(cancelled.state == .idle)

    let failed = HandoffMachine.transition(
        from: importing.state,
        on: .importCompleted(.failure(DesktopFeatureError("The handoff file is invalid.")))
    )
    #expect(failed.state == .failed(message: "The handoff file is invalid."))
}