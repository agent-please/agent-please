use eframe::egui::{self, RichText};

use super::account_settings_machine::{
    AccountSettingsMachine, DeleteState, Event, SaveState, State,
};
use super::storage_machine::{
    HandoffEvent, HandoffMachine, HandoffState, State as StorageState, StorageMachine,
};
use crate::routes::conversations::conversation_machine::State as ConversationState;
use crate::shared::updates::update_machine::{State as UpdateState, UpdateMachine};

pub struct SettingsScreenContext<'a> {
    pub state: &'a State,
    pub conversation_state: &'a ConversationState,
    pub storage_state: &'a StorageState,
    pub storage_machine: &'a mut StorageMachine,
    pub handoff_state: &'a HandoffState,
    pub handoff_machine: &'a mut HandoffMachine,
    pub update_state: &'a UpdateState,
    pub update_machine: &'a mut UpdateMachine,
    pub web_base_url: &'a str,
}

pub fn render(
    ui: &mut egui::Ui,
    machine: &mut AccountSettingsMachine,
    context: SettingsScreenContext<'_>,
) {
    let SettingsScreenContext {
        state,
        conversation_state,
        storage_state,
        storage_machine,
        handoff_state,
        handoff_machine,
        update_state,
        update_machine,
        web_base_url,
    } = context;
    let State::Editing {
        user,
        draft_name,
        save,
        delete,
    } = state
    else {
        return;
    };

    ui.label(RichText::new("Settings").size(26.0).strong());
    ui.add_space(12.0);

    ui.label(RichText::new("Account").size(20.0).strong());
    egui::Frame::group(ui.style()).show(ui, |ui| {
        ui.set_width(ui.available_width());
        ui.label(format!("Account ID: {}", user.id));
        ui.add_space(8.0);
        let mut edited_name = draft_name.clone();
        let response = ui.add_enabled(
            !matches!(save, SaveState::Saving) && !matches!(delete, DeleteState::Deleting),
            egui::TextEdit::singleline(&mut edited_name)
                .desired_width(f32::INFINITY)
                .hint_text("Account name"),
        );
        if response.changed() {
            machine.send(Event::NameChanged(edited_name));
        }
        ui.label("This name is shared with your passkey provider and shown on your account.");
        ui.add_space(8.0);
        ui.horizontal(|ui| {
            if ui
                .add_enabled(
                    !matches!(save, SaveState::Saving)
                        && !draft_name.trim().is_empty()
                        && draft_name != &user.name,
                    egui::Button::new("Save account details"),
                )
                .clicked()
            {
                machine.send(Event::SaveRequested);
            }
            if matches!(save, SaveState::Saving) {
                ui.spinner();
                ui.label("Saving…");
            }
        });
        if let SaveState::Failed(message) = save {
            ui.colored_label(ui.visuals().error_fg_color, message);
        }
    });

    ui.add_space(16.0);
    ui.label(RichText::new("Conversations and files").size(20.0).strong());
    egui::Frame::group(ui.style()).show(ui, |ui| {
        ui.set_width(ui.available_width());
        match storage_state {
            StorageState::Loading => {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label("Reading storage settings…");
                });
            }
            StorageState::Managed { message } => {
                ui.label("Conversations are stored in Agent Please's managed local storage.");
                ui.label(format!(
                    "Location: {}",
                    crate::routes::home::home_machine::default_data_directory().display()
                ));
                if ui.button("Choose working folder").clicked() {
                    storage_machine.send(
                        crate::routes::settings::storage_machine::Event::ChooseFolderRequested,
                    );
                }
                if let Some(message) = message {
                    ui.label(message);
                }
            }
            StorageState::ChoosingFolder { .. } => {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label("Choose a working folder…");
                });
            }
            StorageState::Migrating { .. } => {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label("Moving conversations…");
                });
            }
            StorageState::WorkingDirectory { path, message } => {
                ui.label("Conversations are stored in your working folder.");
                ui.label(format!("Location: {}", path.display()));
                ui.horizontal(|ui| {
                    if ui.button("Change working folder").clicked() {
                        storage_machine.send(
                            crate::routes::settings::storage_machine::Event::ChooseFolderRequested,
                        );
                    }
                    if ui.button("Move to managed storage").clicked() {
                        storage_machine.send(
                            crate::routes::settings::storage_machine::Event::UseManagedRequested,
                        );
                    }
                });
                if let Some(message) = message {
                    ui.label(message);
                }
            }
            StorageState::ConfirmingManaged { .. } => {
                ui.label("Move back to Agent Please's managed storage?");
                ui.horizontal_wrapped(|ui| {
                    if ui.button("Move and switch").clicked() {
                        storage_machine.send(
                            crate::routes::settings::storage_machine::Event::ManagedConfirmed {
                                import_existing: true,
                            },
                        );
                    }
                    if ui.button("Switch without importing").clicked() {
                        storage_machine.send(
                            crate::routes::settings::storage_machine::Event::ManagedConfirmed {
                                import_existing: false,
                            },
                        );
                    }
                    if ui.button("Cancel").clicked() {
                        storage_machine.send(
                            crate::routes::settings::storage_machine::Event::ManagedCancelled,
                        );
                    }
                });
            }
            StorageState::Failed { message, .. } => {
                ui.colored_label(ui.visuals().error_fg_color, message);
                if ui.button("Try Again").clicked() {
                    storage_machine.send(crate::routes::settings::storage_machine::Event::Appeared);
                }
            }
        }
        if let ConversationState::Ready { conversations, .. } = conversation_state {
            ui.label(format!(
                "{} conversation{} on this device",
                conversations.len(),
                if conversations.len() == 1 { "" } else { "s" }
            ));
        }
        ui.add_space(8.0);
        ui.separator();
        ui.add_space(8.0);
        match handoff_state {
            HandoffState::Idle => {
                ui.horizontal_wrapped(|ui| {
                    if ui.button("Export conversations").clicked() {
                        handoff_machine.send(HandoffEvent::ExportRequested);
                    }
                    if ui.button("Import conversations").clicked() {
                        handoff_machine.send(HandoffEvent::ImportRequested);
                    }
                });
            }
            HandoffState::Exporting => {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label("Preparing the handoff file…");
                });
            }
            HandoffState::Exported { .. } => {
                ui.label("Your handoff file is ready.");
                ui.horizontal(|ui| {
                    if ui.button("Save to file").clicked() {
                        handoff_machine.send(HandoffEvent::SaveRequested);
                    }
                    if ui.button("Dismiss").clicked() {
                        handoff_machine.send(HandoffEvent::Dismissed);
                    }
                });
            }
            HandoffState::Saving => {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label("Saving the handoff file…");
                });
            }
            HandoffState::Saved { path } => {
                ui.label(format!("Saved to {path}"));
                if ui.button("Done").clicked() {
                    handoff_machine.send(HandoffEvent::Dismissed);
                }
            }
            HandoffState::Importing => {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label("Importing conversations…");
                });
            }
            HandoffState::Imported { count } => {
                ui.label(format!(
                    "Imported {count} conversation{}.",
                    if *count == 1 { "" } else { "s" }
                ));
                if ui.button("Done").clicked() {
                    handoff_machine.send(HandoffEvent::Dismissed);
                }
            }
            HandoffState::Failed { message } => {
                ui.colored_label(ui.visuals().error_fg_color, message);
                if ui.button("Try Again").clicked() {
                    handoff_machine.send(HandoffEvent::Dismissed);
                }
            }
        }
    });

    ui.add_space(16.0);
    ui.label(RichText::new("Devices and session").size(20.0).strong());
    egui::Frame::group(ui.style()).show(ui, |ui| {
        ui.set_width(ui.available_width());
        ui.label(format!(
            "Signed in as {} ({})",
            user.display_name, user.name
        ));
        ui.label("Sign out from the account menu in the sidebar.");
    });

    ui.add_space(16.0);
    ui.label(RichText::new("Support and legal").size(20.0).strong());
    egui::Frame::group(ui.style()).show(ui, |ui| {
        ui.set_width(ui.available_width());
        ui.horizontal_wrapped(|ui| {
            for (label, path) in [
                ("Support", "support"),
                ("Privacy", "privacy"),
                ("Terms", "terms"),
                ("Account deletion", "account-deletion"),
            ] {
                if ui.button(label).clicked() {
                    let url = format!("{}/{path}", web_base_url.trim_end_matches('/'));
                    let _ = webbrowser::open(&url);
                }
            }
        });
    });

    ui.add_space(16.0);
    ui.label(RichText::new("Desktop updates").size(20.0).strong());
    egui::Frame::group(ui.style()).show(ui, |ui| {
        ui.set_width(ui.available_width());
        match update_state {
            UpdateState::NotConfigured { message } => {
                ui.label(message);
            }
            UpdateState::Idle => {
                ui.label(format!(
                    "Version {} is installed. Updates are downloaded only when you ask.",
                    env!("CARGO_PKG_VERSION")
                ));
                if ui.button("Check for Updates").clicked() {
                    update_machine
                        .send(crate::shared::updates::update_machine::Event::CheckRequested);
                }
            }
            UpdateState::Checking => {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label("Checking for a newer version…");
                });
            }
            UpdateState::UpToDate => {
                ui.label("Agent Please is up to date.");
                if ui.button("Check Again").clicked() {
                    update_machine
                        .send(crate::shared::updates::update_machine::Event::CheckRequested);
                }
            }
            UpdateState::Available { release } => {
                ui.label(format!("Version {} is available", release.version));
                if !release.notes.is_empty() {
                    ui.label(&release.notes);
                }
                if ui.button("Download Update").clicked() {
                    update_machine
                        .send(crate::shared::updates::update_machine::Event::DownloadRequested);
                }
            }
            UpdateState::Downloading { release } => {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label(format!("Downloading version {}…", release.version));
                });
            }
            UpdateState::Downloaded { downloaded } => {
                ui.label(format!(
                    "Version {} is ready to install",
                    downloaded.release.version
                ));
                if ui.button("Install Update").clicked() {
                    update_machine
                        .send(crate::shared::updates::update_machine::Event::InstallRequested);
                }
            }
            UpdateState::Installing { release } => {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label(format!("Opening the installer for {}…", release.version));
                });
            }
            UpdateState::InstallLaunched { release } => {
                ui.label(format!(
                    "The installer for version {} is open. Quit Agent Please to finish updating.",
                    release.version
                ));
                if ui.button("Quit and Continue").clicked() {
                    ui.ctx().send_viewport_cmd(egui::ViewportCommand::Close);
                }
            }
            UpdateState::Failed { message } => {
                ui.colored_label(ui.visuals().error_fg_color, message);
                if ui.button("Try Again").clicked() {
                    update_machine
                        .send(crate::shared::updates::update_machine::Event::CheckRequested);
                }
            }
        }
    });

    ui.add_space(16.0);
    ui.label(
        RichText::new("Danger zone")
            .size(20.0)
            .strong()
            .color(ui.visuals().error_fg_color),
    );
    egui::Frame::group(ui.style()).show(ui, |ui| {
        ui.set_width(ui.available_width());
        ui.label("Delete account");
        ui.label("Permanently deletes your account, passkeys, sessions, and server-side records.");
        match delete {
            DeleteState::Idle | DeleteState::Failed(_) => {
                if ui
                    .add(egui::Button::new(
                        RichText::new("Delete account").color(ui.visuals().error_fg_color),
                    ))
                    .clicked()
                {
                    machine.send(Event::DeleteRequested);
                }
                if let DeleteState::Failed(message) = delete {
                    ui.colored_label(ui.visuals().error_fg_color, message);
                }
            }
            DeleteState::Confirming => {
                ui.label("This cannot be undone. Are you sure?");
                ui.horizontal(|ui| {
                    if ui.button("Cancel").clicked() {
                        machine.send(Event::DeleteCancelled);
                    }
                    if ui
                        .add(egui::Button::new(
                            RichText::new("Delete my account").color(ui.visuals().error_fg_color),
                        ))
                        .clicked()
                    {
                        machine.send(Event::DeleteConfirmed);
                    }
                });
            }
            DeleteState::Deleting => {
                ui.horizontal(|ui| {
                    ui.spinner();
                    ui.label("Deleting account…");
                });
            }
        }
    });
}
