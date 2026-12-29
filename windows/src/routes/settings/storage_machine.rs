use std::path::PathBuf;
use std::sync::Arc;
use std::sync::mpsc::{Receiver, Sender};
use std::thread;

use crate::routes::conversations::conversation_machine::StorageLocation;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum State {
    Loading,
    Managed {
        message: Option<String>,
    },
    ChoosingFolder {
        current: StorageLocation,
    },
    Migrating {
        target: StorageLocation,
    },
    WorkingDirectory {
        path: PathBuf,
        message: Option<String>,
    },
    ConfirmingManaged {
        path: PathBuf,
    },
    Failed {
        location: StorageLocation,
        message: String,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event {
    Appeared,
    LocationLoaded(Result<StorageLocation, String>),
    ChooseFolderRequested,
    FolderPicked(Option<PathBuf>),
    MigrationCompleted(Result<(StorageLocation, usize), String>),
    UseManagedRequested,
    ManagedConfirmed { import_existing: bool },
    ManagedCancelled,
    Dismissed,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Effect {
    LoadLocation,
    PickFolder,
    MigrateToFolder(PathBuf),
    SwitchToManaged { import_existing: bool },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Transition {
    pub state: State,
    pub effects: Vec<Effect>,
}

pub type SwitchToManagedActor =
    dyn Fn(bool) -> Result<(StorageLocation, usize), String> + Send + Sync;

pub struct Actors {
    pub load_location: Arc<dyn Fn() -> Result<StorageLocation, String> + Send + Sync>,
    pub pick_folder: Arc<dyn Fn() -> Option<PathBuf> + Send + Sync>,
    pub migrate_to_folder: Arc<dyn Fn(PathBuf) -> Result<usize, String> + Send + Sync>,
    pub switch_to_managed: Arc<SwitchToManagedActor>,
}

fn state_for(location: &StorageLocation, message: Option<String>) -> State {
    match location {
        StorageLocation::Managed => State::Managed { message },
        StorageLocation::WorkingDirectory { path } => State::WorkingDirectory {
            path: path.clone(),
            message,
        },
    }
}

#[cfg(test)]
#[path = "storage_machine.test.rs"]
mod tests;

impl Actors {
    pub fn live(
        storage: Arc<
            std::sync::Mutex<
                crate::routes::conversations::conversation_machine::ConversationStorage,
            >,
        >,
        data_directory: PathBuf,
    ) -> Self {
        let load_directory = data_directory.clone();
        let migrate_directory = data_directory.clone();
        let switch_directory = data_directory;
        let migrate_storage = Arc::clone(&storage);
        let switch_storage = storage;
        Self {
            load_location: Arc::new(move || {
                crate::routes::conversations::conversation_machine::load_storage_location(
                    &load_directory,
                )
            }),
            pick_folder: Arc::new(|| rfd::FileDialog::new().pick_folder()),
            migrate_to_folder: Arc::new(move |path| {
                migrate_storage
                    .lock()
                    .map_err(|_| "The conversation store is unavailable.".to_string())?
                    .migrate_to(
                        &migrate_directory,
                        StorageLocation::WorkingDirectory { path },
                    )
            }),
            switch_to_managed: Arc::new(move |import_existing| {
                let count = switch_storage
                    .lock()
                    .map_err(|_| "The conversation store is unavailable.".to_string())?
                    .switch_to(&switch_directory, StorageLocation::Managed, import_existing)?;
                Ok((StorageLocation::Managed, count))
            }),
        }
    }
}

pub struct StorageMachine {
    pub state: State,
    actors: Actors,
    sender: Sender<Event>,
    receiver: Receiver<Event>,
}

impl StorageMachine {
    pub fn new(actors: Actors) -> Self {
        let (sender, receiver) = std::sync::mpsc::channel();
        Self {
            state: State::Loading,
            actors,
            sender,
            receiver,
        }
    }

    pub fn transition(state: &State, event: &Event) -> Transition {
        match (state, event) {
            (State::Loading, Event::Appeared) => Transition {
                state: State::Loading,
                effects: vec![Effect::LoadLocation],
            },
            (State::Loading, Event::LocationLoaded(Ok(location))) => Transition {
                state: state_for(location, None),
                effects: Vec::new(),
            },
            (State::Loading, Event::LocationLoaded(Err(message))) => Transition {
                state: State::Failed {
                    location: StorageLocation::Managed,
                    message: message.clone(),
                },
                effects: Vec::new(),
            },
            (
                State::Managed { .. } | State::WorkingDirectory { .. },
                Event::ChooseFolderRequested,
            ) => Transition {
                state: State::ChoosingFolder {
                    current: match state {
                        State::Managed { .. } => StorageLocation::Managed,
                        State::WorkingDirectory { path, .. } => {
                            StorageLocation::WorkingDirectory { path: path.clone() }
                        }
                        _ => StorageLocation::Managed,
                    },
                },
                effects: vec![Effect::PickFolder],
            },
            (State::ChoosingFolder { .. }, Event::FolderPicked(Some(path))) => Transition {
                state: State::Migrating {
                    target: StorageLocation::WorkingDirectory { path: path.clone() },
                },
                effects: vec![Effect::MigrateToFolder(path.clone())],
            },
            (State::ChoosingFolder { current }, Event::FolderPicked(None)) => Transition {
                state: state_for(current, None),
                effects: Vec::new(),
            },
            (State::Migrating { .. }, Event::MigrationCompleted(Ok((location, count)))) => {
                Transition {
                    state: state_for(
                        location,
                        Some(format!(
                            "Moved {count} conversation{} to this location.",
                            if *count == 1 { "" } else { "s" }
                        )),
                    ),
                    effects: Vec::new(),
                }
            }
            (State::Migrating { target }, Event::MigrationCompleted(Err(message))) => Transition {
                state: State::Failed {
                    location: target.clone(),
                    message: message.clone(),
                },
                effects: Vec::new(),
            },
            (State::WorkingDirectory { path, .. }, Event::UseManagedRequested) => Transition {
                state: State::ConfirmingManaged { path: path.clone() },
                effects: Vec::new(),
            },
            (State::ConfirmingManaged { path }, Event::ManagedCancelled) => Transition {
                state: State::WorkingDirectory {
                    path: path.clone(),
                    message: None,
                },
                effects: Vec::new(),
            },
            (State::ConfirmingManaged { .. }, Event::ManagedConfirmed { import_existing }) => {
                Transition {
                    state: State::Migrating {
                        target: StorageLocation::Managed,
                    },
                    effects: vec![Effect::SwitchToManaged {
                        import_existing: *import_existing,
                    }],
                }
            }
            (State::Managed { message }, Event::Dismissed) => Transition {
                state: State::Managed {
                    message: message.clone(),
                },
                effects: Vec::new(),
            },
            (State::WorkingDirectory { path, message }, Event::Dismissed) => Transition {
                state: State::WorkingDirectory {
                    path: path.clone(),
                    message: message.clone(),
                },
                effects: Vec::new(),
            },
            (State::Failed { location, .. }, Event::Dismissed | Event::Appeared) => Transition {
                state: state_for(location, None),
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
            Effect::LoadLocation => {
                let load = Arc::clone(&self.actors.load_location);
                thread::spawn(move || {
                    let _ = sender.send(Event::LocationLoaded(load()));
                });
            }
            Effect::PickFolder => {
                let pick = Arc::clone(&self.actors.pick_folder);
                thread::spawn(move || {
                    let _ = sender.send(Event::FolderPicked(pick()));
                });
            }
            Effect::MigrateToFolder(path) => {
                let migrate = Arc::clone(&self.actors.migrate_to_folder);
                thread::spawn(move || {
                    let location = StorageLocation::WorkingDirectory { path: path.clone() };
                    let result = migrate(path).map(|count| (location, count));
                    let _ = sender.send(Event::MigrationCompleted(result));
                });
            }
            Effect::SwitchToManaged { import_existing } => {
                let switch = Arc::clone(&self.actors.switch_to_managed);
                thread::spawn(move || {
                    let _ = sender.send(Event::MigrationCompleted(switch(import_existing)));
                });
            }
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum HandoffState {
    Idle,
    Exporting,
    Exported { json: String },
    Saving,
    Saved { path: String },
    Importing,
    Imported { count: usize },
    Failed { message: String },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum HandoffEvent {
    ExportRequested,
    ExportCompleted(Result<String, String>),
    SaveRequested,
    SaveCompleted(Result<String, String>),
    ImportRequested,
    ImportCompleted(Result<Option<usize>, String>),
    Dismissed,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum HandoffEffect {
    Export,
    SaveFile(String),
    PickAndImport,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HandoffTransition {
    pub state: HandoffState,
    pub effects: Vec<HandoffEffect>,
}

pub struct HandoffActors {
    pub export: Arc<dyn Fn() -> Result<String, String> + Send + Sync>,
    pub save_file: Arc<dyn Fn(String) -> Result<String, String> + Send + Sync>,
    pub pick_and_import: Arc<dyn Fn() -> Result<Option<usize>, String> + Send + Sync>,
}

impl HandoffActors {
    pub fn live(
        storage: Arc<
            std::sync::Mutex<
                crate::routes::conversations::conversation_machine::ConversationStorage,
            >,
        >,
        source: &'static str,
    ) -> Self {
        let export_storage = Arc::clone(&storage);
        let import_storage = storage;
        Self {
            export: Arc::new(move || {
                export_storage
                    .lock()
                    .map_err(|_| "The conversation store is unavailable.".to_string())
                    .and_then(|storage| {
                        crate::routes::conversations::conversation_machine::export_handoff(
                            &storage, source,
                        )
                    })
            }),
            save_file: Arc::new(|json| {
                let Some(path) = rfd::FileDialog::new()
                    .add_filter("Agent Please handoff", &["json"])
                    .set_file_name("agent-please-conversations.json")
                    .save_file()
                else {
                    return Err("Save cancelled.".to_string());
                };
                std::fs::write(&path, json)
                    .map_err(|error| format!("Couldn't save the handoff file: {error}"))?;
                Ok(path.display().to_string())
            }),
            pick_and_import: Arc::new(move || {
                let Some(path) = rfd::FileDialog::new()
                    .add_filter("Agent Please handoff", &["json"])
                    .pick_file()
                else {
                    return Ok(None);
                };
                let json = std::fs::read_to_string(&path)
                    .map_err(|error| format!("Couldn't read the handoff file: {error}"))?;
                let mut storage = import_storage
                    .lock()
                    .map_err(|_| "The conversation store is unavailable.".to_string())?;
                crate::routes::conversations::conversation_machine::import_handoff(
                    &mut storage,
                    &json,
                )
                .map(Some)
            }),
        }
    }
}

pub struct HandoffMachine {
    pub state: HandoffState,
    actors: HandoffActors,
    sender: Sender<HandoffEvent>,
    receiver: Receiver<HandoffEvent>,
}

impl HandoffMachine {
    pub fn new(actors: HandoffActors) -> Self {
        let (sender, receiver) = std::sync::mpsc::channel();
        Self {
            state: HandoffState::Idle,
            actors,
            sender,
            receiver,
        }
    }

    pub fn transition(state: &HandoffState, event: &HandoffEvent) -> HandoffTransition {
        match (state, event) {
            (HandoffState::Idle, HandoffEvent::ExportRequested) => HandoffTransition {
                state: HandoffState::Exporting,
                effects: vec![HandoffEffect::Export],
            },
            (HandoffState::Exporting, HandoffEvent::ExportCompleted(Ok(json))) => {
                HandoffTransition {
                    state: HandoffState::Exported { json: json.clone() },
                    effects: Vec::new(),
                }
            }
            (HandoffState::Exporting, HandoffEvent::ExportCompleted(Err(message))) => {
                HandoffTransition {
                    state: HandoffState::Failed {
                        message: message.clone(),
                    },
                    effects: Vec::new(),
                }
            }
            (HandoffState::Exported { json }, HandoffEvent::SaveRequested) => HandoffTransition {
                state: HandoffState::Saving,
                effects: vec![HandoffEffect::SaveFile(json.clone())],
            },
            (HandoffState::Saving, HandoffEvent::SaveCompleted(Ok(path))) => HandoffTransition {
                state: HandoffState::Saved { path: path.clone() },
                effects: Vec::new(),
            },
            (HandoffState::Saving, HandoffEvent::SaveCompleted(Err(message))) => {
                HandoffTransition {
                    state: HandoffState::Failed {
                        message: message.clone(),
                    },
                    effects: Vec::new(),
                }
            }
            (HandoffState::Idle, HandoffEvent::ImportRequested) => HandoffTransition {
                state: HandoffState::Importing,
                effects: vec![HandoffEffect::PickAndImport],
            },
            (HandoffState::Importing, HandoffEvent::ImportCompleted(Ok(Some(count)))) => {
                HandoffTransition {
                    state: HandoffState::Imported { count: *count },
                    effects: Vec::new(),
                }
            }
            (HandoffState::Importing, HandoffEvent::ImportCompleted(Ok(None))) => {
                HandoffTransition {
                    state: HandoffState::Idle,
                    effects: Vec::new(),
                }
            }
            (HandoffState::Importing, HandoffEvent::ImportCompleted(Err(message))) => {
                HandoffTransition {
                    state: HandoffState::Failed {
                        message: message.clone(),
                    },
                    effects: Vec::new(),
                }
            }
            (
                HandoffState::Exported { .. }
                | HandoffState::Saved { .. }
                | HandoffState::Imported { .. }
                | HandoffState::Failed { .. },
                HandoffEvent::Dismissed,
            ) => HandoffTransition {
                state: HandoffState::Idle,
                effects: Vec::new(),
            },
            _ => HandoffTransition {
                state: state.clone(),
                effects: Vec::new(),
            },
        }
    }

    pub fn apply(&mut self, event: HandoffEvent) -> Vec<HandoffEffect> {
        let transition = Self::transition(&self.state, &event);
        self.state = transition.state;
        transition.effects
    }

    pub fn actors(&self) -> &HandoffActors {
        &self.actors
    }

    pub fn send(&mut self, event: HandoffEvent) {
        for effect in self.apply(event) {
            self.run_effect(effect);
        }
    }

    pub fn drain_events(&mut self) {
        while let Ok(event) = self.receiver.try_recv() {
            self.send(event);
        }
    }

    fn run_effect(&self, effect: HandoffEffect) {
        let sender = self.sender.clone();
        match effect {
            HandoffEffect::Export => {
                let export = Arc::clone(&self.actors.export);
                thread::spawn(move || {
                    let _ = sender.send(HandoffEvent::ExportCompleted(export()));
                });
            }
            HandoffEffect::SaveFile(json) => {
                let save = Arc::clone(&self.actors.save_file);
                thread::spawn(move || {
                    let _ = sender.send(HandoffEvent::SaveCompleted(save(json)));
                });
            }
            HandoffEffect::PickAndImport => {
                let import = Arc::clone(&self.actors.pick_and_import);
                thread::spawn(move || {
                    let _ = sender.send(HandoffEvent::ImportCompleted(import()));
                });
            }
        }
    }
}
