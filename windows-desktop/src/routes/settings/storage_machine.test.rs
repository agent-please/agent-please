use std::path::PathBuf;

use super::{Effect, Event, State, StorageMachine};
use crate::routes::conversations::conversation_machine::StorageLocation;

#[test]
fn choosing_a_folder_migrates_and_switches_location() {
    let choosing = StorageMachine::transition(
        &State::Managed { message: None },
        &Event::ChooseFolderRequested,
    );
    assert!(matches!(choosing.state, State::ChoosingFolder { .. }));
    let path = PathBuf::from("/tmp/agent-please-working-folder");
    let migrating =
        StorageMachine::transition(&choosing.state, &Event::FolderPicked(Some(path.clone())));
    assert_eq!(
        migrating.state,
        State::Migrating {
            target: StorageLocation::WorkingDirectory { path: path.clone() }
        }
    );
    assert_eq!(
        migrating.effects,
        vec![Effect::MigrateToFolder(path.clone())]
    );

    let working = StorageMachine::transition(
        &migrating.state,
        &Event::MigrationCompleted(Ok((
            StorageLocation::WorkingDirectory { path: path.clone() },
            3,
        ))),
    );
    assert_eq!(
        working.state,
        State::WorkingDirectory {
            path,
            message: Some("Moved 3 conversations to this location.".to_string())
        }
    );
}

#[test]
fn switching_to_managed_can_skip_importing() {
    let path = PathBuf::from("/tmp/agent-please-working-folder");
    let confirming = StorageMachine::transition(
        &State::WorkingDirectory {
            path: path.clone(),
            message: None,
        },
        &Event::UseManagedRequested,
    );
    assert_eq!(confirming.state, State::ConfirmingManaged { path });
    let migrating = StorageMachine::transition(
        &confirming.state,
        &Event::ManagedConfirmed {
            import_existing: false,
        },
    );
    assert_eq!(
        migrating.effects,
        vec![Effect::SwitchToManaged {
            import_existing: false
        }]
    );
}
