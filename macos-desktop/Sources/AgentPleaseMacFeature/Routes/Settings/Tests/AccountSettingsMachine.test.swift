import Testing

@testable import AgentPleaseMacFeature

private func user() -> DesktopAuthUser {
    DesktopAuthUser(
        id: "user-1",
        name: "ada@example.com",
        displayName: "Ada Lovelace"
    )
}

private func editingState() -> AccountSettingsMachine.State {
    .editing(
        user: user(),
        draftName: user().name,
        save: .idle,
        delete: .idle
    )
}

@Test
func accountSaveTrimsTheNameAndWritesBothAccountFields() {
    let edited = AccountSettingsMachine.transition(
        from: editingState(),
        on: .nameChanged("  Ada Lovelace  ")
    )
    let saving = AccountSettingsMachine.transition(
        from: edited.state,
        on: .saveRequested
    )
    #expect(saving.effects == [.save("Ada Lovelace")])

    let saved = AccountSettingsMachine.transition(
        from: saving.state,
        on: .saveCompleted(
            .success(
                DesktopAuthUser(
                    id: "user-1",
                    name: "Ada Lovelace",
                    displayName: "Ada Lovelace"
                )
            )
        )
    )
    guard case let .editing(_, _, save, _) = saved.state else {
        Issue.record("Expected account editing")
        return
    }
    #expect(save == .idle)
}

@Test
func accountDeletionRequiresConfirmation() {
    let confirming = AccountSettingsMachine.transition(
        from: editingState(),
        on: .deleteRequested
    )
    guard case let .editing(_, _, _, delete) = confirming.state else {
        Issue.record("Expected account editing")
        return
    }
    #expect(delete == .confirming)

    let deleting = AccountSettingsMachine.transition(
        from: confirming.state,
        on: .deleteConfirmed
    )
    #expect(deleting.effects == [.delete])

    let deleted = AccountSettingsMachine.transition(
        from: deleting.state,
        on: .deleteCompleted(.success(true))
    )
    #expect(deleted.state == .deleted)
}

@Test
func accountDeletionFailureKeepsTheServerMessage() {
    let confirming = AccountSettingsMachine.transition(
        from: editingState(),
        on: .deleteRequested
    )
    let deleting = AccountSettingsMachine.transition(
        from: confirming.state,
        on: .deleteConfirmed
    )
    let failed = AccountSettingsMachine.transition(
        from: deleting.state,
        on: .deleteCompleted(.failure(DesktopFeatureError("Try again later.")))
    )
    guard case let .editing(_, _, _, delete) = failed.state else {
        Issue.record("Expected account editing")
        return
    }
    #expect(delete == .failed("Try again later."))
}
