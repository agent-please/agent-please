use std::rc::Rc;

use windows_reactor::*;

use super::account_settings_machine::{DeleteState, Event, SaveState, State};
use super::storage_machine::{
    Event as StorageEvent, HandoffEvent, HandoffState, State as StorageState,
};
use crate::routes::app::app_screen::{AppScreen, Message};
use crate::routes::conversations::conversation_machine::State as ConversationState;
use crate::shared::updates::update_machine::{Event as UpdateEvent, State as UpdateState};

pub struct SettingsScreenContext<'a> {
    pub state: &'a State,
    pub conversation_state: &'a ConversationState,
    pub storage_state: &'a StorageState,
    pub handoff_state: &'a HandoffState,
    pub update_state: &'a UpdateState,
    pub web_base_url: &'a str,
    pub data_directory: &'a str,
}

pub fn render(screen: SettingsScreenContext<'_>, context: &mut ViewContext<AppScreen>) -> View {
    let SettingsScreenContext {
        state,
        conversation_state,
        storage_state,
        handoff_state,
        update_state,
        web_base_url,
        data_directory,
    } = screen;
    let State::Editing {
        user,
        draft_name,
        save,
        delete,
    } = state
    else {
        return StackPanel::new().into();
    };

    let mut children: Vec<View> = vec![
        TextBlock::new().text("Settings").font_size(26.0).into(),
        TextBlock::new().text("Account").font_size(20.0).into(),
        TextBlock::new()
            .text(format!("Account ID: {}", user.id))
            .into(),
        TextBox::new()
            .text(draft_name.clone())
            .placeholder_text("Account name")
            .is_enabled(
                !matches!(save, SaveState::Saving) && !matches!(delete, DeleteState::Deleting),
            )
            .on_text_changed(context.callback(|value: Rc<str>| {
                Message::Settings(Event::NameChanged(value.to_string()))
            }))
            .into(),
        TextBlock::new()
            .text("This name is shared with your passkey provider and shown on your account.")
            .text_wrapping(TextWrapping::Wrap)
            .into(),
        Button::new()
            .content("Save account details")
            .is_enabled(
                !matches!(save, SaveState::Saving)
                    && !draft_name.trim().is_empty()
                    && draft_name != &user.name,
            )
            .on_click(context.message(Message::Settings(Event::SaveRequested)))
            .into(),
    ];

    if matches!(save, SaveState::Saving) {
        children.push(TextBlock::new().text("Saving…").into());
    }
    if let SaveState::Failed(message) = save {
        children.push(TextBlock::new().text(message.clone()).into());
    }

    children.push(
        TextBlock::new()
            .text("Conversations and files")
            .font_size(20.0)
            .into(),
    );
    children.extend(storage_controls(storage_state, context));
    children.push(
        TextBlock::new()
            .text(format!("Managed storage location: {data_directory}"))
            .text_wrapping(TextWrapping::Wrap)
            .into(),
    );
    if let ConversationState::Ready { conversations, .. } = conversation_state {
        children.push(
            TextBlock::new()
                .text(format!(
                    "{} conversation{} on this device",
                    conversations.len(),
                    if conversations.len() == 1 { "" } else { "s" }
                ))
                .into(),
        );
    }
    children.extend(handoff_controls(handoff_state, context));

    children.push(
        TextBlock::new()
            .text("Devices and session")
            .font_size(20.0)
            .into(),
    );
    children.push(
        TextBlock::new()
            .text(format!(
                "Signed in as {} ({})",
                user.display_name, user.name
            ))
            .into(),
    );

    children.push(
        TextBlock::new()
            .text("Support and legal")
            .font_size(20.0)
            .into(),
    );
    for (label, path) in [
        ("Support", "support"),
        ("Privacy", "privacy"),
        ("Terms", "terms"),
        ("Account deletion", "account-deletion"),
    ] {
        children.push(
            Button::new()
                .content(label)
                .on_click(context.message(Message::OpenUrl(format!(
                    "{}/{path}",
                    web_base_url.trim_end_matches('/')
                ))))
                .into(),
        );
    }

    children.push(
        TextBlock::new()
            .text("Desktop updates")
            .font_size(20.0)
            .into(),
    );
    match update_state {
        UpdateState::NotConfigured { message } => {
            children.push(TextBlock::new().text(message.clone()).into());
        }
        UpdateState::Idle => {
            children.push(
                TextBlock::new()
                    .text(format!(
                        "Version {} is installed. Updates are downloaded only when you ask.",
                        env!("CARGO_PKG_VERSION")
                    ))
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Check for Updates")
                    .on_click(context.message(Message::Update(UpdateEvent::CheckRequested)))
                    .into(),
            );
        }
        UpdateState::Checking => {
            children.push(
                TextBlock::new()
                    .text("Checking for a newer version…")
                    .into(),
            );
        }
        UpdateState::UpToDate => {
            children.push(TextBlock::new().text("Agent Please is up to date.").into());
            children.push(
                Button::new()
                    .content("Check Again")
                    .on_click(context.message(Message::Update(UpdateEvent::CheckRequested)))
                    .into(),
            );
        }
        UpdateState::Available { release } => {
            children.push(
                TextBlock::new()
                    .text(format!("Version {} is available", release.version))
                    .into(),
            );
            if !release.notes.is_empty() {
                children.push(TextBlock::new().text(release.notes.clone()).into());
            }
            children.push(
                Button::new()
                    .content("Download Update")
                    .on_click(context.message(Message::Update(UpdateEvent::DownloadRequested)))
                    .into(),
            );
        }
        UpdateState::Downloading { release } => {
            children.push(
                TextBlock::new()
                    .text(format!("Downloading version {}…", release.version))
                    .into(),
            );
        }
        UpdateState::Downloaded { downloaded } => {
            children.push(
                TextBlock::new()
                    .text(format!(
                        "Version {} is ready to install",
                        downloaded.release.version
                    ))
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Install Update")
                    .on_click(context.message(Message::Update(UpdateEvent::InstallRequested)))
                    .into(),
            );
        }
        UpdateState::Installing { release } => {
            children.push(
                TextBlock::new()
                    .text(format!("Opening the installer for {}…", release.version))
                    .into(),
            );
        }
        UpdateState::InstallLaunched { release } => {
            children.push(
                TextBlock::new()
                    .text(format!(
                        "The installer for version {} is open. Quit Agent Please to finish updating.",
                        release.version
                    ))
                    .into(),
            );
        }
        UpdateState::Failed { message } => {
            children.push(TextBlock::new().text(message.clone()).into());
            children.push(
                Button::new()
                    .content("Try Again")
                    .on_click(context.message(Message::Update(UpdateEvent::CheckRequested)))
                    .into(),
            );
        }
    }

    children.push(TextBlock::new().text("Danger zone").font_size(20.0).into());
    children.push(
        TextBlock::new()
            .text("Delete account")
            .font_size(18.0)
            .into(),
    );
    children.push(
        TextBlock::new()
            .text("Permanently deletes your account, passkeys, sessions, and server-side records.")
            .text_wrapping(TextWrapping::Wrap)
            .into(),
    );
    match delete {
        DeleteState::Idle | DeleteState::Failed(_) => {
            children.push(
                Button::new()
                    .content("Delete account")
                    .on_click(context.message(Message::Settings(Event::DeleteRequested)))
                    .into(),
            );
            if let DeleteState::Failed(message) = delete {
                children.push(TextBlock::new().text(message.clone()).into());
            }
        }
        DeleteState::Confirming => {
            children.push(
                TextBlock::new()
                    .text("This cannot be undone. Are you sure?")
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Cancel")
                    .on_click(context.message(Message::Settings(Event::DeleteCancelled)))
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Delete my account")
                    .on_click(context.message(Message::Settings(Event::DeleteConfirmed)))
                    .into(),
            );
        }
        DeleteState::Deleting => {
            children.push(TextBlock::new().text("Deleting account…").into());
        }
    }

    StackPanel::new().spacing(12.0).children(children).into()
}

fn storage_controls(state: &StorageState, context: &mut ViewContext<AppScreen>) -> Vec<View> {
    let mut children: Vec<View> = Vec::new();
    match state {
        StorageState::Loading => {
            children.push(TextBlock::new().text("Reading storage settings…").into());
        }
        StorageState::Managed { message } => {
            children.push(
                TextBlock::new()
                    .text("Conversations are stored in Agent Please's managed local storage.")
                    .text_wrapping(TextWrapping::Wrap)
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Choose working folder")
                    .on_click(
                        context.message(Message::Storage(StorageEvent::ChooseFolderRequested)),
                    )
                    .into(),
            );
            if let Some(message) = message {
                children.push(TextBlock::new().text(message.clone()).into());
            }
        }
        StorageState::ChoosingFolder { .. } => {
            children.push(TextBlock::new().text("Choose a working folder…").into());
        }
        StorageState::Migrating { .. } => {
            children.push(TextBlock::new().text("Moving conversations…").into());
        }
        StorageState::WorkingDirectory { path, message } => {
            children.push(
                TextBlock::new()
                    .text("Conversations are stored in your working folder.")
                    .into(),
            );
            children.push(
                TextBlock::new()
                    .text(format!("Location: {}", path.display()))
                    .text_wrapping(TextWrapping::Wrap)
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Change working folder")
                    .on_click(
                        context.message(Message::Storage(StorageEvent::ChooseFolderRequested)),
                    )
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Move to managed storage")
                    .on_click(context.message(Message::Storage(StorageEvent::UseManagedRequested)))
                    .into(),
            );
            if let Some(message) = message {
                children.push(TextBlock::new().text(message.clone()).into());
            }
        }
        StorageState::ConfirmingManaged { .. } => {
            children.push(
                TextBlock::new()
                    .text("Move back to Agent Please's managed storage?")
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Move and switch")
                    .on_click(
                        context.message(Message::Storage(StorageEvent::ManagedConfirmed {
                            import_existing: true,
                        })),
                    )
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Switch without importing")
                    .on_click(
                        context.message(Message::Storage(StorageEvent::ManagedConfirmed {
                            import_existing: false,
                        })),
                    )
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Cancel")
                    .on_click(context.message(Message::Storage(StorageEvent::ManagedCancelled)))
                    .into(),
            );
        }
        StorageState::Failed { message, .. } => {
            children.push(TextBlock::new().text(message.clone()).into());
            children.push(
                Button::new()
                    .content("Try Again")
                    .on_click(context.message(Message::Storage(StorageEvent::Appeared)))
                    .into(),
            );
        }
    }
    children
}

fn handoff_controls(state: &HandoffState, context: &mut ViewContext<AppScreen>) -> Vec<View> {
    let mut children: Vec<View> = Vec::new();
    match state {
        HandoffState::Idle => {
            children.push(
                Button::new()
                    .content("Export conversations")
                    .on_click(context.message(Message::Handoff(HandoffEvent::ExportRequested)))
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Import conversations")
                    .on_click(context.message(Message::Handoff(HandoffEvent::ImportRequested)))
                    .into(),
            );
        }
        HandoffState::Exporting => {
            children.push(TextBlock::new().text("Preparing the handoff file…").into());
        }
        HandoffState::Exported { .. } => {
            children.push(TextBlock::new().text("Your handoff file is ready.").into());
            children.push(
                Button::new()
                    .content("Save to file")
                    .on_click(context.message(Message::Handoff(HandoffEvent::SaveRequested)))
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Dismiss")
                    .on_click(context.message(Message::Handoff(HandoffEvent::Dismissed)))
                    .into(),
            );
        }
        HandoffState::Saving => {
            children.push(TextBlock::new().text("Saving the handoff file…").into());
        }
        HandoffState::Saved { path } => {
            children.push(TextBlock::new().text(format!("Saved to {path}")).into());
            children.push(
                Button::new()
                    .content("Done")
                    .on_click(context.message(Message::Handoff(HandoffEvent::Dismissed)))
                    .into(),
            );
        }
        HandoffState::Importing => {
            children.push(TextBlock::new().text("Importing conversations…").into());
        }
        HandoffState::Imported { count } => {
            children.push(
                TextBlock::new()
                    .text(format!(
                        "Imported {count} conversation{}.",
                        if *count == 1 { "" } else { "s" }
                    ))
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Done")
                    .on_click(context.message(Message::Handoff(HandoffEvent::Dismissed)))
                    .into(),
            );
        }
        HandoffState::Failed { message } => {
            children.push(TextBlock::new().text(message.clone()).into());
            children.push(
                Button::new()
                    .content("Try Again")
                    .on_click(context.message(Message::Handoff(HandoffEvent::Dismissed)))
                    .into(),
            );
        }
    }
    children
}
