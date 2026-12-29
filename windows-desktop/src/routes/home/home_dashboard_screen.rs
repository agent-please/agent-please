use windows_reactor::*;

use crate::routes::app::app_machine::{Destination, Event as AppEvent};
use crate::routes::app::app_screen::{AppScreen, Message};
use crate::routes::auth::auth_machine::AuthUser;
use crate::routes::billing::billing_machine::State as BillingState;
use crate::routes::conversations::conversation_machine::State as ConversationState;

pub fn render(
    user: &AuthUser,
    conversation_state: &ConversationState,
    billing_state: &BillingState,
    context: &mut ViewContext<AppScreen>,
) -> View {
    let mut children: Vec<View> = vec![
        TextBlock::new()
            .text(format!("Welcome, {}", user.display_name))
            .font_size(30.0)
            .into(),
        TextBlock::new()
            .text("Start a conversation or pick up where you left off.")
            .into(),
        Button::new()
            .content("Start live conversation")
            .on_click(context.message(Message::App(AppEvent::DestinationSelected(
                Destination::Live,
            ))))
            .into(),
        Button::new()
            .content("Conversation history")
            .on_click(context.message(Message::App(AppEvent::DestinationSelected(
                Destination::History,
            ))))
            .into(),
    ];

    let mut balance = vec![TextBlock::new().text("Available balance").into()];
    match billing_state {
        BillingState::Ready { data } => balance.push(
            TextBlock::new()
                .text(format!("{} credits", data.wallet.available_credits))
                .font_size(28.0)
                .into(),
        ),
        BillingState::Failed { message, .. } => {
            balance.push(TextBlock::new().text(message.clone()).into());
        }
        _ => balance.push(TextBlock::new().text("Loading your balance…").into()),
    }
    balance.push(
        Button::new()
            .content("Open billing")
            .on_click(context.message(Message::App(AppEvent::DestinationSelected(
                Destination::Billing,
            ))))
            .into(),
    );
    children.push(StackPanel::new().spacing(8.0).children(balance).into());

    children.push(
        TextBlock::new()
            .text("Recent conversations")
            .font_size(20.0)
            .into(),
    );
    match conversation_state {
        ConversationState::Ready { conversations, .. } if conversations.is_empty() => {
            children.push(
                TextBlock::new()
                    .text("Your conversations will appear here after your first live session.")
                    .into(),
            );
        }
        ConversationState::Ready { conversations, .. } => {
            for conversation in conversations.iter().take(4) {
                children.push(
                    StackPanel::new()
                        .spacing(4.0)
                        .children(vec![
                            Button::new()
                                .content(conversation.title.clone())
                                .on_click(context.message(Message::Conversation(
                                    crate::routes::conversations::conversation_machine::Event::ConversationRequested(
                                        conversation.id.clone(),
                                    ),
                                )))
                                .into(),
                            TextBlock::new()
                                .text(format!(
                                    "{} messages",
                                    conversation.message_count
                                ))
                                .into(),
                        ])
                        .into(),
                );
            }
        }
        ConversationState::Failed { message, .. } => {
            children.push(TextBlock::new().text(message.clone()).into());
            children.push(
                Button::new()
                    .content("Try Again")
                    .on_click(context.message(Message::Conversation(
                        crate::routes::conversations::conversation_machine::Event::Started,
                    )))
                    .into(),
            );
        }
        _ => children.push(TextBlock::new().text("Loading conversations…").into()),
    }

    StackPanel::new().spacing(12.0).children(children).into()
}
