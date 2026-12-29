use chrono::DateTime;
use windows_reactor::*;

use super::conversation_machine::{Event, State};
use crate::routes::app::app_machine::{Destination, Event as AppEvent};
use crate::routes::app::app_screen::{AppScreen, Message};

pub fn render(state: &State, context: &mut ViewContext<AppScreen>) -> View {
    let mut children: Vec<View> = Vec::new();
    match state {
        State::Loading { .. } | State::LoadingConversation { .. } => {
            children.push(TextBlock::new().text("Loading conversations…").into());
        }
        State::Failed { message, .. } => {
            children.push(TextBlock::new().text(message.clone()).into());
            children.push(
                Button::new()
                    .content("Try Again")
                    .on_click(context.message(Message::Conversation(Event::Started)))
                    .into(),
            );
        }
        State::Deleting { .. } => {
            children.push(TextBlock::new().text("Deleting conversation…").into());
        }
        State::ConfirmingDelete { .. } => {
            children.push(
                TextBlock::new()
                    .text("Delete this conversation from this device?")
                    .font_size(20.0)
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Cancel")
                    .on_click(context.message(Message::Conversation(Event::DeleteCancelled)))
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Delete conversation")
                    .on_click(context.message(Message::Conversation(Event::DeleteConfirmed)))
                    .into(),
            );
        }
        State::Ready {
            conversations,
            selected,
            error_message,
        } => {
            if let Some(message) = error_message {
                children.push(TextBlock::new().text(message.clone()).into());
            }
            if let Some(conversation) = selected {
                children.push(
                    Button::new()
                        .content("Back to history")
                        .on_click(context.message(Message::Conversation(Event::BackRequested)))
                        .into(),
                );
                children.push(
                    Button::new()
                        .content("Continue")
                        .on_click(context.message(Message::App(AppEvent::DestinationSelected(
                            Destination::Live,
                        ))))
                        .into(),
                );
                children.push(
                    Button::new()
                        .content("Delete")
                        .on_click(
                            context.message(Message::Conversation(Event::DeleteRequested(
                                conversation.id.clone(),
                            ))),
                        )
                        .into(),
                );
                children.push(
                    TextBlock::new()
                        .text(conversation.title.clone())
                        .font_size(26.0)
                        .into(),
                );
                children.push(
                    TextBlock::new()
                        .text(format!(
                            "{} · {} messages",
                            DateTime::from_timestamp_millis(conversation.updated_at)
                                .map(|date| date.format("%Y-%m-%d %H:%M").to_string())
                                .unwrap_or_default(),
                            conversation.messages.len()
                        ))
                        .into(),
                );
                for message in &conversation.messages {
                    let speaker = match message.role.as_str() {
                        "user" => "You",
                        "assistant" => "Agent P",
                        "tool" => "Tool",
                        _ => "System",
                    };
                    children.push(
                        StackPanel::new()
                            .spacing(4.0)
                            .children(vec![
                                TextBlock::new().text(speaker).into(),
                                TextBlock::new()
                                    .text(message.text.clone())
                                    .text_wrapping(TextWrapping::Wrap)
                                    .into(),
                            ])
                            .into(),
                    );
                }
            } else {
                children.push(
                    TextBlock::new()
                        .text("Conversations")
                        .font_size(26.0)
                        .into(),
                );
                children.push(
                    TextBlock::new()
                        .text("Pick up where you left off, or revisit an earlier conversation.")
                        .into(),
                );
                if conversations.is_empty() {
                    children.push(
                        TextBlock::new()
                            .text("No conversations yet. Start a live conversation and it will appear here.")
                            .into(),
                    );
                    children.push(
                        Button::new()
                            .content("Start a conversation")
                            .on_click(context.message(Message::App(AppEvent::DestinationSelected(
                                Destination::Live,
                            ))))
                            .into(),
                    );
                } else {
                    for conversation in conversations {
                        children.push(
                            StackPanel::new()
                                .spacing(6.0)
                                .children(vec![
                                    Button::new()
                                        .content(conversation.title.clone())
                                        .on_click(context.message(Message::Conversation(
                                            Event::ConversationRequested(conversation.id.clone()),
                                        )))
                                        .into(),
                                    TextBlock::new()
                                        .text(format!(
                                            "{} · {} messages",
                                            DateTime::from_timestamp_millis(
                                                conversation.updated_at,
                                            )
                                            .map(|date| date.format("%Y-%m-%d %H:%M").to_string())
                                            .unwrap_or_default(),
                                            conversation.message_count
                                        ))
                                        .into(),
                                    Button::new()
                                        .content("Delete")
                                        .on_click(context.message(Message::Conversation(
                                            Event::DeleteRequested(conversation.id.clone()),
                                        )))
                                        .into(),
                                ])
                                .into(),
                        );
                    }
                }
            }
        }
    }
    StackPanel::new().spacing(12.0).children(children).into()
}
