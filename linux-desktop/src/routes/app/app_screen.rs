use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use eframe::egui::{self, RichText, ViewportCommand};

use super::app_machine::{AppMachine, Destination, Event as AppEvent};
use crate::routes::auth::auth_machine::{
    AuthConfiguration, AuthMachine, AuthUser, Event as AuthEvent, State as AuthState,
};
use crate::routes::auth::auth_screen::auth_screen;
use crate::routes::billing::billing_machine::{Actors as BillingActors, BillingMachine};
use crate::routes::billing::billing_screen;
use crate::routes::conversations::conversation_machine::StorageLocation;
use crate::routes::conversations::conversation_machine::{
    Actors as ConversationActors, ConversationHistoryMachine, ConversationStorage,
};
use crate::routes::conversations::conversation_screen;
use crate::routes::device_enrollment::device_enrollment_machine::{
    Actors as EnrollmentActors, DeviceEnrollmentMachine,
};
use crate::routes::device_enrollment::device_enrollment_screen;
use crate::routes::home::home_dashboard_screen;
use crate::routes::live::live_machine::{Actors as LiveActors, LiveMachine, State as LiveState};
use crate::routes::live::live_screen;
use crate::routes::settings::account_settings_machine::{
    AccountSettingsMachine, Actors as AccountSettingsActors, State as AccountSettingsState,
};
use crate::routes::settings::settings_screen::{SettingsScreenContext, render as render_settings};
use crate::routes::settings::storage_machine::{
    Actors as StorageActors, Event as StorageEvent, HandoffActors, HandoffMachine, HandoffState,
    StorageMachine,
};
use crate::shared::updates::update_machine::{State as UpdateState, UpdateMachine};

pub struct AgentPleaseScreen {
    app_machine: AppMachine,
    update_machine: UpdateMachine,
    auth_machine: AuthMachine,
    configuration: AuthConfiguration,
    data_directory: PathBuf,
    signed_in_user: Option<AuthUser>,
    conversation_store: Option<Arc<Mutex<ConversationStorage>>>,
    conversation_machine: Option<ConversationHistoryMachine>,
    billing_machine: Option<BillingMachine>,
    settings_machine: Option<AccountSettingsMachine>,
    live_machine: Option<LiveMachine>,
    enrollment_machine: Option<DeviceEnrollmentMachine>,
    storage_machine: Option<StorageMachine>,
    handoff_machine: Option<HandoffMachine>,
    last_storage_location: Option<StorageLocation>,
    handoff_imported: bool,
    feature_error: Option<String>,
}

impl AgentPleaseScreen {
    pub fn new(
        configuration: AuthConfiguration,
        update_machine: UpdateMachine,
        mut auth_machine: AuthMachine,
        data_directory: PathBuf,
    ) -> Self {
        auth_machine.send(AuthEvent::Started);
        Self {
            app_machine: AppMachine::new(),
            update_machine,
            auth_machine,
            configuration,
            data_directory,
            signed_in_user: None,
            conversation_store: None,
            conversation_machine: None,
            billing_machine: None,
            settings_machine: None,
            live_machine: None,
            enrollment_machine: None,
            storage_machine: None,
            handoff_machine: None,
            last_storage_location: None,
            handoff_imported: false,
            feature_error: None,
        }
    }

    fn open_signed_in_features(&mut self, user: &AuthUser) {
        if self.signed_in_user.as_ref().map(|current| &current.id) == Some(&user.id) {
            return;
        }
        self.signed_in_user = Some(user.clone());
        self.feature_error = None;
        match ConversationStorage::open(&self.data_directory) {
            Ok(store) => {
                let store = Arc::new(Mutex::new(store));
                self.conversation_store = Some(Arc::clone(&store));
                let mut conversation_machine = ConversationHistoryMachine::new(
                    ConversationActors::from_store(user.id.clone(), Arc::clone(&store)),
                );
                conversation_machine
                    .send(crate::routes::conversations::conversation_machine::Event::Started);
                self.conversation_machine = Some(conversation_machine);
                let mut billing_machine = BillingMachine::new(BillingActors::live(
                    self.configuration.api_base_url.clone(),
                ));
                billing_machine.send(crate::routes::billing::billing_machine::Event::Started);
                self.billing_machine = Some(billing_machine);
                self.settings_machine = Some(AccountSettingsMachine::new(
                    user.clone(),
                    AccountSettingsActors::live(self.configuration.api_base_url.clone()),
                ));
                self.live_machine = Some(LiveMachine::new(LiveActors::live(
                    self.configuration.api_base_url.clone(),
                    Arc::clone(&store),
                )));
                self.enrollment_machine =
                    Some(DeviceEnrollmentMachine::new(EnrollmentActors::live(
                        self.configuration.api_base_url.clone(),
                        self.configuration.web_base_url.clone(),
                    )));
                let mut storage_machine = StorageMachine::new(StorageActors::live(
                    Arc::clone(&store),
                    self.data_directory.clone(),
                ));
                storage_machine.send(StorageEvent::Appeared);
                self.storage_machine = Some(storage_machine);
                self.handoff_machine = Some(HandoffMachine::new(HandoffActors::live(
                    Arc::clone(&store),
                    "linux",
                )));
            }
            Err(message) => {
                self.feature_error = Some(message);
                self.conversation_store = None;
                self.conversation_machine = None;
                self.billing_machine = None;
                self.settings_machine = None;
                self.live_machine = None;
                self.enrollment_machine = None;
                self.storage_machine = None;
                self.handoff_machine = None;
                self.last_storage_location = None;
                self.handoff_imported = false;
            }
        }
    }

    fn clear_signed_in_features(&mut self) {
        self.signed_in_user = None;
        self.conversation_store = None;
        self.conversation_machine = None;
        self.billing_machine = None;
        self.settings_machine = None;
        self.live_machine = None;
        self.enrollment_machine = None;
        self.storage_machine = None;
        self.handoff_machine = None;
        self.last_storage_location = None;
        self.handoff_imported = false;
        self.feature_error = None;
        self.app_machine
            .send(AppEvent::DestinationSelected(Destination::Home));
    }
}

impl eframe::App for AgentPleaseScreen {
    fn logic(&mut self, context: &egui::Context, _frame: &mut eframe::Frame) {
        self.auth_machine.drain_events();
        match self.auth_machine.state.clone() {
            AuthState::Authenticated { user } => self.open_signed_in_features(&user),
            _ if self.signed_in_user.is_some() => self.clear_signed_in_features(),
            _ => {}
        }

        if let Some(machine) = &mut self.conversation_machine {
            machine.drain_events();
        }
        if let Some(machine) = &mut self.billing_machine {
            machine.drain_events();
        }
        if let Some(machine) = &mut self.settings_machine {
            machine.drain_events();
            if matches!(machine.state, AccountSettingsState::Deleted) {
                self.auth_machine.send(AuthEvent::LocalSessionEnded);
                self.clear_signed_in_features();
            }
        }
        if let Some(machine) = &mut self.live_machine {
            machine.drain_events();
        }
        if let Some(machine) = &mut self.enrollment_machine {
            machine.drain_events();
        }
        if let Some(machine) = &mut self.storage_machine {
            machine.drain_events();
            let location = match &machine.state {
                crate::routes::settings::storage_machine::State::Managed { .. } => {
                    Some(StorageLocation::Managed)
                }
                crate::routes::settings::storage_machine::State::WorkingDirectory {
                    path, ..
                } => Some(StorageLocation::WorkingDirectory { path: path.clone() }),
                _ => None,
            };
            if location != self.last_storage_location {
                if self.last_storage_location.is_some()
                    && let Some(conversation_machine) = &mut self.conversation_machine
                {
                    conversation_machine
                        .send(crate::routes::conversations::conversation_machine::Event::Started);
                }
                self.last_storage_location = location;
            }
        }
        if let Some(machine) = &mut self.handoff_machine {
            machine.drain_events();
            let imported = matches!(machine.state, HandoffState::Imported { .. });
            if imported
                && !self.handoff_imported
                && let Some(conversation_machine) = &mut self.conversation_machine
            {
                conversation_machine
                    .send(crate::routes::conversations::conversation_machine::Event::Started);
            }
            self.handoff_imported = imported;
        }
        self.update_machine.drain_events();

        let busy = matches!(self.auth_machine.state, AuthState::Loading)
            || matches!(
                self.update_machine.state,
                UpdateState::Checking
                    | UpdateState::Downloading { .. }
                    | UpdateState::Installing { .. }
            )
            || self
                .conversation_machine
                .as_ref()
                .is_some_and(|machine| {
                    matches!(
                        machine.state,
                        crate::routes::conversations::conversation_machine::State::Loading { .. }
                            | crate::routes::conversations::conversation_machine::State::LoadingConversation { .. }
                            | crate::routes::conversations::conversation_machine::State::Deleting { .. }
                    )
                })
            || self.billing_machine.as_ref().is_some_and(|machine| {
                matches!(
                    machine.state,
                    crate::routes::billing::billing_machine::State::Loading { .. }
                )
            })
            || self.settings_machine.as_ref().is_some_and(|machine| {
                matches!(
                    machine.state,
                    AccountSettingsState::Editing {
                        save: crate::routes::settings::account_settings_machine::SaveState::Saving,
                        ..
                    } | AccountSettingsState::Editing {
                        delete: crate::routes::settings::account_settings_machine::DeleteState::Deleting,
                        ..
                    }
                )
            })
            || self.live_machine.as_ref().is_some_and(|machine| {
                !matches!(machine.state, LiveState::Idle | LiveState::Ended { .. })
            })
            || self.enrollment_machine.as_ref().is_some_and(|machine| {
                matches!(
                    machine.state,
                    crate::routes::device_enrollment::device_enrollment_machine::State::Starting
                        | crate::routes::device_enrollment::device_enrollment_machine::State::Cancelling(_)
                )
            })
            || self.storage_machine.as_ref().is_some_and(|machine| {
                matches!(
                    machine.state,
                    crate::routes::settings::storage_machine::State::Loading
                        | crate::routes::settings::storage_machine::State::ChoosingFolder { .. }
                        | crate::routes::settings::storage_machine::State::Migrating { .. }
                )
            })
            || self.handoff_machine.as_ref().is_some_and(|machine| {
                matches!(
                    machine.state,
                    HandoffState::Exporting
                        | HandoffState::Saving
                        | HandoffState::Importing
                )
            });
        if busy {
            context.request_repaint_after(Duration::from_millis(100));
        }
    }

    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let context = ui.ctx().clone();
        let auth_state = self.auth_machine.state.clone();
        let update_state = self.update_machine.state.clone();

        egui::Panel::top("desktop_menu_bar").show(ui, |ui| {
            ui.horizontal(|ui| {
                ui.menu_button("File", |ui| {
                    if ui.button("Quit Agent Please").clicked() {
                        context.send_viewport_cmd(ViewportCommand::Close);
                    }
                });
                ui.menu_button("Help", |ui| {
                    if ui.button("Check for Updates").clicked() {
                        self.update_machine
                            .send(crate::shared::updates::update_machine::Event::CheckRequested);
                        ui.close();
                    }
                });
            });
        });

        if let AuthState::Authenticated { user } = &auth_state {
            let user = user.clone();
            egui::Panel::left("destinations")
                .resizable(false)
                .default_size(220.0)
                .show(ui, |ui| {
                    ui.add_space(12.0);
                    ui.label(RichText::new("Agent Please").size(22.0).strong());
                    ui.add_space(16.0);
                    for destination in Destination::ALL {
                        let selected = self.app_machine.state.destination == destination;
                        if ui
                            .add_sized(
                                [196.0, 34.0],
                                egui::Button::new(destination.title()).selected(selected),
                            )
                            .clicked()
                        {
                            self.app_machine
                                .send(AppEvent::DestinationSelected(destination));
                        }
                    }
                    ui.with_layout(egui::Layout::bottom_up(egui::Align::LEFT), |ui| {
                        if ui.button("Sign Out").clicked() {
                            self.auth_machine.send(AuthEvent::SignOutRequested);
                        }
                        if ui.button("Account Settings").clicked() {
                            self.app_machine
                                .send(AppEvent::DestinationSelected(Destination::Settings));
                        }
                        ui.label(&user.name);
                        ui.label(RichText::new(&user.display_name).strong());
                    });
                });

            egui::CentralPanel::default().show(ui, |ui| {
                egui::ScrollArea::vertical().show(ui, |ui| {
                    ui.set_max_width(1000.0);
                    if let Some(message) = &self.feature_error {
                        ui.colored_label(ui.visuals().error_fg_color, message);
                        if ui.button("Try Again").clicked() {
                            self.signed_in_user = None;
                            self.open_signed_in_features(&user);
                        }
                        return;
                    }
                    match self.app_machine.state.destination {
                        Destination::Home => {
                            if let (
                                Some(conversation_machine),
                                Some(billing_machine),
                            ) = (
                                self.conversation_machine.as_mut(),
                                self.billing_machine.as_mut(),
                            ) {
                                let conversation_state = conversation_machine.state.clone();
                                let billing_state = billing_machine.state.clone();
                                home_dashboard_screen::render(
                                    ui,
                                    &user,
                                    &conversation_state,
                                    &billing_state,
                                    &mut self.app_machine,
                                    conversation_machine,
                                    billing_machine,
                                );
                            }
                        }
                        Destination::Live => {
                            if let Some(live_machine) = &mut self.live_machine {
                                let state = live_machine.state.clone();
                                live_screen::render(
                                    ui,
                                    &state,
                                    live_machine,
                                    &mut self.app_machine,
                                    &user,
                                );
                            }
                        }
                        Destination::History => {
                            if let Some(conversation_machine) = &mut self.conversation_machine {
                                let state = conversation_machine.state.clone();
                                conversation_screen::render(
                                    ui,
                                    &state,
                                    conversation_machine,
                                    &mut self.app_machine,
                                );
                            }
                        }
                        Destination::Billing => {
                            if let Some(billing_machine) = &mut self.billing_machine {
                                let state = billing_machine.state.clone();
                                billing_screen::render(
                                    ui,
                                    &state,
                                    billing_machine,
                                    &self.configuration.web_base_url,
                                );
                            }
                        }
                        Destination::LinkDevice => {
                            if let Some(enrollment_machine) = &mut self.enrollment_machine {
                                let state = enrollment_machine.state.clone();
                                device_enrollment_screen::render(
                                    ui,
                                    &state,
                                    enrollment_machine,
                                    &mut self.app_machine,
                                );
                            }
                        }
                        Destination::Settings => {
                            if let (
                                Some(settings_machine),
                                Some(storage_machine),
                                Some(handoff_machine),
                            ) = (
                                &mut self.settings_machine,
                                &mut self.storage_machine,
                                &mut self.handoff_machine,
                            ) {
                                let state = settings_machine.state.clone();
                                let conversation_state = self
                                    .conversation_machine
                                    .as_ref()
                                    .map(|machine| machine.state.clone())
                                    .unwrap_or(
                                        crate::routes::conversations::conversation_machine::State::Loading {
                                            conversations: Vec::new(),
                                        },
                                    );
                                let storage_state = storage_machine.state.clone();
                                let handoff_state = handoff_machine.state.clone();
                                render_settings(
                                    ui,
                                    settings_machine,
                                    SettingsScreenContext {
                                        state: &state,
                                        conversation_state: &conversation_state,
                                        storage_state: &storage_state,
                                        storage_machine,
                                        handoff_state: &handoff_state,
                                        handoff_machine,
                                        update_state: &update_state,
                                        update_machine: &mut self.update_machine,
                                        web_base_url: &self.configuration.web_base_url,
                                    },
                                );
                            }
                        }
                    }
                });
            });
        } else {
            egui::CentralPanel::default().show(ui, |ui| {
                egui::ScrollArea::vertical().show(ui, |ui| {
                    ui.set_max_width(760.0);
                    ui.vertical_centered(|ui| {
                        ui.add_space(40.0);
                        ui.label(RichText::new("Agent Please").size(34.0).strong());
                        ui.label("Your local-first personal agent");
                        ui.add_space(24.0);
                    });
                    let surface = ui.visuals().window_fill;
                    let border = ui.visuals().widgets.noninteractive.bg_stroke.color;
                    let text = ui.visuals().text_color();
                    let muted = ui.visuals().weak_text_color();
                    auth_screen(
                        ui,
                        &auth_state,
                        &mut self.auth_machine,
                        surface,
                        border,
                        text,
                        muted,
                    );
                });
            });
        }
    }
}
