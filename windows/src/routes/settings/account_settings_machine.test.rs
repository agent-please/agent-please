use std::sync::Arc;

use super::{AccountSettingsMachine, Actors, DeleteState, Effect, Event, SaveState, State};
use crate::routes::auth::auth_machine::AuthUser;

fn user() -> AuthUser {
    AuthUser {
        id: "user-1".to_string(),
        name: "ada@example.com".to_string(),
        display_name: "Ada Lovelace".to_string(),
    }
}

fn actors() -> Actors {
    Actors {
        save: Arc::new(|name| {
            Ok(AuthUser {
                id: "user-1".to_string(),
                name: name.clone(),
                display_name: name,
            })
        }),
        delete: Arc::new(|| Ok(())),
    }
}

fn machine() -> AccountSettingsMachine {
    AccountSettingsMachine::new(user(), actors())
}

#[test]
fn saving_trims_the_name_and_writes_both_account_name_fields() {
    let machine = machine();
    let transition = AccountSettingsMachine::transition(
        &machine.state,
        &Event::NameChanged("  Ada Lovelace  ".to_string()),
    );
    let transition = AccountSettingsMachine::transition(&transition.state, &Event::SaveRequested);
    assert_eq!(
        transition.effects,
        vec![Effect::Save("Ada Lovelace".to_string())]
    );
    let transition = AccountSettingsMachine::transition(
        &transition.state,
        &Event::SaveCompleted(Ok(AuthUser {
            id: "user-1".to_string(),
            name: "Ada Lovelace".to_string(),
            display_name: "Ada Lovelace".to_string(),
        })),
    );
    assert!(matches!(
        transition.state,
        State::Editing {
            save: SaveState::Idle,
            ..
        }
    ));
}

#[test]
fn account_deletion_requires_confirmation_and_finishes_terminally() {
    let machine = machine();
    let transition = AccountSettingsMachine::transition(&machine.state, &Event::DeleteRequested);
    assert!(matches!(
        transition.state,
        State::Editing {
            delete: DeleteState::Confirming,
            ..
        }
    ));
    let transition = AccountSettingsMachine::transition(&transition.state, &Event::DeleteConfirmed);
    assert_eq!(transition.effects, vec![Effect::Delete]);
    assert!(matches!(
        transition.state,
        State::Editing {
            delete: DeleteState::Deleting,
            ..
        }
    ));
    let transition =
        AccountSettingsMachine::transition(&transition.state, &Event::DeleteCompleted(Ok(())));
    assert_eq!(transition.state, State::Deleted);
}

#[test]
fn a_failed_delete_returns_to_the_danger_zone_with_the_server_message() {
    let machine = machine();
    let transition = AccountSettingsMachine::transition(&machine.state, &Event::DeleteRequested);
    let transition = AccountSettingsMachine::transition(&transition.state, &Event::DeleteConfirmed);
    let transition = AccountSettingsMachine::transition(
        &transition.state,
        &Event::DeleteCompleted(Err("Try again later.".to_string())),
    );
    assert!(matches!(
        transition.state,
        State::Editing {
            delete: DeleteState::Failed(message),
            ..
        } if message == "Try again later."
    ));
}
