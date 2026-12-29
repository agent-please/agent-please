use chrono::DateTime;
use windows_reactor::*;

use super::billing_machine::{Event, State};
use crate::routes::app::app_screen::{AppScreen, Message};

pub fn render(state: &State, web_base_url: &str, context: &mut ViewContext<AppScreen>) -> View {
    let mut children: Vec<View> = vec![
        TextBlock::new()
            .text("Credits and billing")
            .font_size(26.0)
            .into(),
        TextBlock::new()
            .text("Your balance and recent usage. Top up in the web app; purchases are verified before credits are added.")
            .text_wrapping(TextWrapping::Wrap)
            .into(),
        Button::new()
            .content("Refresh")
            .on_click(context.message(Message::Billing(Event::RefreshRequested)))
            .into(),
    ];

    let data = match state {
        State::Ready { data } => Some(data),
        State::Loading {
            previous: Some(data),
        }
        | State::Failed {
            previous: Some(data),
            ..
        } => Some(data),
        State::Failed { message, .. } => {
            children.push(TextBlock::new().text(message.clone()).into());
            None
        }
        _ => {
            children.push(TextBlock::new().text("Loading your balance…").into());
            None
        }
    };

    if let Some(data) = data {
        if let State::Failed { message, .. } = state {
            children.push(TextBlock::new().text(message.clone()).into());
        }
        children.push(
            StackPanel::new()
                .spacing(8.0)
                .children(vec![
                    TextBlock::new().text("Available balance").into(),
                    TextBlock::new()
                        .text(format!("{} credits", data.wallet.available_credits))
                        .font_size(34.0)
                        .into(),
                    TextBlock::new()
                        .text(format!(
                            "Starter credit: {} credits. Starting a conversation uses 1 credit; stopping and resuming it uses another credit.",
                            data.wallet.starter_credits
                        ))
                        .text_wrapping(TextWrapping::Wrap)
                        .into(),
                    Button::new()
                        .content("Top up on the web")
                        .on_click(context.message(Message::OpenUrl(format!(
                            "{}/billing",
                            web_base_url.trim_end_matches('/')
                        ))))
                        .into(),
                ])
                .into(),
        );

        children.push(TextBlock::new().text("Purchases").font_size(20.0).into());
        if data.purchases.is_empty() {
            children.push(TextBlock::new().text("No credit purchases yet.").into());
        } else {
            for purchase in &data.purchases {
                children.push(
                    TextBlock::new()
                        .text(format!(
                            "{} · {} · {} credits · {}",
                            DateTime::from_timestamp_millis(purchase.purchased_at)
                                .map(|date| date.format("%Y-%m-%d %H:%M").to_string())
                                .unwrap_or_default(),
                            purchase.product_id,
                            purchase.credits,
                            purchase.status
                        ))
                        .into(),
                );
            }
        }

        children.push(
            TextBlock::new()
                .text("Recent sessions")
                .font_size(20.0)
                .into(),
        );
        if data.sessions.is_empty() {
            children.push(TextBlock::new().text("No metered sessions yet.").into());
        } else {
            for session in &data.sessions {
                children.push(
                    TextBlock::new()
                        .text(format!(
                            "{} · {} · {} credits · {}",
                            DateTime::from_timestamp_millis(session.created_at)
                                .map(|date| date.format("%Y-%m-%d %H:%M").to_string())
                                .unwrap_or_default(),
                            if session.operation == "live" {
                                "Conversation"
                            } else {
                                &session.operation
                            },
                            session.credits,
                            session.status
                        ))
                        .into(),
                );
            }
        }
    }

    StackPanel::new().spacing(12.0).children(children).into()
}
