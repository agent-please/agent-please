use windows_reactor::*;

use super::live_machine::{Event, LiveContext, State, VisualState, continuation_context};
use crate::routes::app::app_machine::{Destination, Event as AppEvent};
use crate::routes::app::app_screen::{AppScreen, Message};
use crate::routes::auth::auth_machine::AuthUser;

pub fn render(state: &State, user: &AuthUser, context: &mut ViewContext<AppScreen>) -> View {
    let mut children: Vec<View> = Vec::new();
    match state {
        State::Idle => {
            children.push(
                TextBlock::new()
                    .text("Live conversation")
                    .font_size(26.0)
                    .into(),
            );
            children.push(
                TextBlock::new()
                    .text("Speak with Agent P in a full-duplex conversation, with live visual context.")
                    .text_wrapping(TextWrapping::Wrap)
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Start live conversation")
                    .on_click(context.message(Message::Live(Event::StartRequested {
                        user_id: user.id.clone(),
                        context: None,
                    })))
                    .into(),
            );
        }
        State::RequestingPermission { .. } => {
            children.push(
                TextBlock::new()
                    .text("Requesting microphone access…")
                    .into(),
            );
        }
        State::CreatingSession { .. } => {
            children.push(TextBlock::new().text("Creating your live session…").into());
        }
        State::Connecting { .. } => {
            children.push(TextBlock::new().text("Connecting to Agent P…").into());
        }
        State::Listening { context: live }
        | State::Thinking { context: live }
        | State::Speaking { context: live } => {
            children.push(
                TextBlock::new()
                    .text(match state {
                        State::Listening { .. } => "Listening",
                        State::Thinking { .. } => "Thinking…",
                        State::Speaking { .. } => "Speaking",
                        _ => "Live",
                    })
                    .font_size(26.0)
                    .into(),
            );
            if live.muted {
                children.push(TextBlock::new().text("Muted").into());
            }
            if let Some(confirmation) = &live.computer_use_confirmation {
                children.push(
                    TextBlock::new()
                        .text(format!(
                            "Allow the {} action while working on: {}?",
                            confirmation.risk, confirmation.goal
                        ))
                        .text_wrapping(TextWrapping::Wrap)
                        .into(),
                );
                children.push(
                    Button::new()
                        .content("Allow")
                        .on_click(context.message(Message::Live(
                            Event::ComputerUseConfirmationResolved {
                                run_id: live.run_id.clone(),
                                confirmation_id: confirmation.id.clone(),
                                approved: true,
                            },
                        )))
                        .into(),
                );
                children.push(
                    Button::new()
                        .content("Deny")
                        .on_click(context.message(Message::Live(
                            Event::ComputerUseConfirmationResolved {
                                run_id: live.run_id.clone(),
                                confirmation_id: confirmation.id.clone(),
                                approved: false,
                            },
                        )))
                        .into(),
                );
            }
            children.extend(transcript(live));
            children.push(
                Button::new()
                    .content(if live.muted { "Unmute" } else { "Mute" })
                    .on_click(context.message(Message::Live(Event::MuteToggled)))
                    .into(),
            );
            let camera_active = matches!(
                live.visual,
                VisualState::Active(super::live_machine::VisualKind::Camera)
            );
            children.push(
                Button::new()
                    .content(if camera_active {
                        "Stop camera"
                    } else {
                        "Camera"
                    })
                    .on_click(context.message(Message::Live(if camera_active {
                        Event::VisualStopRequested
                    } else {
                        Event::VisualStartRequested(super::live_machine::VisualKind::Camera)
                    })))
                    .into(),
            );
            let screen_active = matches!(
                live.visual,
                VisualState::Active(super::live_machine::VisualKind::Screen)
            );
            children.push(
                Button::new()
                    .content(if screen_active {
                        "Stop sharing"
                    } else {
                        "Share screen"
                    })
                    .on_click(context.message(Message::Live(if screen_active {
                        Event::VisualStopRequested
                    } else {
                        Event::VisualStartRequested(super::live_machine::VisualKind::Screen)
                    })))
                    .into(),
            );
            if let VisualState::Starting(kind) = live.visual {
                children.push(
                    TextBlock::new()
                        .text(format!("Starting {}…", kind.label()))
                        .into(),
                );
            }
            if let VisualState::Failed { message, .. } = &live.visual {
                children.push(TextBlock::new().text(message.clone()).into());
            }
            children.push(
                Button::new()
                    .content("End")
                    .on_click(context.message(Message::Live(Event::EndRequested)))
                    .into(),
            );
        }
        State::Ended {
            context: live,
            reason,
        } => {
            children.push(
                TextBlock::new()
                    .text("Conversation ended")
                    .font_size(26.0)
                    .into(),
            );
            if let Some(reason) = reason {
                children.push(TextBlock::new().text(reason.clone()).into());
            }
            children.extend(transcript(live));
            children.push(
                Button::new()
                    .content("Again")
                    .on_click(context.message(Message::Live(Event::StartRequested {
                        user_id: live.user_id.clone(),
                        context: Some(continuation_context(live)),
                    })))
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Close")
                    .on_click(context.message(Message::App(AppEvent::DestinationSelected(
                        Destination::Home,
                    ))))
                    .into(),
            );
        }
        State::Failed {
            context: live,
            message,
            retryable,
        } => {
            children.push(TextBlock::new().text(message.clone()).into());
            if let Some(live) = live {
                children.extend(transcript(live));
            }
            if *retryable {
                children.push(
                    Button::new()
                        .content("Try Again")
                        .on_click(context.message(Message::Live(Event::StartRequested {
                            user_id: user.id.clone(),
                            context: live.as_ref().map(continuation_context),
                        })))
                        .into(),
                );
            }
            children.push(
                Button::new()
                    .content("Close")
                    .on_click(context.message(Message::App(AppEvent::DestinationSelected(
                        Destination::Home,
                    ))))
                    .into(),
            );
        }
    }
    StackPanel::new().spacing(12.0).children(children).into()
}

fn transcript(context: &LiveContext) -> Vec<View> {
    if context.transcript.is_empty() {
        return vec![
            TextBlock::new()
                .text("Your transcript will appear here as you talk.")
                .into(),
        ];
    }
    context
        .transcript
        .iter()
        .map(|message| {
            let speaker = match message.role.as_str() {
                "user" => "You",
                "assistant" => "Agent P",
                "tool" => "Tool",
                _ => "System",
            };
            StackPanel::new()
                .spacing(4.0)
                .children(vec![
                    TextBlock::new().text(speaker).into(),
                    TextBlock::new()
                        .text(message.text.clone())
                        .text_wrapping(TextWrapping::Wrap)
                        .into(),
                ])
                .into()
        })
        .collect()
}
