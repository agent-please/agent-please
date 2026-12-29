use std::sync::Arc;
use std::sync::mpsc::{Receiver, Sender};
use std::thread;

use crate::models::{
    AccountDeleteRequest, AccountProfileUpdateRequest, AccountProfileUpdateRequestPayload,
    UserTransitionRequest, UserTransitionResponse, account_delete_request,
    account_profile_update_request,
};
use crate::routes::auth::auth_machine::AuthUser;
use crate::shared::transport::perform_user_transition;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SaveState {
    Idle,
    Saving,
    Failed(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum DeleteState {
    Idle,
    Confirming,
    Deleting,
    Failed(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum State {
    Editing {
        user: AuthUser,
        draft_name: String,
        save: SaveState,
        delete: DeleteState,
    },
    Deleted,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    NameChanged(String),
    SaveRequested,
    SaveCompleted(Result<AuthUser, String>),
    DeleteRequested,
    DeleteCancelled,
    DeleteConfirmed,
    DeleteCompleted(Result<(), String>),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Effect {
    Save(String),
    Delete,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Transition {
    pub state: State,
    pub effects: Vec<Effect>,
}

pub struct Actors {
    pub save: Arc<dyn Fn(String) -> Result<AuthUser, String> + Send + Sync>,
    pub delete: Arc<dyn Fn() -> Result<(), String> + Send + Sync>,
}

impl Actors {
    pub fn live(api_base_url: String) -> Self {
        let save_base_url = api_base_url.clone();
        Self {
            save: Arc::new(move |name| {
                let request = UserTransitionRequest::AccountProfileUpdate(Box::new(
                    AccountProfileUpdateRequest {
                        r#type: account_profile_update_request::Type::AccountProfileUpdate,
                        payload: Box::new(AccountProfileUpdateRequestPayload {
                            name: name.clone(),
                            display_name: name,
                        }),
                    },
                ));
                match perform_user_transition(&save_base_url, &request)? {
                    UserTransitionResponse::AccountProfileUpdated(response) => {
                        let user = response.payload.user;
                        Ok(AuthUser {
                            id: user.id,
                            name: user.name,
                            display_name: user.display_name,
                        })
                    }
                    UserTransitionResponse::BillingFailed(response) => {
                        Err(response.payload.error.message)
                    }
                    _ => Err(
                        "The Agent Please service returned an unexpected account response."
                            .to_string(),
                    ),
                }
            }),
            delete: Arc::new(move || {
                let request =
                    UserTransitionRequest::AccountDelete(Box::new(AccountDeleteRequest {
                        r#type: account_delete_request::Type::AccountDelete,
                        payload: serde_json::json!({}),
                    }));
                match perform_user_transition(&api_base_url, &request)? {
                    UserTransitionResponse::AccountDeleted(_) => Ok(()),
                    UserTransitionResponse::BillingFailed(response) => {
                        Err(response.payload.error.message)
                    }
                    _ => Err(
                        "The Agent Please service returned an unexpected account response."
                            .to_string(),
                    ),
                }
            }),
        }
    }
}

pub struct AccountSettingsMachine {
    pub state: State,
    actors: Actors,
    sender: Sender<Event>,
    receiver: Receiver<Event>,
}

impl AccountSettingsMachine {
    pub fn new(user: AuthUser, actors: Actors) -> Self {
        let (sender, receiver) = std::sync::mpsc::channel();
        Self {
            state: State::Editing {
                draft_name: user.name.clone(),
                user,
                save: SaveState::Idle,
                delete: DeleteState::Idle,
            },
            actors,
            sender,
            receiver,
        }
    }

    pub fn transition(state: &State, event: &Event) -> Transition {
        match (state, event) {
            (
                State::Editing {
                    user,
                    draft_name,
                    save,
                    delete,
                },
                Event::NameChanged(name),
            ) if !matches!(save, SaveState::Saving) && !matches!(delete, DeleteState::Deleting) => {
                Transition {
                    state: State::Editing {
                        user: user.clone(),
                        draft_name: name.clone(),
                        save: SaveState::Idle,
                        delete: DeleteState::Idle,
                    },
                    effects: Vec::new(),
                }
            }
            (
                State::Editing {
                    user,
                    draft_name,
                    save: SaveState::Idle | SaveState::Failed(_),
                    delete: DeleteState::Idle,
                },
                Event::SaveRequested,
            ) if !draft_name.trim().is_empty() => Transition {
                state: State::Editing {
                    user: user.clone(),
                    draft_name: draft_name.clone(),
                    save: SaveState::Saving,
                    delete: DeleteState::Idle,
                },
                effects: vec![Effect::Save(draft_name.trim().to_string())],
            },
            (
                State::Editing {
                    save: SaveState::Saving,
                    delete,
                    ..
                },
                Event::SaveCompleted(Ok(updated_user)),
            ) => Transition {
                state: State::Editing {
                    draft_name: updated_user.name.clone(),
                    user: updated_user.clone(),
                    save: SaveState::Idle,
                    delete: delete.clone(),
                },
                effects: Vec::new(),
            },
            (
                State::Editing {
                    user,
                    draft_name,
                    save: SaveState::Saving,
                    delete,
                },
                Event::SaveCompleted(Err(message)),
            ) => Transition {
                state: State::Editing {
                    user: user.clone(),
                    draft_name: draft_name.clone(),
                    save: SaveState::Failed(message.clone()),
                    delete: delete.clone(),
                },
                effects: Vec::new(),
            },
            (
                State::Editing {
                    user,
                    draft_name,
                    save,
                    delete: DeleteState::Idle | DeleteState::Failed(_),
                },
                Event::DeleteRequested,
            ) => Transition {
                state: State::Editing {
                    user: user.clone(),
                    draft_name: draft_name.clone(),
                    save: save.clone(),
                    delete: DeleteState::Confirming,
                },
                effects: Vec::new(),
            },
            (
                State::Editing {
                    user,
                    draft_name,
                    save,
                    delete: DeleteState::Confirming,
                },
                Event::DeleteCancelled,
            ) => Transition {
                state: State::Editing {
                    user: user.clone(),
                    draft_name: draft_name.clone(),
                    save: save.clone(),
                    delete: DeleteState::Idle,
                },
                effects: Vec::new(),
            },
            (
                State::Editing {
                    user,
                    draft_name,
                    save,
                    delete: DeleteState::Confirming,
                },
                Event::DeleteConfirmed,
            ) => Transition {
                state: State::Editing {
                    user: user.clone(),
                    draft_name: draft_name.clone(),
                    save: save.clone(),
                    delete: DeleteState::Deleting,
                },
                effects: vec![Effect::Delete],
            },
            (
                State::Editing {
                    user,
                    draft_name,
                    save,
                    delete: DeleteState::Deleting,
                },
                Event::DeleteCompleted(Err(message)),
            ) => Transition {
                state: State::Editing {
                    user: user.clone(),
                    draft_name: draft_name.clone(),
                    save: save.clone(),
                    delete: DeleteState::Failed(message.clone()),
                },
                effects: Vec::new(),
            },
            (State::Editing { .. }, Event::DeleteCompleted(Ok(()))) => Transition {
                state: State::Deleted,
                effects: Vec::new(),
            },
            _ => Transition {
                state: state.clone(),
                effects: Vec::new(),
            },
        }
    }

    pub fn apply(&mut self, event: Event) -> Vec<Effect> {
        let transition = Self::transition(&self.state, &event);
        self.state = transition.state;
        transition.effects
    }

    pub fn actors(&self) -> &Actors {
        &self.actors
    }

    pub fn send(&mut self, event: Event) {
        for effect in self.apply(event) {
            self.run_effect(effect);
        }
    }

    pub fn drain_events(&mut self) {
        while let Ok(event) = self.receiver.try_recv() {
            self.send(event);
        }
    }

    fn run_effect(&self, effect: Effect) {
        let sender = self.sender.clone();
        match effect {
            Effect::Save(name) => {
                let save = Arc::clone(&self.actors.save);
                thread::spawn(move || {
                    let _ = sender.send(Event::SaveCompleted(save(name)));
                });
            }
            Effect::Delete => {
                let delete = Arc::clone(&self.actors.delete);
                thread::spawn(move || {
                    let _ = sender.send(Event::DeleteCompleted(delete()));
                });
            }
        }
    }
}

#[cfg(test)]
#[path = "account_settings_machine.test.rs"]
mod tests;
