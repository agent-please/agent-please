use chrono::DateTime;
use eframe::egui::{self, RichText};

use super::conversation_machine::{ConversationHistoryMachine, Event, State};
use crate::routes::app::app_machine::{AppMachine, Destination, Event as AppEvent};

pub fn render(
    ui: &mut egui::Ui,
    state: &State,
    machine: &mut ConversationHistoryMachine,
    app_machine: &mut AppMachine,
) {
    match state {
        State::Loading { .. } => {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Loading conversations…");
            });
        }
        State::Failed { message, .. } => {
            ui.colored_label(ui.visuals().error_fg_color, message);
            if ui.button("Try Again").clicked() {
                machine.send(Event::Started);
            }
        }
        State::LoadingConversation { .. } => {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Opening conversation…");
            });
        }
        State::Deleting { .. } => {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Deleting conversation…");
            });
        }
        State::ConfirmingDelete { .. } => {
            egui::Window::new("Delete this conversation?")
                .collapsible(false)
                .resizable(false)
                .anchor(egui::Align2::CENTER_CENTER, [0.0, 0.0])
                .show(ui.ctx(), |ui| {
                    ui.label("This removes the transcript from this device.");
                    ui.add_space(12.0);
                    ui.horizontal(|ui| {
                        if ui.button("Cancel").clicked() {
                            machine.send(Event::DeleteCancelled);
                        }
                        if ui
                            .add(egui::Button::new(
                                RichText::new("Delete").color(ui.visuals().error_fg_color),
                            ))
                            .clicked()
                        {
                            machine.send(Event::DeleteConfirmed);
                        }
                    });
                });
        }
        State::Ready {
            conversations,
            selected,
            error_message,
        } => {
            if let Some(message) = error_message {
                ui.colored_label(ui.visuals().error_fg_color, message);
                ui.add_space(8.0);
            }
            if let Some(conversation) = selected {
                ui.horizontal(|ui| {
                    if ui.button("Back to history").clicked() {
                        machine.send(Event::BackRequested);
                    }
                    if ui.button("Continue").clicked() {
                        app_machine.send(AppEvent::DestinationSelected(Destination::Live));
                    }
                    if ui
                        .add(egui::Button::new(
                            RichText::new("Delete").color(ui.visuals().error_fg_color),
                        ))
                        .clicked()
                    {
                        machine.send(Event::DeleteRequested(conversation.id.clone()));
                    }
                });
                ui.add_space(12.0);
                ui.label(RichText::new(&conversation.title).size(26.0).strong());
                ui.label(format!(
                    "{} · {} messages",
                    DateTime::from_timestamp_millis(conversation.updated_at)
                        .map(|date| date.format("%Y-%m-%d %H:%M").to_string())
                        .unwrap_or_default(),
                    conversation.messages.len()
                ));
                ui.add_space(12.0);
                egui::ScrollArea::vertical().show(ui, |ui| {
                    for message in &conversation.messages {
                        let speaker = match message.role.as_str() {
                            "user" => "You",
                            "assistant" => "Agent P",
                            "tool" => "Tool",
                            _ => "System",
                        };
                        egui::Frame::group(ui.style()).show(ui, |ui| {
                            ui.set_width(ui.available_width());
                            ui.label(RichText::new(speaker).strong());
                            ui.label(&message.text);
                        });
                        ui.add_space(6.0);
                    }
                });
            } else {
                ui.label(RichText::new("Conversations").size(26.0).strong());
                ui.label("Pick up where you left off, or revisit an earlier conversation.");
                ui.add_space(12.0);
                if conversations.is_empty() {
                    ui.label(
                        "No conversations yet. Start a live conversation and it will appear here.",
                    );
                    if ui.button("Start a conversation").clicked() {
                        app_machine.send(AppEvent::DestinationSelected(Destination::Live));
                    }
                } else {
                    egui::ScrollArea::vertical().show(ui, |ui| {
                        for conversation in conversations {
                            egui::Frame::group(ui.style()).show(ui, |ui| {
                                ui.set_width(ui.available_width());
                                ui.horizontal(|ui| {
                                    ui.vertical(|ui| {
                                        if ui
                                            .add(
                                                egui::Label::new(
                                                    RichText::new(&conversation.title).strong(),
                                                )
                                                .sense(egui::Sense::click()),
                                            )
                                            .clicked()
                                        {
                                            machine.send(Event::ConversationRequested(
                                                conversation.id.clone(),
                                            ));
                                        }
                                        ui.label(format!(
                                            "{} · {} messages",
                                            DateTime::from_timestamp_millis(
                                                conversation.updated_at
                                            )
                                            .map(|date| date.format("%Y-%m-%d %H:%M").to_string())
                                            .unwrap_or_default(),
                                            conversation.message_count
                                        ));
                                    });
                                    ui.with_layout(
                                        egui::Layout::right_to_left(egui::Align::Center),
                                        |ui| {
                                            if ui.button("Delete").clicked() {
                                                machine.send(Event::DeleteRequested(
                                                    conversation.id.clone(),
                                                ));
                                            }
                                        },
                                    );
                                });
                            });
                            ui.add_space(6.0);
                        }
                    });
                }
            }
        }
    }
}
