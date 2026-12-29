use qrcode::{Color as QrColor, QrCode};
use windows_reactor::*;

use super::device_enrollment_machine::{Event, State};
use crate::routes::app::app_screen::{AppScreen, Message};

pub fn render(state: &State, context: &mut ViewContext<AppScreen>) -> View {
    let mut children: Vec<View> = vec![
        TextBlock::new()
            .text("Link another device")
            .font_size(26.0)
            .into(),
    ];
    match state {
        State::Idle => {
            children.push(
                TextBlock::new()
                    .text("Generate a one-time code, then scan or enter it on the device you want to add. The code expires in five minutes.")
                    .text_wrapping(TextWrapping::Wrap)
                    .into(),
            );
            children.push(
                Button::new()
                    .content("Generate pairing code")
                    .on_click(context.message(Message::Enrollment(Event::PairingRequested)))
                    .into(),
            );
        }
        State::Starting => {
            children.push(TextBlock::new().text("Creating a one-time code…").into());
        }
        State::Showing(pairing) | State::Cancelling(pairing) => {
            children.push(
                TextBlock::new()
                    .text("On the new device, choose “Link this device” and scan this QR code or enter the words.")
                    .text_wrapping(TextWrapping::Wrap)
                    .into(),
            );
            children.push(qr_code(&pairing.link));
            children.push(
                TextBlock::new()
                    .text(pairing.code.clone())
                    .font_size(18.0)
                    .into(),
            );
            children.push(TextBlock::new().text("Waiting for the new device…").into());
            children.push(
                Button::new()
                    .content("Cancel pairing")
                    .is_enabled(matches!(state, State::Showing(_)))
                    .on_click(context.message(Message::Enrollment(Event::CancelRequested)))
                    .into(),
            );
        }
        State::Consumed(_) => {
            children.push(TextBlock::new().text("The new device is linked.").into());
            children.push(
                Button::new()
                    .content("Done")
                    .on_click(context.message(Message::Enrollment(Event::Dismissed)))
                    .into(),
            );
        }
        State::Cancelled(_) => {
            children.push(TextBlock::new().text("Pairing cancelled.").into());
            children.push(
                Button::new()
                    .content("Close")
                    .on_click(context.message(Message::Enrollment(Event::Dismissed)))
                    .into(),
            );
        }
        State::Expired(_) => {
            children.push(TextBlock::new().text("The pairing code expired.").into());
            children.push(
                Button::new()
                    .content("Generate a new code")
                    .on_click(context.message(Message::Enrollment(Event::PairingRequested)))
                    .into(),
            );
        }
        State::Failed { message } => {
            children.push(TextBlock::new().text(message.clone()).into());
            children.push(
                Button::new()
                    .content("Try Again")
                    .on_click(context.message(Message::Enrollment(Event::PairingRequested)))
                    .into(),
            );
        }
    }
    StackPanel::new().spacing(12.0).children(children).into()
}

fn qr_code(content: &str) -> View {
    let Ok(code) = QrCode::new(content.as_bytes()) else {
        return TextBlock::new()
            .text("The pairing link is too long for a QR code.")
            .into();
    };
    let width = code.width();
    let quiet: i32 = 2;
    let module_count = width + quiet as usize * 2;
    let mut cells: Vec<View> = Vec::new();
    for (index, color) in code.to_colors().iter().enumerate() {
        if *color != QrColor::Dark {
            continue;
        }
        let x = (index % width) as i32 + quiet;
        let y = (index / width) as i32 + quiet;
        cells.push(
            Border::new()
                .background(Color::rgb(0, 0, 0))
                .grid_row(y)
                .grid_column(x)
                .into(),
        );
    }
    Grid::new()
        .rows(vec![GridLength::Pixel(6.0); module_count])
        .columns(vec![GridLength::Pixel(6.0); module_count])
        .background(Color::rgb(255, 255, 255))
        .children(cells)
        .into()
}
