use eframe::egui::{self, RichText};

use super::live_machine::{LiveContext, LiveMachine, State, VisualState, continuation_context};
use crate::routes::app::app_machine::{AppMachine, Destination, Event as AppEvent};
use crate::routes::auth::auth_machine::AuthUser;

pub fn render(
    ui: &mut egui::Ui,
    state: &State,
    machine: &mut LiveMachine,
    app_machine: &mut AppMachine,
    user: &AuthUser,
) {
    match state {
        State::Idle => {
            ui.label(RichText::new("Live conversation").size(26.0).strong());
            ui.label("Speak with Agent P in a full-duplex conversation, with live visual context.");
            ui.add_space(12.0);
            if ui
                .add_sized([220.0, 44.0], egui::Button::new("Start live conversation"))
                .clicked()
            {
                machine.send(super::live_machine::Event::StartRequested {
                    user_id: user.id.clone(),
                    context: None,
                });
            }
        }
        State::RequestingPermission { .. } => {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Requesting microphone access…");
            });
        }
        State::CreatingSession { .. } => {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Creating your live session…");
            });
        }
        State::Connecting { .. } => {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Connecting to Agent P…");
            });
        }
        State::Listening { context }
        | State::Thinking { context }
        | State::Speaking { context } => {
            live_controls(ui, state, context, machine);
        }
        State::Ended { context, reason } => {
            ui.label(RichText::new("Conversation ended").size(26.0).strong());
            if let Some(reason) = reason {
                ui.label(reason);
            }
            transcript(ui, context);
            ui.add_space(12.0);
            ui.horizontal(|ui| {
                if ui.button("Again").clicked() {
                    machine.send(super::live_machine::Event::StartRequested {
                        user_id: context.user_id.clone(),
                        context: Some(continuation_context(context)),
                    });
                }
                if ui.button("Close").clicked() {
                    app_machine.send(AppEvent::DestinationSelected(Destination::Home));
                }
            });
        }
        State::Failed {
            context,
            message,
            retryable,
        } => {
            ui.colored_label(ui.visuals().error_fg_color, message);
            if let Some(context) = context {
                transcript(ui, context);
            }
            ui.add_space(12.0);
            ui.horizontal(|ui| {
                if *retryable && ui.button("Try Again").clicked() {
                    machine.send(super::live_machine::Event::StartRequested {
                        user_id: user.id.clone(),
                        context: context.as_ref().map(continuation_context),
                    });
                }
                if ui.button("Close").clicked() {
                    app_machine.send(AppEvent::DestinationSelected(Destination::Home));
                }
            });
        }
    }
}

fn live_controls(
    ui: &mut egui::Ui,
    state: &State,
    context: &LiveContext,
    machine: &mut LiveMachine,
) {
    ui.horizontal(|ui| {
        ui.label(
            RichText::new(match state {
                State::Listening { .. } => "Listening",
                State::Thinking { .. } => "Thinking…",
                State::Speaking { .. } => "Speaking",
                _ => "Live",
            })
            .size(26.0)
            .strong(),
        );
        if context.muted {
            ui.colored_label(ui.visuals().warn_fg_color, "Muted");
        }
    });
    ui.add_space(8.0);
    if let Some(confirmation) = &context.computer_use_confirmation {
        ui.label(format!(
            "Allow the {} action while working on: {}?",
            confirmation.risk, confirmation.goal
        ));
        ui.horizontal(|ui| {
            if ui.button("Allow").clicked() {
                machine.send(
                    super::live_machine::Event::ComputerUseConfirmationResolved {
                        run_id: context.run_id.clone(),
                        confirmation_id: confirmation.id.clone(),
                        approved: true,
                    },
                );
            }
            if ui.button("Deny").clicked() {
                machine.send(
                    super::live_machine::Event::ComputerUseConfirmationResolved {
                        run_id: context.run_id.clone(),
                        confirmation_id: confirmation.id.clone(),
                        approved: false,
                    },
                );
            }
        });
    }
    transcript(ui, context);
    ui.add_space(12.0);
    ui.separator();
    ui.add_space(8.0);
    ui.horizontal_wrapped(|ui| {
        if ui
            .button(if context.muted { "Unmute" } else { "Mute" })
            .clicked()
        {
            machine.send(super::live_machine::Event::MuteToggled);
        }
        let camera_active = matches!(
            context.visual,
            VisualState::Active(super::live_machine::VisualKind::Camera)
        );
        if ui
            .button(if camera_active {
                "Stop camera"
            } else {
                "Camera"
            })
            .clicked()
        {
            if camera_active {
                machine.send(super::live_machine::Event::VisualStopRequested);
            } else {
                machine.send(super::live_machine::Event::VisualStartRequested(
                    super::live_machine::VisualKind::Camera,
                ));
            }
        }
        let screen_active = matches!(
            context.visual,
            VisualState::Active(super::live_machine::VisualKind::Screen)
        );
        if ui
            .button(if screen_active {
                "Stop sharing"
            } else {
                "Share screen"
            })
            .clicked()
        {
            if screen_active {
                machine.send(super::live_machine::Event::VisualStopRequested);
            } else {
                machine.send(super::live_machine::Event::VisualStartRequested(
                    super::live_machine::VisualKind::Screen,
                ));
            }
        }
        if ui
            .add(egui::Button::new(
                RichText::new("End").color(ui.visuals().error_fg_color),
            ))
            .clicked()
        {
            machine.send(super::live_machine::Event::EndRequested);
        }
    });
    match &context.visual {
        VisualState::Starting(kind) => {
            ui.label(format!("Starting {}…", kind.label()));
        }
        VisualState::Failed { message, .. } => {
            ui.colored_label(ui.visuals().error_fg_color, message);
        }
        _ => {}
    }
}

fn transcript(ui: &mut egui::Ui, context: &LiveContext) {
    egui::ScrollArea::vertical()
        .max_height(420.0)
        .show(ui, |ui| {
            if context.transcript.is_empty() {
                ui.label("Your transcript will appear here as you talk.");
            }
            for message in &context.transcript {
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
}
