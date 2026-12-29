use eframe::egui::{self, RichText, Stroke};

use crate::routes::app::app_machine::{AppMachine, Destination, Event as AppEvent};
use crate::routes::auth::auth_machine::AuthUser;
use crate::routes::billing::billing_machine::{Event as BillingEvent, State as BillingState};
use crate::routes::conversations::conversation_machine::{
    Event as ConversationEvent, State as ConversationState,
};

pub fn render(
    ui: &mut egui::Ui,
    user: &AuthUser,
    conversation_state: &ConversationState,
    billing_state: &BillingState,
    app_machine: &mut AppMachine,
    conversation_machine: &mut crate::routes::conversations::conversation_machine::ConversationHistoryMachine,
    billing_machine: &mut crate::routes::billing::billing_machine::BillingMachine,
) {
    ui.label(
        RichText::new(format!("Welcome, {}", user.display_name))
            .size(30.0)
            .strong(),
    );
    ui.label("Start a conversation or pick up where you left off.");
    ui.add_space(18.0);

    egui::Frame::group(ui.style()).show(ui, |ui| {
        ui.set_width(ui.available_width());
        ui.horizontal(|ui| {
            ui.vertical(|ui| {
                ui.label(RichText::new("Available balance").strong());
                match billing_state {
                    BillingState::Ready { data } => {
                        ui.label(
                            RichText::new(format!("{} credits", data.wallet.available_credits))
                                .size(26.0)
                                .strong(),
                        );
                    }
                    BillingState::Failed { message, .. } => {
                        ui.colored_label(ui.visuals().error_fg_color, message);
                    }
                    _ => {
                        ui.spinner();
                    }
                }
            });
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
                if ui.button("Billing").clicked() {
                    app_machine.send(AppEvent::DestinationSelected(Destination::Billing));
                }
                if ui.button("Refresh").clicked() {
                    billing_machine.send(BillingEvent::RefreshRequested);
                }
            });
        });
    });

    ui.add_space(16.0);
    ui.horizontal(|ui| {
        if ui
            .add_sized([220.0, 44.0], egui::Button::new("Start live conversation"))
            .clicked()
        {
            app_machine.send(AppEvent::DestinationSelected(Destination::Live));
        }
        if ui
            .add_sized([180.0, 44.0], egui::Button::new("Conversation history"))
            .clicked()
        {
            app_machine.send(AppEvent::DestinationSelected(Destination::History));
        }
    });

    ui.add_space(24.0);
    ui.label(RichText::new("Recent conversations").size(20.0).strong());
    ui.add_space(8.0);
    match conversation_state {
        ConversationState::Loading { .. } => {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Loading conversations…");
            });
        }
        ConversationState::Failed { message, .. } => {
            ui.colored_label(ui.visuals().error_fg_color, message);
            if ui.button("Try Again").clicked() {
                conversation_machine.send(ConversationEvent::Started);
            }
        }
        ConversationState::Ready { conversations, .. } => {
            if conversations.is_empty() {
                ui.label("Your conversations will appear here after your first live session.");
            } else {
                for conversation in conversations.iter().take(4) {
                    let response = egui::Frame::group(ui.style())
                        .stroke(Stroke::new(
                            1.0,
                            ui.visuals().widgets.noninteractive.bg_stroke.color,
                        ))
                        .show(ui, |ui| {
                            ui.set_width(ui.available_width());
                            if ui
                                .add(
                                    egui::Label::new(RichText::new(&conversation.title).strong())
                                        .sense(egui::Sense::click()),
                                )
                                .clicked()
                            {
                                conversation_machine.send(
                                    ConversationEvent::ConversationRequested(
                                        conversation.id.clone(),
                                    ),
                                );
                                app_machine
                                    .send(AppEvent::DestinationSelected(Destination::History));
                            }
                            ui.label(format!("{} messages", conversation.message_count));
                        })
                        .response;
                    if response.clicked() {
                        conversation_machine.send(ConversationEvent::ConversationRequested(
                            conversation.id.clone(),
                        ));
                        app_machine.send(AppEvent::DestinationSelected(Destination::History));
                    }
                    ui.add_space(6.0);
                }
            }
        }
        ConversationState::LoadingConversation { .. }
        | ConversationState::ConfirmingDelete { .. }
        | ConversationState::Deleting { .. } => {}
    }
}
