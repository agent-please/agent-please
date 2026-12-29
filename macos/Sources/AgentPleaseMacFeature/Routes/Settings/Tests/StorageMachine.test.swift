import Foundation
import Testing

@testable import AgentPleaseMacFeature

@Test
func storageLoadsThePersistedLocation() {
    let appeared = StorageMachine.transition(from: .loading, on: .appeared)
    #expect(appeared.effects == [.loadLocation])

    let working = StorageMachine.transition(
        from: appeared.state,
        on: .locationLoaded(.success(.workingDirectory(URL(filePath: "/tmp/work"))))
    )
    #expect(
        working.state
            == .workingDirectory(
                path: URL(filePath: "/tmp/work"),
                message: nil
            )
    )
}

@Test
func choosingAWorkingFolderMigratesAndCanBeCancelled() {
    let choosing = StorageMachine.transition(
        from: .managed(message: nil),
        on: .chooseFolderRequested
    )
    #expect(choosing.state == .choosingFolder(current: .managed))
    #expect(choosing.effects == [.pickFolder])

    let cancelled = StorageMachine.transition(
        from: choosing.state,
        on: .folderPicked(nil)
    )
    #expect(cancelled.state == .managed(message: nil))

    let picked = StorageMachine.transition(
        from: choosing.state,
        on: .folderPicked(URL(filePath: "/tmp/work"))
    )
    #expect(
        picked.state
            == .migrating(target: .workingDirectory(URL(filePath: "/tmp/work")))
    )
    #expect(picked.effects == [.migrateToFolder(URL(filePath: "/tmp/work"))])

    let moved = StorageMachine.transition(
        from: picked.state,
        on: .migrationCompleted(
            .success(
                StorageMachine.MigrationOutcome(
                    location: .workingDirectory(URL(filePath: "/tmp/work")),
                    count: 3
                )
            )
        )
    )
    #expect(
        moved.state
            == .workingDirectory(
                path: URL(filePath: "/tmp/work"),
                message: "Moved 3 conversations to this location."
            )
    )
}

@Test
func returningToManagedStorageCanSkipImport() {
    let confirming = StorageMachine.transition(
        from: .workingDirectory(
            path: URL(filePath: "/tmp/work"),
            message: nil
        ),
        on: .useManagedRequested
    )
    #expect(confirming.state == .confirmingManaged(path: URL(filePath: "/tmp/work")))

    let migrating = StorageMachine.transition(
        from: confirming.state,
        on: .managedConfirmed(importExisting: false)
    )
    #expect(migrating.state == .migrating(target: .managed))
    #expect(migrating.effects == [.switchToManaged(importExisting: false)])

    let cancelled = StorageMachine.transition(
        from: confirming.state,
        on: .managedCancelled
    )
    #expect(
        cancelled.state
            == .workingDirectory(
                path: URL(filePath: "/tmp/work"),
                message: nil
            )
    )
}