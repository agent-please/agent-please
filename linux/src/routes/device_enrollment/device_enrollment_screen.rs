use eframe::egui::{self, Color32, Rect, RichText, Sense, Vec2};
use qrcode::{Color, QrCode};

use super::device_enrollment_machine::{DeviceEnrollmentMachine, Event, State};
use crate::routes::app::app_machine::{AppMachine, Destination, Event as AppEvent};

pub fn render(
    ui: &mut egui::Ui,
    state: &State,
    machine: &mut DeviceEnrollmentMachine,
    app_machine: &mut AppMachine,
) {
    ui.label(RichText::new("Link another device").size(26.0).strong());
    ui.add_space(12.0);
    match state {
        State::Idle => {
            ui.label(
                "Generate a one-time code, then scan or enter it on the device you want to add. The code expires in five minutes.",
            );
            if ui.button("Generate pairing code").clicked() {
                machine.send(Event::PairingRequested);
            }
        }
        State::Starting => {
            ui.horizontal(|ui| {
                ui.spinner();
                ui.label("Creating a one-time code…");
            });
        }
        State::Showing(pairing) | State::Cancelling(pairing) => {
            ui.label(
                "On the new device, choose “Link this device” and scan this QR code or enter the words.",
            );
            ui.add_space(8.0);
            draw_qr(ui, &pairing.link);
            ui.add_space(8.0);
            ui.label(RichText::new(&pairing.code).monospace().size(18.0));
            ui.label("Waiting for the new device…");
            if ui
                .add_enabled(
                    !matches!(state, State::Cancelling(_)),
                    egui::Button::new("Cancel pairing"),
                )
                .clicked()
            {
                machine.send(Event::CancelRequested);
            }
        }
        State::Consumed(_) => {
            ui.label(
                RichText::new("The new device is linked.")
                    .color(Color32::from_rgb(0x0F, 0x4C, 0x4A)),
            );
            if ui.button("Done").clicked() {
                machine.send(Event::Dismissed);
                app_machine.send(AppEvent::DestinationSelected(Destination::Settings));
            }
        }
        State::Cancelled(_) => {
            ui.label("Pairing cancelled.");
            if ui.button("Close").clicked() {
                machine.send(Event::Dismissed);
                app_machine.send(AppEvent::DestinationSelected(Destination::Settings));
            }
        }
        State::Expired(_) => {
            ui.label("The pairing code expired.");
            if ui.button("Generate a new code").clicked() {
                machine.send(Event::PairingRequested);
            }
        }
        State::Failed { message } => {
            ui.colored_label(ui.visuals().error_fg_color, message);
            if ui.button("Try Again").clicked() {
                machine.send(Event::PairingRequested);
            }
        }
    }
}

fn draw_qr(ui: &mut egui::Ui, content: &str) {
    let Ok(code) = QrCode::new(content.as_bytes()) else {
        ui.label("The pairing link is too long for a QR code.");
        return;
    };
    let width = code.width();
    let colors = code.to_colors();
    let module = 5.0;
    let quiet = 2.0;
    let side = (width as f32 + quiet * 2.0) * module;
    let (rect, _) = ui.allocate_exact_size(Vec2::splat(side), Sense::hover());
    let painter = ui.painter();
    painter.rect_filled(rect, 0.0, Color32::WHITE);
    for (index, color) in colors.iter().enumerate() {
        if *color != Color::Dark {
            continue;
        }
        let x = index % width;
        let y = index / width;
        let min = rect.min + Vec2::new((x as f32 + quiet) * module, (y as f32 + quiet) * module);
        painter.rect_filled(
            Rect::from_min_size(min, Vec2::splat(module)),
            0.0,
            Color32::BLACK,
        );
    }
}
