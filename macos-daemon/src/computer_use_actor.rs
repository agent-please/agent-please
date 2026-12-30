use std::ffi::c_void;
use std::mem::MaybeUninit;

use accessibility::{AXAttribute, AXUIElement, AXUIElementAttributes};
use accessibility_sys::{
    AXIsProcessTrusted, AXIsProcessTrustedWithOptions, AXUIElementGetPid,
    AXUIElementSetAttributeValue, AXValueGetTypeID, AXValueGetValue, AXValueRef,
    kAXTrustedCheckOptionPrompt, kAXValueTypeCGPoint, kAXValueTypeCGSize,
};
use agent_please_daemon_runtime::{
    ComputerUseAction as Action, ComputerUseApp as AppIdentity, ComputerUseElement as Element,
    ComputerUseObservation as Observation, ComputerUseObserveRequest, ComputerUsePermission,
    ComputerUsePlatform, ComputerUseRect as Rect, LocalToolExecutor, computer_use_executor,
};
use core_foundation::base::{CFGetTypeID, CFType, TCFType};
use core_foundation::boolean::CFBoolean;
use core_foundation::dictionary::CFDictionary;
use core_foundation::string::CFString;
use core_graphics::access::ScreenCaptureAccess;
use core_graphics::event::{
    CGEvent, CGEventFlags, CGEventTapLocation, CGEventType, CGMouseButton, KeyCode,
};
use core_graphics::event_source::{CGEventSource, CGEventSourceStateID};
use core_graphics::geometry::{CGPoint, CGSize};
use image::ImageFormat;
use objc2::MainThreadMarker;
use objc2_app_kit::{
    NSAlert, NSAlertFirstButtonReturn, NSApplication, NSApplicationActivationPolicy,
};
use objc2_foundation::NSString;
use screencapturekit::prelude::*;
use screencapturekit::screenshot_manager::{CGImageExt, SCScreenshotManager};

pub struct MacComputerUsePlatform;

impl MacComputerUsePlatform {
    pub fn new() -> Self {
        Self
    }
}

impl ComputerUsePlatform for MacComputerUsePlatform {
    fn desktop_available(&self) -> bool {
        true
    }

    fn check_permission(&self, permission: ComputerUsePermission) -> bool {
        match permission {
            ComputerUsePermission::Accessibility => accessibility_enabled(),
            ComputerUsePermission::ScreenRecording => ScreenCaptureAccess.preflight(),
        }
    }

    fn show_permission_rationale(&self, title: &str, message: &str) -> bool {
        std::env::current_exe()
            .ok()
            .and_then(|executable| {
                std::process::Command::new(executable)
                    .arg("permission-prompt")
                    .arg(title)
                    .arg(message)
                    .status()
                    .ok()
            })
            .is_some_and(|status| status.success())
    }

    fn request_permission(&self, permission: ComputerUsePermission) -> bool {
        match permission {
            ComputerUsePermission::Accessibility => {
                request_accessibility_permission();
                accessibility_enabled()
            }
            ComputerUsePermission::ScreenRecording => {
                let access = ScreenCaptureAccess;
                access.request();
                access.preflight()
            }
        }
    }

    fn observe(&self, request: &ComputerUseObserveRequest) -> Result<Observation, String> {
        observe(request.include_screenshot)
    }

    fn perform(&self, action: &Action) -> Result<(), String> {
        perform(action.clone())
    }
}

pub fn tool_executor(
    local: LocalToolExecutor,
) -> std::sync::Arc<dyn agent_please_daemon_runtime::ToolExecutor> {
    computer_use_executor(local, MacComputerUsePlatform::new())
}

fn accessibility_enabled() -> bool {
    unsafe { AXIsProcessTrusted() }
}

pub(crate) fn show_permission_rationale_dialog(header: &str, message: &str) -> bool {
    let Some(main_thread) = MainThreadMarker::new() else {
        return false;
    };
    let application = NSApplication::sharedApplication(main_thread);
    application.setActivationPolicy(NSApplicationActivationPolicy::Accessory);
    application.activate();
    let alert = NSAlert::new(main_thread);
    alert.setMessageText(&NSString::from_str(header));
    alert.setInformativeText(&NSString::from_str(message));
    alert.addButtonWithTitle(&NSString::from_str("Continue"));
    alert.addButtonWithTitle(&NSString::from_str("Not Now"));
    alert.runModal() == NSAlertFirstButtonReturn
}

fn request_accessibility_permission() {
    unsafe {
        let key = CFString::wrap_under_get_rule(kAXTrustedCheckOptionPrompt);
        let options = CFDictionary::from_CFType_pairs(&[(
            key.as_CFType(),
            CFBoolean::true_value().as_CFType(),
        )]);
        AXIsProcessTrustedWithOptions(options.as_concrete_TypeRef());
    }
}

fn focused_application() -> Result<AXUIElement, String> {
    let attribute =
        AXAttribute::<CFType>::new(&CFString::from_static_string("AXFocusedApplication"));
    let value = AXUIElement::system_wide()
        .attribute(&attribute)
        .map_err(|error| format!("Couldn't find the active application: {error}"))?;
    value
        .downcast_into::<AXUIElement>()
        .ok_or_else(|| "The active application has an unexpected type.".to_string())
}

fn process_id(element: &AXUIElement) -> u32 {
    let mut process_id = 0;
    let result = unsafe { AXUIElementGetPid(element.as_concrete_TypeRef(), &mut process_id) };
    if result == accessibility_sys::kAXErrorSuccess {
        process_id.max(0) as u32
    } else {
        0
    }
}

fn cf_type_string(value: CFType) -> Option<String> {
    if value.instance_of::<CFString>() {
        let string = unsafe {
            CFString::wrap_under_get_rule(
                value.as_CFTypeRef() as core_foundation::string::CFStringRef
            )
        };
        let string = string.to_string();
        if string.is_empty() {
            None
        } else {
            Some(string)
        }
    } else {
        None
    }
}

fn ax_value<T>(element: &AXUIElement, attribute_name: &'static str, value_type: u32) -> Option<T> {
    let attribute = AXAttribute::<CFType>::new(&CFString::from_static_string(attribute_name));
    let value = element.attribute(&attribute).ok()?;
    if unsafe { CFGetTypeID(value.as_CFTypeRef()) } != unsafe { AXValueGetTypeID() } {
        return None;
    }
    let mut result = MaybeUninit::<T>::uninit();
    let success = unsafe {
        AXValueGetValue(
            value.as_CFTypeRef() as AXValueRef,
            value_type,
            result.as_mut_ptr().cast::<c_void>(),
        )
    };
    if success {
        Some(unsafe { result.assume_init() })
    } else {
        None
    }
}

fn element_frame(element: &AXUIElement) -> Option<Rect> {
    let position: CGPoint = ax_value(
        element,
        accessibility_sys::kAXPositionAttribute,
        kAXValueTypeCGPoint,
    )?;
    let size: CGSize = ax_value(
        element,
        accessibility_sys::kAXSizeAttribute,
        kAXValueTypeCGSize,
    )?;
    if size.width <= 0.0 || size.height <= 0.0 {
        return None;
    }
    Some(Rect {
        x: position.x,
        y: position.y,
        width: size.width,
        height: size.height,
    })
}

fn element_at_path(root: &AXUIElement, path: &str) -> Result<AXUIElement, String> {
    let mut current = root.clone();
    for component in path.split('.').skip(1) {
        let index = component
            .parse::<usize>()
            .map_err(|_| "The control path is invalid.".to_string())?;
        let children = current
            .children()
            .map_err(|error| format!("The control is unavailable: {error}"))?;
        let child = children
            .into_iter()
            .nth(index)
            .map(|child| (*child).clone())
            .ok_or_else(|| "The control is no longer available.".to_string())?;
        current = child;
    }
    Ok(current)
}

fn observe(include_screenshot: bool) -> Result<Observation, String> {
    let application = focused_application()?;
    let app_name = application
        .title()
        .ok()
        .map(|title| title.to_string())
        .filter(|title| !title.is_empty())
        .unwrap_or_else(|| "Application".to_string());
    let app = AppIdentity {
        process_id: process_id(&application),
        name: app_name.clone(),
    };
    let root = application
        .focused_window()
        .unwrap_or_else(|_| application.clone());
    let window_title = root
        .title()
        .ok()
        .map(|title| title.to_string())
        .filter(|title| !title.is_empty());
    let mut elements = Vec::new();
    let mut focused_element_id = None;
    let mut stack = vec![(root, "0".to_string(), 0usize)];
    while let Some((element, path, depth)) = stack.pop() {
        if elements.len() >= 200 {
            break;
        }
        let role = element
            .role()
            .ok()
            .map(|role| role.to_string())
            .unwrap_or_default();
        let title = element
            .title()
            .ok()
            .map(|title| title.to_string())
            .filter(|title| !title.is_empty());
        let is_secure = role.to_lowercase().contains("secure");
        let value = if is_secure {
            None
        } else {
            element.value().ok().and_then(cf_type_string)
        };
        let mut actions = Vec::new();
        if element
            .action_names()
            .is_ok_and(|names| names.into_iter().next().is_some())
        {
            actions.push("Invoke".to_string());
        }
        if element.is_settable(&AXAttribute::value()).unwrap_or(false) {
            actions.push("SetValue".to_string());
        }
        if element
            .focused()
            .ok()
            .map(|focused| focused.into())
            .unwrap_or(false)
        {
            focused_element_id = Some(path.clone());
        }
        elements.push(Element {
            id: path.clone(),
            role,
            title,
            value,
            frame: element_frame(&element),
            actions,
            is_secure,
        });
        if depth < 16
            && let Ok(children) = element.children()
        {
            let children = children
                .into_iter()
                .map(|child| (*child).clone())
                .collect::<Vec<_>>();
            for (index, child) in children.into_iter().enumerate().rev() {
                stack.push((child, format!("{path}.{index}"), depth + 1));
            }
        }
    }
    let screenshot = if include_screenshot {
        capture_screenshot()
    } else {
        None
    };
    Ok(Observation {
        app,
        window_title,
        focused_element_id,
        elements,
        screenshot_jpeg: screenshot.as_ref().map(|screenshot| screenshot.0.clone()),
        screenshot_size: screenshot
            .as_ref()
            .map(|screenshot| (screenshot.1, screenshot.2)),
    })
}

fn perform(action: Action) -> Result<(), String> {
    match &action {
        Action::OpenApplication { application_id } => {
            std::process::Command::new("open")
                .arg("-a")
                .arg(application_id)
                .spawn()
                .map_err(|error| format!("The application could not be opened: {error}"))?;
            return Ok(());
        }
        Action::OpenUrl { url } => {
            webbrowser::open(url)
                .map_err(|error| format!("The URL could not be opened: {error}"))?;
            return Ok(());
        }
        _ => {}
    }
    let application = focused_application()?;
    let root = application
        .focused_window()
        .unwrap_or_else(|_| application.clone());
    match action {
        Action::Press { element_id } => {
            let element = element_at_path(&root, &element_id)?;
            if let Ok(actions) = element.action_names()
                && let Some(action) = actions.into_iter().next()
            {
                element
                    .perform_action(&action)
                    .map_err(|error| format!("The control could not be invoked: {error}"))?;
            } else {
                let frame = element_frame(&element)
                    .ok_or_else(|| "The control has no clickable bounds.".to_string())?;
                click(frame.x + frame.width / 2.0, frame.y + frame.height / 2.0)?;
            }
        }
        Action::SetValue { element_id, value } => {
            let element = element_at_path(&root, &element_id)?;
            let attribute = CFString::from_static_string(accessibility_sys::kAXValueAttribute);
            let value = CFString::new(&value);
            let result = unsafe {
                AXUIElementSetAttributeValue(
                    element.as_concrete_TypeRef(),
                    attribute.as_concrete_TypeRef(),
                    value.as_CFTypeRef(),
                )
            };
            if result != accessibility_sys::kAXErrorSuccess {
                return Err("The value could not be set.".to_string());
            }
        }
        Action::TypeText { text } => type_text(&text)?,
        Action::Key { key, modifiers } => press_key(&key, &modifiers)?,
        Action::Scroll { direction, amount } => scroll(&direction, amount)?,
        Action::ClickPoint { x, y } => click(x, y)?,
        Action::OpenApplication { .. } | Action::OpenUrl { .. } => {}
    }
    Ok(())
}

fn event_source() -> Result<CGEventSource, String> {
    CGEventSource::new(CGEventSourceStateID::CombinedSessionState)
        .map_err(|_| "Could not create a Core Graphics event source.".to_string())
}

fn click(x: f64, y: f64) -> Result<(), String> {
    let source = event_source()?;
    let position = CGPoint::new(x, y);
    let down = CGEvent::new_mouse_event(
        source.clone(),
        CGEventType::LeftMouseDown,
        position,
        CGMouseButton::Left,
    )
    .map_err(|_| "The click could not be created.".to_string())?;
    let up = CGEvent::new_mouse_event(
        source,
        CGEventType::LeftMouseUp,
        position,
        CGMouseButton::Left,
    )
    .map_err(|_| "The click could not be created.".to_string())?;
    down.post(CGEventTapLocation::HID);
    up.post(CGEventTapLocation::HID);
    Ok(())
}

fn keycode(key: &str) -> Option<u16> {
    Some(match key.to_lowercase().as_str() {
        "return" | "enter" => KeyCode::RETURN,
        "tab" => KeyCode::TAB,
        "space" => KeyCode::SPACE,
        "escape" | "esc" => KeyCode::ESCAPE,
        "delete" | "backspace" => KeyCode::DELETE,
        "up" => KeyCode::UP_ARROW,
        "down" => KeyCode::DOWN_ARROW,
        "left" => KeyCode::LEFT_ARROW,
        "right" => KeyCode::RIGHT_ARROW,
        _ => return None,
    })
}

fn modifier_flags(modifiers: &[String]) -> CGEventFlags {
    let mut flags = CGEventFlags::CGEventFlagNull;
    for modifier in modifiers {
        flags |= match modifier.to_lowercase().as_str() {
            "control" | "ctrl" => CGEventFlags::CGEventFlagControl,
            "shift" => CGEventFlags::CGEventFlagShift,
            "option" | "alt" => CGEventFlags::CGEventFlagAlternate,
            "command" | "meta" => CGEventFlags::CGEventFlagCommand,
            _ => CGEventFlags::CGEventFlagNull,
        };
    }
    flags
}

fn press_key(key: &str, modifiers: &[String]) -> Result<(), String> {
    let keycode = keycode(key).ok_or_else(|| "The key is not supported.".to_string())?;
    let source = event_source()?;
    let flags = modifier_flags(modifiers);
    let down = CGEvent::new_keyboard_event(source.clone(), keycode, true)
        .map_err(|_| "The key event could not be created.".to_string())?;
    down.set_flags(flags);
    let up = CGEvent::new_keyboard_event(source, keycode, false)
        .map_err(|_| "The key event could not be created.".to_string())?;
    up.set_flags(flags);
    down.post(CGEventTapLocation::HID);
    up.post(CGEventTapLocation::HID);
    Ok(())
}

fn type_text(text: &str) -> Result<(), String> {
    let source = event_source()?;
    for character in text.chars() {
        let value = character.to_string();
        let down = CGEvent::new_keyboard_event(source.clone(), 0, true)
            .map_err(|_| "The text event could not be created.".to_string())?;
        down.set_string(&value);
        let up = CGEvent::new_keyboard_event(source.clone(), 0, false)
            .map_err(|_| "The text event could not be created.".to_string())?;
        up.set_string(&value);
        down.post(CGEventTapLocation::HID);
        up.post(CGEventTapLocation::HID);
    }
    Ok(())
}

fn scroll(direction: &str, amount: i32) -> Result<(), String> {
    let (vertical, horizontal) = match direction.to_lowercase().as_str() {
        "up" => (amount, 0),
        "down" => (-amount, 0),
        "left" => (0, amount),
        "right" => (0, -amount),
        _ => (-amount, 0),
    };
    let event = CGEvent::new_scroll_event(
        event_source()?,
        core_graphics::event::ScrollEventUnit::LINE,
        2,
        vertical,
        horizontal,
        0,
    )
    .map_err(|_| "The scroll event could not be created.".to_string())?;
    event.post(CGEventTapLocation::HID);
    Ok(())
}

fn capture_screenshot() -> Option<(Vec<u8>, u32, u32)> {
    let content = SCShareableContent::get().ok()?;
    let display = content.displays().into_iter().next()?;
    let filter = SCContentFilter::create()
        .with_display(&display)
        .with_excluding_windows(&[])
        .build()
        .ok()?;
    let configuration = SCStreamConfiguration::new();
    let image = SCScreenshotManager::capture_image(&filter, &configuration).ok()?;
    let width = image.width() as u32;
    let height = image.height() as u32;
    let rgba = image.rgba_data().ok()?;
    let image = image::RgbaImage::from_raw(width, height, rgba)?;
    let mut cursor = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(image)
        .write_to(&mut cursor, ImageFormat::Jpeg)
        .ok()?;
    Some((cursor.into_inner(), width, height))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keycodes_cover_navigation_and_editing_keys() {
        assert_eq!(keycode("return"), Some(KeyCode::RETURN));
        assert_eq!(keycode("down"), Some(KeyCode::DOWN_ARROW));
        assert_eq!(keycode("unknown"), None);
    }

    #[test]
    fn modifier_flags_combine_platform_modifiers() {
        let flags = modifier_flags(&["command".to_string(), "shift".to_string()]);
        assert!(flags.contains(CGEventFlags::CGEventFlagCommand));
        assert!(flags.contains(CGEventFlags::CGEventFlagShift));
        assert!(!flags.contains(CGEventFlags::CGEventFlagControl));
    }
}
