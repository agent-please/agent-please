use std::path::PathBuf;
use std::sync::mpsc::{Receiver, Sender};
use std::sync::{Arc, Mutex};

use windows_reactor::*;

use super::app_machine::{AppMachine, Destination, Event as AppEvent};
use crate::routes::auth::auth_machine::{
    AuthConfiguration, AuthUser, DesktopAuthMachine, Effect as AuthEffect, Event as AuthEvent,
    State as AuthState,
};
use crate::routes::billing::billing_machine::{
    Actors as BillingActors, BillingMachine, Effect as BillingEffect,
};
use crate::routes::billing::billing_screen;
use crate::routes::conversations::conversation_machine::StorageLocation;
use crate::routes::conversations::conversation_machine::{
    Actors as ConversationActors, ConversationHistoryMachine, ConversationStorage,
    Effect as ConversationEffect,
};
use crate::routes::conversations::conversation_screen;
use crate::routes::device_enrollment::device_enrollment_machine::{
    Actors as EnrollmentActors, DeviceEnrollmentMachine, Effect as EnrollmentEffect,
    Event as EnrollmentEvent,
};
use crate::routes::device_enrollment::device_enrollment_screen;
use crate::routes::home::home_dashboard_screen;
use crate::routes::live::live_machine::{
    Actors as LiveActors, Effect as LiveEffect, Event as LiveEvent, LiveMachine,
};
use crate::routes::live::live_screen;
use crate::routes::settings::account_settings_machine::{
    AccountSettingsMachine, Actors as AccountSettingsActors, Effect as AccountSettingsEffect,
    State as AccountSettingsState,
};
use crate::routes::settings::settings_screen::{SettingsScreenContext, render as render_settings};
use crate::routes::settings::storage_machine::{
    Actors as StorageActors, Event as StorageEvent, HandoffActors, HandoffEffect, HandoffEvent,
    HandoffMachine, HandoffState, StorageMachine,
};
use crate::shared::updates::update_machine::{
    Effect as UpdateEffect, Event as UpdateEvent, UpdateConfiguration, UpdateMachine,
};

pub struct AppScreen {
    auth: DesktopAuthMachine,
    app: AppMachine,
    update: UpdateMachine,
    configuration: AuthConfiguration,
    data_directory: PathBuf,
    signed_in_user: Option<AuthUser>,
    conversation: Option<ConversationHistoryMachine>,
    billing: Option<BillingMachine>,
    settings: Option<AccountSettingsMachine>,
    live: Option<LiveMachine>,
    live_event_sender: Option<Sender<LiveEvent>>,
    live_event_receiver: Option<Arc<Mutex<Receiver<LiveEvent>>>>,
    live_event_wait_active: bool,
    enrollment: Option<DeviceEnrollmentMachine>,
    storage: Option<StorageMachine>,
    handoff: Option<HandoffMachine>,
    last_storage_location: Option<StorageLocation>,
    handoff_imported: bool,
    feature_error: Option<String>,
}

#[derive(Clone)]
pub enum Message {
    App(AppEvent),
    Auth(AuthEvent),
    Conversation(crate::routes::conversations::conversation_machine::Event),
    Billing(crate::routes::billing::billing_machine::Event),
    Settings(crate::routes::settings::account_settings_machine::Event),
    Update(UpdateEvent),
    Live(LiveEvent),
    LiveStream(Option<LiveEvent>),
    Enrollment(EnrollmentEvent),
    Storage(StorageEvent),
    Handoff(HandoffEvent),
    OpenUrl(String),
}

impl Component for AppScreen {
    type Input = ();
    type Message = Message;

    fn create(_input: &(), context: &ComponentContext<Self>) -> Self {
        let configuration = AuthConfiguration::from_environment();
        let cache_directory = directories::ProjectDirs::from("", "", "agent-please")
            .map(|directories| directories.cache_dir().to_path_buf())
            .unwrap_or_else(|| PathBuf::from(".").join("agent-please-cache"));
        let mut auth = DesktopAuthMachine::new(configuration.clone());
        let auth_effects = auth.apply(AuthEvent::Started);
        let screen = Self {
            auth,
            app: AppMachine::new(),
            update: UpdateMachine::new(UpdateConfiguration::from_build(cache_directory)),
            configuration,
            data_directory: crate::routes::home::home_machine::default_data_directory(),
            signed_in_user: None,
            conversation: None,
            billing: None,
            settings: None,
            live: None,
            live_event_sender: None,
            live_event_receiver: None,
            live_event_wait_active: false,
            enrollment: None,
            storage: None,
            handoff: None,
            last_storage_location: None,
            handoff_imported: false,
            feature_error: None,
        };
        for effect in auth_effects {
            Self::run_auth_effect(&screen.auth, effect, context);
        }
        screen
    }

    fn update(&mut self, message: Message, context: &ComponentContext<Self>) {
        match message {
            Message::App(event) => self.app.send(event),
            Message::Auth(event) => {
                let effects = self.auth.apply(event);
                for effect in effects {
                    Self::run_auth_effect(&self.auth, effect, context);
                }
                self.sync_authenticated_features(context);
            }
            Message::Conversation(event) => {
                if let Some(machine) = &mut self.conversation {
                    let effects = machine.apply(event);
                    Self::run_conversation_effects(machine, effects, context);
                }
            }
            Message::Billing(event) => {
                if let Some(machine) = &mut self.billing {
                    let effects = machine.apply(event);
                    Self::run_billing_effects(machine, effects, context);
                }
            }
            Message::Settings(event) => {
                if let Some(machine) = &mut self.settings {
                    let effects = machine.apply(event);
                    Self::run_settings_effects(machine, effects, context);
                    if matches!(machine.state, AccountSettingsState::Deleted) {
                        let effects = self.auth.apply(AuthEvent::LocalSessionEnded);
                        for effect in effects {
                            Self::run_auth_effect(&self.auth, effect, context);
                        }
                        self.clear_authenticated_features();
                    }
                }
            }
            Message::Live(event) => {
                self.process_live_event(event, context);
            }
            Message::LiveStream(event) => {
                self.live_event_wait_active = false;
                if let Some(event) = event {
                    self.process_live_event(event, context);
                }
                self.schedule_live_event_wait(context);
            }
            Message::Enrollment(event) => {
                let dismissed = matches!(event, EnrollmentEvent::Dismissed);
                if let Some(machine) = &mut self.enrollment {
                    let effects = machine.apply(event);
                    Self::run_enrollment_effects(machine, effects, context);
                }
                if dismissed {
                    self.app
                        .send(AppEvent::DestinationSelected(Destination::Settings));
                }
            }
            Message::Storage(event) => {
                if let Some(machine) = &mut self.storage {
                    let effects = machine.apply(event);
                    Self::run_storage_effects(machine, effects, context);
                    let location = match &machine.state {
                        crate::routes::settings::storage_machine::State::Managed { .. } => {
                            Some(StorageLocation::Managed)
                        }
                        crate::routes::settings::storage_machine::State::WorkingDirectory {
                            path,
                            ..
                        } => Some(StorageLocation::WorkingDirectory { path: path.clone() }),
                        _ => None,
                    };
                    if location != self.last_storage_location {
                        if self.last_storage_location.is_some()
                            && let Some(conversation) = &mut self.conversation
                        {
                            let effects = conversation.apply(
                                crate::routes::conversations::conversation_machine::Event::Started,
                            );
                            Self::run_conversation_effects(conversation, effects, context);
                        }
                        self.last_storage_location = location;
                    }
                }
            }
            Message::Handoff(event) => {
                if let Some(machine) = &mut self.handoff {
                    let effects = machine.apply(event);
                    Self::run_handoff_effects(machine, effects, context);
                    let imported = matches!(machine.state, HandoffState::Imported { .. });
                    if imported
                        && !self.handoff_imported
                        && let Some(conversation) = &mut self.conversation
                    {
                        let effects = conversation.apply(
                            crate::routes::conversations::conversation_machine::Event::Started,
                        );
                        Self::run_conversation_effects(conversation, effects, context);
                    }
                    self.handoff_imported = imported;
                }
            }
            Message::Update(event) => {
                let effects = self.update.apply(event);
                for effect in effects {
                    Self::run_update_effect(&self.update, effect, context);
                }
            }
            Message::OpenUrl(url) => {
                let _ = webbrowser::open(&url);
            }
        }
    }

    fn view(&self, _input: &(), context: &mut ViewContext<Self>) -> View {
        let mut children: Vec<View> =
            vec![TextBlock::new().text("Agent Please").font_size(30.0).into()];
        match &self.auth.state {
            AuthState::Authenticated { user } => {
                children.push(
                    TextBlock::new()
                        .text(format!("{} ({})", user.display_name, user.name))
                        .into(),
                );
                children.push(
                    Button::new()
                        .content("Sign out")
                        .on_click(context.message(Message::Auth(AuthEvent::SignOutRequested)))
                        .into(),
                );
                let mut navigation: Vec<View> = Vec::new();
                for destination in Destination::ALL {
                    let selected = self.app.state.destination == destination;
                    navigation.push(
                        Button::new()
                            .content(if selected {
                                format!("{} (current)", destination.title())
                            } else {
                                destination.title().to_string()
                            })
                            .on_click(
                                context.message(Message::App(AppEvent::DestinationSelected(
                                    destination,
                                ))),
                            )
                            .into(),
                    );
                }
                children.push(
                    StackPanel::new()
                        .orientation(Orientation::Horizontal)
                        .spacing(8.0)
                        .children(navigation)
                        .into(),
                );
                if let Some(message) = &self.feature_error {
                    children.push(TextBlock::new().text(message.clone()).into());
                } else {
                    let route = match self.app.state.destination {
                        Destination::Home => match (&self.conversation, &self.billing) {
                            (Some(conversation), Some(billing)) => home_dashboard_screen::render(
                                user,
                                &conversation.state,
                                &billing.state,
                                context,
                            ),
                            _ => TextBlock::new().text("Opening your local space…").into(),
                        },
                        Destination::Live => match &self.live {
                            Some(live) => live_screen::render(&live.state, user, context),
                            None => TextBlock::new().text("Opening live conversation…").into(),
                        },
                        Destination::History => match &self.conversation {
                            Some(conversation) => {
                                conversation_screen::render(&conversation.state, context)
                            }
                            None => TextBlock::new().text("Opening conversations…").into(),
                        },
                        Destination::Billing => match &self.billing {
                            Some(billing) => billing_screen::render(
                                &billing.state,
                                &self.configuration.web_base_url,
                                context,
                            ),
                            None => TextBlock::new().text("Opening billing…").into(),
                        },
                        Destination::LinkDevice => match &self.enrollment {
                            Some(enrollment) => {
                                device_enrollment_screen::render(&enrollment.state, context)
                            }
                            None => TextBlock::new().text("Opening device linking…").into(),
                        },
                        Destination::Settings => {
                            match (&self.settings, &self.storage, &self.handoff) {
                                (Some(settings), Some(storage), Some(handoff)) => {
                                    let conversation_state = self
                                        .conversation
                                        .as_ref()
                                        .map(|conversation| conversation.state.clone())
                                        .unwrap_or(
                                            crate::routes::conversations::conversation_machine::State::Loading {
                                                conversations: Vec::new(),
                                            },
                                        );
                                    render_settings(
                                        SettingsScreenContext {
                                            state: &settings.state,
                                            conversation_state: &conversation_state,
                                            storage_state: &storage.state,
                                            handoff_state: &handoff.state,
                                            update_state: &self.update.state,
                                            web_base_url: &self.configuration.web_base_url,
                                            data_directory: &self
                                                .data_directory
                                                .display()
                                                .to_string(),
                                        },
                                        context,
                                    )
                                }
                                _ => TextBlock::new().text("Opening settings…").into(),
                            }
                        }
                    };
                    children.push(route);
                }
            }
            _ => children.push(auth_view(&self.auth.state, context)),
        }
        ScrollViewer::new()
            .content(StackPanel::new().spacing(12.0).children(children))
            .into()
    }
}

impl AppScreen {
    fn sync_authenticated_features(&mut self, context: &ComponentContext<Self>) {
        match self.auth.state.clone() {
            AuthState::Authenticated { user } => self.open_authenticated_features(&user, context),
            _ if self.signed_in_user.is_some() => self.clear_authenticated_features(),
            _ => {}
        }
    }

    fn open_authenticated_features(&mut self, user: &AuthUser, context: &ComponentContext<Self>) {
        if self.signed_in_user.as_ref().map(|current| &current.id) == Some(&user.id) {
            return;
        }
        self.signed_in_user = Some(user.clone());
        self.feature_error = None;
        match ConversationStorage::open(&self.data_directory) {
            Ok(store) => {
                let store = Arc::new(Mutex::new(store));
                let mut conversation = ConversationHistoryMachine::new(
                    ConversationActors::from_store(user.id.clone(), Arc::clone(&store)),
                );
                let effects = conversation
                    .apply(crate::routes::conversations::conversation_machine::Event::Started);
                Self::run_conversation_effects(&conversation, effects, context);
                self.conversation = Some(conversation);
                let mut billing = BillingMachine::new(BillingActors::live(
                    self.configuration.api_base_url.clone(),
                ));
                let effects =
                    billing.apply(crate::routes::billing::billing_machine::Event::Started);
                Self::run_billing_effects(&billing, effects, context);
                self.billing = Some(billing);
                self.settings = Some(AccountSettingsMachine::new(
                    user.clone(),
                    AccountSettingsActors::live(self.configuration.api_base_url.clone()),
                ));
                let (live_sender, live_receiver) = std::sync::mpsc::channel();
                self.live = Some(LiveMachine::new(LiveActors::live(
                    self.configuration.api_base_url.clone(),
                    Arc::clone(&store),
                )));
                self.live_event_sender = Some(live_sender);
                self.live_event_receiver = Some(Arc::new(Mutex::new(live_receiver)));
                self.enrollment = Some(DeviceEnrollmentMachine::new(EnrollmentActors::live(
                    self.configuration.api_base_url.clone(),
                    self.configuration.web_base_url.clone(),
                )));
                let mut storage_machine = StorageMachine::new(StorageActors::live(
                    Arc::clone(&store),
                    self.data_directory.clone(),
                ));
                storage_machine.send(StorageEvent::Appeared);
                self.storage = Some(storage_machine);
                self.handoff = Some(HandoffMachine::new(HandoffActors::live(
                    Arc::clone(&store),
                    "windows",
                )));
                self.schedule_live_event_wait(context);
            }
            Err(message) => {
                self.feature_error = Some(message);
                self.conversation = None;
                self.billing = None;
                self.settings = None;
                self.live = None;
                self.live_event_sender = None;
                self.live_event_receiver = None;
                self.enrollment = None;
                self.storage = None;
                self.handoff = None;
                self.last_storage_location = None;
                self.handoff_imported = false;
            }
        }
    }

    fn clear_authenticated_features(&mut self) {
        self.signed_in_user = None;
        self.conversation = None;
        self.billing = None;
        self.settings = None;
        self.live = None;
        self.live_event_sender = None;
        self.live_event_receiver = None;
        self.live_event_wait_active = false;
        self.enrollment = None;
        self.storage = None;
        self.handoff = None;
        self.last_storage_location = None;
        self.handoff_imported = false;
        self.feature_error = None;
        self.app
            .send(AppEvent::DestinationSelected(Destination::Home));
    }

    fn process_live_event(&mut self, event: LiveEvent, context: &ComponentContext<Self>) {
        let effects = self
            .live
            .as_mut()
            .map(|machine| machine.apply(event))
            .unwrap_or_default();
        self.run_live_effects(effects, context);
        self.schedule_live_event_wait(context);
    }

    fn schedule_live_event_wait(&mut self, context: &ComponentContext<Self>) {
        if self.live_event_wait_active {
            return;
        }
        let Some(receiver) = self.live_event_receiver.clone() else {
            return;
        };
        self.live_event_wait_active = true;
        context.spawn_background(move |_| {
            let event = receiver
                .lock()
                .ok()
                .and_then(|receiver| receiver.recv().ok());
            Message::LiveStream(event)
        });
    }

    fn run_live_effects(&mut self, effects: Vec<LiveEffect>, context: &ComponentContext<Self>) {
        for effect in effects {
            match effect {
                LiveEffect::RequestPermission { run_id } => {
                    let Some(machine) = &self.live else {
                        continue;
                    };
                    let actor = Arc::clone(&machine.actors().request_permission);
                    context.spawn_background(move |_| {
                        Message::Live(LiveEvent::PermissionCompleted {
                            run_id,
                            result: actor(),
                        })
                    });
                }
                LiveEffect::CreateSession { pending } => {
                    let Some(machine) = &self.live else {
                        continue;
                    };
                    let actor = Arc::clone(&machine.actors().create_session);
                    let run_id = pending.run_id.clone();
                    context.spawn_background(move |_| {
                        Message::Live(LiveEvent::SessionCreated {
                            run_id,
                            result: actor(pending),
                        })
                    });
                }
                LiveEffect::Connect { run_id, session } => {
                    let (Some(machine), Some(sender)) =
                        (&self.live, self.live_event_sender.clone())
                    else {
                        continue;
                    };
                    let actor = Arc::clone(&machine.actors().connect);
                    context.spawn_background(move |_| {
                        let result = actor(session, sender, run_id.clone());
                        Message::Live(LiveEvent::ConnectionEstablished { run_id, result })
                    });
                }
                LiveEffect::StartAudio { run_id } => {
                    let (Some(machine), Some(sender)) =
                        (&self.live, self.live_event_sender.clone())
                    else {
                        continue;
                    };
                    let actor = Arc::clone(&machine.actors().start_audio);
                    context.spawn_background(move |_| {
                        let result = actor(sender, run_id.clone());
                        Message::Live(LiveEvent::AudioStarted { run_id, result })
                    });
                }
                LiveEffect::StartVisual { run_id, kind } => {
                    let (Some(machine), Some(sender)) =
                        (&self.live, self.live_event_sender.clone())
                    else {
                        continue;
                    };
                    let actor = Arc::clone(&machine.actors().start_visual);
                    context.spawn_background(move |_| {
                        let result = actor(kind, sender, run_id.clone());
                        Message::Live(LiveEvent::VisualCaptureStarted {
                            run_id,
                            kind,
                            result,
                        })
                    });
                }
                LiveEffect::RunSearch {
                    run_id,
                    call_id,
                    query,
                } => {
                    let Some(machine) = &self.live else {
                        continue;
                    };
                    let actor = Arc::clone(&machine.actors().search);
                    context.spawn_background(move |_| {
                        Message::Live(LiveEvent::SearchCompleted {
                            run_id,
                            call_id,
                            result: actor(query),
                        })
                    });
                }
                local_effect => {
                    if let Some(machine) = &mut self.live {
                        machine.execute_effect(local_effect);
                    }
                }
            }
        }
    }

    fn run_auth_effect(
        auth: &DesktopAuthMachine,
        effect: AuthEffect,
        context: &ComponentContext<Self>,
    ) {
        match effect {
            AuthEffect::PrepareSignIn { link_device } => {
                let actor = Arc::clone(&auth.actors().prepare_sign_in);
                context.spawn_background(move |_| {
                    Message::Auth(AuthEvent::SignInPrepared(actor(link_device)))
                });
            }
            AuthEffect::WaitForBrowser {
                state,
                verifier,
                link_device,
            } => {
                let actor = Arc::clone(&auth.actors().wait_for_browser);
                context.spawn_background(move |_| {
                    Message::Auth(AuthEvent::BrowserCallbackReceived(actor(
                        state,
                        verifier,
                        link_device,
                    )))
                });
            }
            AuthEffect::ExchangeCode {
                code,
                verifier,
                redirect_uri,
            } => {
                let actor = Arc::clone(&auth.actors().exchange_code);
                context.spawn_background(move |_| {
                    Message::Auth(AuthEvent::SessionExchanged(actor(
                        code,
                        verifier,
                        redirect_uri,
                    )))
                });
            }
            AuthEffect::RestoreSession => {
                let actor = Arc::clone(&auth.actors().restore_session);
                context
                    .spawn_background(move |_| Message::Auth(AuthEvent::SessionRestored(actor())));
            }
            AuthEffect::SignOut => {
                let actor = Arc::clone(&auth.actors().sign_out);
                context.spawn_background(move |_| Message::Auth(AuthEvent::SessionEnded(actor())));
            }
            AuthEffect::ClearLocalSession => {
                context.spawn_background(move |_| {
                    let _ = crate::routes::auth::auth_machine::clear_stored_session();
                    Message::Auth(AuthEvent::SessionEnded(Ok(())))
                });
            }
            AuthEffect::OpenAccountSettings => {
                let _ = webbrowser::open("https://agentp.lease/settings");
            }
        }
    }

    fn run_conversation_effects(
        machine: &ConversationHistoryMachine,
        effects: Vec<ConversationEffect>,
        context: &ComponentContext<Self>,
    ) {
        for effect in effects {
            match effect {
                ConversationEffect::LoadConversations => {
                    let list = Arc::clone(&machine.actors().list);
                    context.spawn_background(move |_| {
                        Message::Conversation(
                            crate::routes::conversations::conversation_machine::Event::ConversationsLoaded(
                                list(),
                            ),
                        )
                    });
                }
                ConversationEffect::LoadConversation(conversation_id) => {
                    let load = Arc::clone(&machine.actors().load);
                    context.spawn_background(move |_| {
                        Message::Conversation(
                            crate::routes::conversations::conversation_machine::Event::ConversationLoaded(
                                load(conversation_id),
                            ),
                        )
                    });
                }
                ConversationEffect::DeleteConversation(conversation_id) => {
                    let delete = Arc::clone(&machine.actors().delete);
                    let deleted_id = conversation_id.clone();
                    context.spawn_background(move |_| {
                        Message::Conversation(
                            crate::routes::conversations::conversation_machine::Event::DeleteCompleted(
                                delete(conversation_id).map(|()| deleted_id),
                            ),
                        )
                    });
                }
            }
        }
    }

    fn run_billing_effects(
        machine: &BillingMachine,
        effects: Vec<BillingEffect>,
        context: &ComponentContext<Self>,
    ) {
        for effect in effects {
            match effect {
                BillingEffect::Load => {
                    let load = Arc::clone(&machine.actors().load);
                    context.spawn_background(move |_| {
                        Message::Billing(crate::routes::billing::billing_machine::Event::Loaded(
                            load(),
                        ))
                    });
                }
            }
        }
    }

    fn run_settings_effects(
        machine: &AccountSettingsMachine,
        effects: Vec<AccountSettingsEffect>,
        context: &ComponentContext<Self>,
    ) {
        for effect in effects {
            match effect {
                AccountSettingsEffect::Save(name) => {
                    let save = Arc::clone(&machine.actors().save);
                    context.spawn_background(move |_| {
                        Message::Settings(
                            crate::routes::settings::account_settings_machine::Event::SaveCompleted(
                                save(name),
                            ),
                        )
                    });
                }
                AccountSettingsEffect::Delete => {
                    let delete = Arc::clone(&machine.actors().delete);
                    context.spawn_background(move |_| {
                        Message::Settings(
                            crate::routes::settings::account_settings_machine::Event::DeleteCompleted(
                                delete(),
                            ),
                        )
                    });
                }
            }
        }
    }

    fn run_storage_effects(
        machine: &StorageMachine,
        effects: Vec<crate::routes::settings::storage_machine::Effect>,
        context: &ComponentContext<Self>,
    ) {
        for effect in effects {
            match effect {
                crate::routes::settings::storage_machine::Effect::LoadLocation => {
                    let actor = Arc::clone(&machine.actors().load_location);
                    context.spawn_background(move |_| {
                        Message::Storage(StorageEvent::LocationLoaded(actor()))
                    });
                }
                crate::routes::settings::storage_machine::Effect::PickFolder => {
                    let actor = Arc::clone(&machine.actors().pick_folder);
                    context.spawn_background(move |_| {
                        Message::Storage(StorageEvent::FolderPicked(actor()))
                    });
                }
                crate::routes::settings::storage_machine::Effect::MigrateToFolder(path) => {
                    let actor = Arc::clone(&machine.actors().migrate_to_folder);
                    let location = StorageLocation::WorkingDirectory { path: path.clone() };
                    context.spawn_background(move |_| {
                        Message::Storage(StorageEvent::MigrationCompleted(
                            actor(path).map(|count| (location, count)),
                        ))
                    });
                }
                crate::routes::settings::storage_machine::Effect::SwitchToManaged {
                    import_existing,
                } => {
                    let actor = Arc::clone(&machine.actors().switch_to_managed);
                    context.spawn_background(move |_| {
                        Message::Storage(StorageEvent::MigrationCompleted(actor(import_existing)))
                    });
                }
            }
        }
    }

    fn run_handoff_effects(
        machine: &HandoffMachine,
        effects: Vec<HandoffEffect>,
        context: &ComponentContext<Self>,
    ) {
        for effect in effects {
            match effect {
                HandoffEffect::Export => {
                    let actor = Arc::clone(&machine.actors().export);
                    context.spawn_background(move |_| {
                        Message::Handoff(HandoffEvent::ExportCompleted(actor()))
                    });
                }
                HandoffEffect::SaveFile(json) => {
                    let actor = Arc::clone(&machine.actors().save_file);
                    context.spawn_background(move |_| {
                        Message::Handoff(HandoffEvent::SaveCompleted(actor(json)))
                    });
                }
                HandoffEffect::PickAndImport => {
                    let actor = Arc::clone(&machine.actors().pick_and_import);
                    context.spawn_background(move |_| {
                        Message::Handoff(HandoffEvent::ImportCompleted(actor()))
                    });
                }
            }
        }
    }

    fn run_enrollment_effects(
        machine: &DeviceEnrollmentMachine,
        effects: Vec<EnrollmentEffect>,
        context: &ComponentContext<Self>,
    ) {
        for effect in effects {
            match effect {
                EnrollmentEffect::StartPairing => {
                    let actor = Arc::clone(&machine.actors().start_pairing);
                    context.spawn_background(move |_| {
                        Message::Enrollment(EnrollmentEvent::PairingStarted(actor()))
                    });
                }
                EnrollmentEffect::WaitForStatus { pairing_id } => {
                    let actor = Arc::clone(&machine.actors().wait_for_status);
                    context.spawn_background(move |_| {
                        Message::Enrollment(EnrollmentEvent::StatusReceived(actor(pairing_id)))
                    });
                }
                EnrollmentEffect::Cancel { pairing_id } => {
                    let actor = Arc::clone(&machine.actors().cancel);
                    context.spawn_background(move |_| {
                        Message::Enrollment(EnrollmentEvent::CancelCompleted(actor(pairing_id)))
                    });
                }
            }
        }
    }

    fn run_update_effect(
        update: &UpdateMachine,
        effect: UpdateEffect,
        context: &ComponentContext<Self>,
    ) {
        match effect {
            UpdateEffect::Check => {
                let actor = Arc::clone(&update.actors().check);
                context.spawn_background(move |_| {
                    Message::Update(UpdateEvent::CheckCompleted(actor()))
                });
            }
            UpdateEffect::Download { release } => {
                let actor = Arc::clone(&update.actors().download);
                context.spawn_background(move |_| {
                    Message::Update(UpdateEvent::DownloadCompleted(actor(release)))
                });
            }
            UpdateEffect::Install { downloaded } => {
                let actor = Arc::clone(&update.actors().install);
                context.spawn_background(move |_| {
                    Message::Update(UpdateEvent::InstallCompleted(actor(downloaded)))
                });
            }
        }
    }
}

fn auth_view(state: &AuthState, context: &mut ViewContext<AppScreen>) -> View {
    match state {
        AuthState::Loading => StackPanel::new()
            .spacing(12.0)
            .children(vec![
                TextBlock::new().text("Agent Please").into(),
                ProgressRing::new()
                    .is_active(true)
                    .is_indeterminate(true)
                    .into(),
                TextBlock::new().text("Checking your session…").into(),
            ])
            .into(),
        AuthState::SignedOut => StackPanel::new()
            .spacing(12.0)
            .children(vec![
                TextBlock::new().text("Agent Please").into(),
                TextBlock::new()
                    .text("Sign in with your browser to use your Agent Please account.")
                    .text_wrapping(TextWrapping::Wrap)
                    .into(),
                Button::new()
                    .content("Sign in with browser")
                    .on_click(context.message(Message::Auth(AuthEvent::SignInRequested)))
                    .into(),
            ])
            .into(),
        AuthState::Preparing => StackPanel::new()
            .spacing(12.0)
            .children(vec![
                TextBlock::new().text("Agent Please").into(),
                ProgressRing::new()
                    .is_active(true)
                    .is_indeterminate(true)
                    .into(),
                TextBlock::new()
                    .text("Preparing a secure browser sign-in…")
                    .into(),
            ])
            .into(),
        AuthState::WaitingForBrowser { .. } => StackPanel::new()
            .spacing(12.0)
            .children(vec![
                TextBlock::new().text("Agent Please").into(),
                ProgressRing::new()
                    .is_active(true)
                    .is_indeterminate(true)
                    .into(),
                TextBlock::new()
                    .text("Finish signing in using your browser. This window will continue automatically.")
                    .text_wrapping(TextWrapping::Wrap)
                    .into(),
            ])
            .into(),
        AuthState::Exchanging => StackPanel::new()
            .spacing(12.0)
            .children(vec![
                TextBlock::new().text("Agent Please").into(),
                ProgressRing::new()
                    .is_active(true)
                    .is_indeterminate(true)
                    .into(),
                TextBlock::new().text("Completing sign-in…").into(),
            ])
            .into(),
        AuthState::Authenticated { .. } => StackPanel::new().into(),
        AuthState::Failed { message } => StackPanel::new()
            .spacing(12.0)
            .children(vec![
                TextBlock::new().text("Agent Please").into(),
                TextBlock::new()
                    .text(message.clone())
                    .text_wrapping(TextWrapping::Wrap)
                    .into(),
                Button::new()
                    .content("Try Again")
                    .on_click(context.message(Message::Auth(AuthEvent::Started)))
                    .into(),
            ])
            .into(),
    }
}
