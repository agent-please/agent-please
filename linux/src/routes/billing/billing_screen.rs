use chrono::DateTime;
use eframe::egui::{self, RichText};

use super::billing_machine::{BillingMachine, Event, State};

pub fn render(ui: &mut egui::Ui, state: &State, machine: &mut BillingMachine, web_base_url: &str) {
    ui.horizontal(|ui| {
        ui.label(RichText::new("Credits and billing").size(26.0).strong());
        ui.with_layout(egui::Layout::right_to_left(egui::Align::Center), |ui| {
            if ui.button("Refresh").clicked() {
                machine.send(Event::RefreshRequested);
            }
        });
    });
    ui.label("Your balance and recent usage. Top up in the web app; purchases are verified before credits are added.");
    ui.add_space(12.0);

    let data = match state {
        State::Idle | State::Loading { previous: None } => {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Loading your balance…");
            });
            return;
        }
        State::Failed {
            previous: None,
            message,
        } => {
            ui.colored_label(ui.visuals().error_fg_color, message);
            if ui.button("Try Again").clicked() {
                machine.send(Event::RefreshRequested);
            }
            return;
        }
        State::Ready { data } => data,
        State::Loading {
            previous: Some(data),
        }
        | State::Failed {
            previous: Some(data),
            ..
        } => data,
    };

    if let State::Failed { message, .. } = state {
        ui.colored_label(ui.visuals().error_fg_color, message);
        ui.add_space(8.0);
    }

    egui::Frame::group(ui.style()).show(ui, |ui| {
        ui.set_width(ui.available_width());
        ui.label(RichText::new("Available balance").strong());
        ui.label(
            RichText::new(format!("{} credits", data.wallet.available_credits))
                .size(34.0)
                .strong(),
        );
        ui.label(format!(
            "Starter credit: {} credits. Starting a conversation uses 1 credit; stopping and resuming it uses another credit.",
            data.wallet.starter_credits
        ));
        ui.add_space(8.0);
        if ui.button("Top up on the web").clicked() {
            let url = format!("{}/billing", web_base_url.trim_end_matches('/'));
            let _ = webbrowser::open(&url);
        }
        if matches!(state, State::Loading { .. }) {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Refreshing…");
            });
        }
    });

    ui.add_space(16.0);
    ui.label(RichText::new("Purchases").size(20.0).strong());
    if data.purchases.is_empty() {
        ui.label("No credit purchases yet.");
    } else {
        egui::Grid::new("purchases")
            .striped(true)
            .min_col_width(100.0)
            .show(ui, |ui| {
                ui.strong("Date");
                ui.strong("Pack");
                ui.strong("Credits");
                ui.strong("Status");
                ui.end_row();
                for purchase in &data.purchases {
                    ui.label(
                        DateTime::from_timestamp_millis(purchase.purchased_at)
                            .map(|date| date.format("%Y-%m-%d %H:%M").to_string())
                            .unwrap_or_default(),
                    );
                    ui.label(&purchase.product_id);
                    ui.label(purchase.credits.to_string());
                    ui.label(&purchase.status);
                    ui.end_row();
                }
            });
    }

    ui.add_space(16.0);
    ui.label(RichText::new("Recent sessions").size(20.0).strong());
    if data.sessions.is_empty() {
        ui.label("No metered sessions yet.");
    } else {
        egui::Grid::new("sessions")
            .striped(true)
            .min_col_width(100.0)
            .show(ui, |ui| {
                ui.strong("Date");
                ui.strong("Type");
                ui.strong("Credits");
                ui.strong("Status");
                ui.end_row();
                for session in &data.sessions {
                    ui.label(
                        DateTime::from_timestamp_millis(session.created_at)
                            .map(|date| date.format("%Y-%m-%d %H:%M").to_string())
                            .unwrap_or_default(),
                    );
                    ui.label(if session.operation == "live" {
                        "Conversation"
                    } else {
                        &session.operation
                    });
                    ui.label(session.credits.to_string());
                    ui.label(&session.status);
                    ui.end_row();
                }
            });
    }
}
