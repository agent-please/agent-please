use std::mem::size_of;
use std::sync::Arc;

use windows::Win32::Foundation::{HWND, RECT};
use windows::Win32::System::Com::{
    CLSCTX_INPROC_SERVER, COINIT_APARTMENTTHREADED, CoCreateInstance, CoInitializeEx,
};
use windows::Win32::UI::Accessibility::{
    CUIAutomation, IUIAutomation, IUIAutomationElement, IUIAutomationInvokePattern,
    IUIAutomationTreeWalker, IUIAutomationValuePattern, UIA_InvokePatternId, UIA_ValuePatternId,
};
use windows::Win32::UI::Input::KeyboardAndMouse::{
    GetLastInputInfo, INPUT, INPUT_0, INPUT_KEYBOARD, INPUT_MOUSE, KEYBD_EVENT_FLAGS, KEYBDINPUT,
    KEYEVENTF_KEYUP, KEYEVENTF_UNICODE, LASTINPUTINFO, MOUSE_EVENT_FLAGS, MOUSEEVENTF_HWHEEL,
    MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP, MOUSEEVENTF_WHEEL, MOUSEINPUT, SendInput,
    VIRTUAL_KEY, VK_BACK, VK_CONTROL, VK_DOWN, VK_ESCAPE, VK_LEFT, VK_LWIN, VK_MENU, VK_RETURN,
    VK_RIGHT, VK_SHIFT, VK_SPACE, VK_TAB, VK_UP,
};
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::{
    GetForegroundWindow, GetWindowTextW, GetWindowThreadProcessId, IDOK, MB_ICONQUESTION,
    MB_OKCANCEL, MessageBoxW, SW_SHOWNORMAL,
};
use windows::core::{BSTR, HSTRING, w};

use super::computer_use_machine::{
    Action, Actors, AppIdentity, Element, Observation, Rect, decide_with_vision,
};
use super::vision::VisionClient;

pub fn live_actors(api_base_url: String) -> Result<Actors, String> {
    let decision_base_url = api_base_url.clone();
    let vision = Arc::new(VisionClient::new(api_base_url));
    let decision_vision = Arc::clone(&vision);
    Ok(Actors {
        observe: Arc::new(|target_process_name, include_screenshot| {
            observe(target_process_name, include_screenshot)
        }),
        decide: Arc::new(move |request, observation, step, last_action| {
            decide_with_vision(
                &decision_base_url,
                Some(decision_vision.as_ref()),
                &request,
                &observation,
                step,
                last_action,
            )
        }),
        perform: Arc::new(perform),
        settle_and_observe: Arc::new(|action, target_process_name, include_screenshot| {
            settle(&action);
            observe(target_process_name, include_screenshot)
        }),
        request_app_permission: Arc::new(|app| {
            let text = HSTRING::from(format!("Allow Agent Please to control {}?", app.name));
            let title = HSTRING::from("Agent Please");
            unsafe { MessageBoxW(None, &text, &title, MB_OKCANCEL | MB_ICONQUESTION) == IDOK }
        }),
        last_input_tick: Arc::new(last_input_tick),
    })
}

fn automation() -> Result<IUIAutomation, String> {
    unsafe {
        CoInitializeEx(None, COINIT_APARTMENTTHREADED)
            .ok()
            .map_err(|error| format!("Could not initialize UI Automation: {error}"))?;
        CoCreateInstance(&CUIAutomation, None, CLSCTX_INPROC_SERVER)
            .map_err(|error| format!("Could not create UI Automation: {error}"))
    }
}

fn foreground_window() -> Result<(HWND, u32, String), String> {
    unsafe {
        let window = GetForegroundWindow();
        if window.0.is_null() {
            return Err("No application is active.".to_string());
        }
        let mut process_id = 0u32;
        GetWindowThreadProcessId(window, Some(&mut process_id));
        let mut title = [0u16; 512];
        let length = GetWindowTextW(window, &mut title);
        let title = String::from_utf16_lossy(&title[..length as usize]);
        Ok((window, process_id, title))
    }
}

fn application_name(process_id: u32, window_title: &str) -> String {
    if window_title.trim().is_empty() {
        format!("Process {process_id}")
    } else {
        window_title.to_string()
    }
}

fn root_element(
    automation: &IUIAutomation,
    target_process_name: Option<&str>,
) -> Result<(IUIAutomationElement, AppIdentity), String> {
    let (window, process_id, window_title) = foreground_window()?;
    if let Some(target) = target_process_name {
        let name = application_name(process_id, &window_title);
        if !name.to_lowercase().contains(&target.to_lowercase()) {
            return Err(format!("{target} is not the active application."));
        }
    }
    let element = unsafe {
        automation
            .ElementFromHandle(window)
            .map_err(|error| format!("Could not inspect the active window: {error}"))?
    };
    Ok((
        element,
        AppIdentity {
            process_id,
            name: application_name(process_id, &window_title),
        },
    ))
}

fn observe(
    target_process_name: Option<String>,
    include_screenshot: bool,
) -> Result<Observation, String> {
    let automation = automation()?;
    let (root, app) = root_element(&automation, target_process_name.as_deref())?;
    let walker = unsafe {
        automation
            .ControlViewWalker()
            .map_err(|error| format!("Could not walk accessibility controls: {error}"))?
    };
    let mut elements = Vec::new();
    let mut focused_element_id = None;
    walk(&walker, &root, "0", &mut elements, &mut focused_element_id)?;
    let window_title = unsafe { root.CurrentName() }
        .ok()
        .map(|title| title.to_string())
        .filter(|title| !title.is_empty());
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

fn walk(
    walker: &IUIAutomationTreeWalker,
    element: &IUIAutomationElement,
    path: &str,
    elements: &mut Vec<Element>,
    focused_element_id: &mut Option<String>,
) -> Result<(), String> {
    if elements.len() >= 200 {
        return Ok(());
    }
    unsafe {
        let role = element
            .CurrentLocalizedControlType()
            .map(|value| value.to_string())
            .unwrap_or_default();
        let title = element
            .CurrentName()
            .ok()
            .map(|value| value.to_string())
            .filter(|value| !value.is_empty());
        let is_secure = element
            .CurrentIsPassword()
            .map(|value| value.as_bool())
            .unwrap_or(false);
        let value = if is_secure {
            None
        } else {
            element
                .GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)
                .ok()
                .and_then(|pattern| pattern.CurrentValue().ok())
                .map(|value| value.to_string())
                .filter(|value| !value.is_empty())
        };
        let frame = element
            .CurrentBoundingRectangle()
            .ok()
            .and_then(|rect| rect_from_win32(rect));
        let mut actions = Vec::new();
        if element
            .GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId)
            .is_ok()
        {
            actions.push("Invoke".to_string());
        }
        if element
            .GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)
            .is_ok()
        {
            actions.push("SetValue".to_string());
        }
        if element
            .CurrentHasKeyboardFocus()
            .map(|value| value.as_bool())
            .unwrap_or(false)
        {
            *focused_element_id = Some(path.to_string());
        }
        elements.push(Element {
            id: path.to_string(),
            role,
            title,
            value,
            frame,
            actions,
            is_secure,
        });
        let mut child = walker.GetFirstChildElement(element);
        let mut index = 0usize;
        while let Ok(child_element) = child {
            walk(
                walker,
                &child_element,
                &format!("{path}.{index}"),
                elements,
                focused_element_id,
            )?;
            child = walker.GetNextSiblingElement(&child_element);
            index += 1;
        }
        Ok(())
    }
}

fn rect_from_win32(rect: RECT) -> Option<Rect> {
    let width = (rect.right - rect.left) as f64;
    let height = (rect.bottom - rect.top) as f64;
    if width <= 0.0 || height <= 0.0 {
        return None;
    }
    Some(Rect {
        x: rect.left as f64,
        y: rect.top as f64,
        width,
        height,
    })
}

fn element_at_path(
    walker: &IUIAutomationTreeWalker,
    root: &IUIAutomationElement,
    path: &str,
) -> Result<IUIAutomationElement, String> {
    let mut current = root.clone();
    for component in path.split('.').skip(1) {
        let index = component
            .parse::<usize>()
            .map_err(|_| "The control path is invalid.".to_string())?;
        current = child_at(walker, &current, index)?;
    }
    Ok(current)
}

fn child_at(
    walker: &IUIAutomationTreeWalker,
    parent: &IUIAutomationElement,
    index: usize,
) -> Result<IUIAutomationElement, String> {
    let mut child = unsafe {
        walker
            .GetFirstChildElement(parent)
            .map_err(|error| format!("The control is no longer available: {error}"))?
    };
    for _ in 0..index {
        child = unsafe {
            walker
                .GetNextSiblingElement(&child)
                .map_err(|error| format!("The control is no longer available: {error}"))?
        };
    }
    Ok(child)
}

fn perform(action: Action) -> Result<(), String> {
    let automation = automation()?;
    let (root, _) = root_element(&automation, None)?;
    let walker = unsafe {
        automation
            .ControlViewWalker()
            .map_err(|error| format!("Could not walk accessibility controls: {error}"))?
    };
    match action {
        Action::Press { element_id } => {
            let element = element_at_path(&walker, &root, &element_id)?;
            if let Ok(pattern) = unsafe {
                element.GetCurrentPatternAs::<IUIAutomationInvokePattern>(UIA_InvokePatternId)
            } {
                unsafe {
                    pattern
                        .Invoke()
                        .map_err(|error| format!("The control could not be invoked: {error}"))?;
                }
            } else {
                let frame = unsafe { element.CurrentBoundingRectangle() }
                    .ok()
                    .and_then(rect_from_win32)
                    .ok_or_else(|| "The control has no clickable bounds.".to_string())?;
                click(frame.x + frame.width / 2.0, frame.y + frame.height / 2.0);
            }
        }
        Action::SetValue { element_id, value } => {
            let element = element_at_path(&walker, &root, &element_id)?;
            unsafe {
                element
                    .SetFocus()
                    .map_err(|error| format!("The control could not be focused: {error}"))?;
                let pattern = element
                    .GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId)
                    .map_err(|error| format!("The control does not accept a value: {error}"))?;
                pattern
                    .SetValue(&BSTR::from(value))
                    .map_err(|error| format!("The value could not be set: {error}"))?;
            }
        }
        Action::TypeText(text) => type_text(&text),
        Action::Key { key, modifiers } => press_key(&key, &modifiers),
        Action::Scroll { direction, amount } => scroll(&direction, amount),
        Action::ClickPoint { x, y } => click(x, y),
        Action::OpenApplication { application_id } => {
            let result = unsafe {
                ShellExecuteW(
                    None,
                    w!("open"),
                    &HSTRING::from(application_id),
                    None,
                    None,
                    SW_SHOWNORMAL,
                )
            };
            if result.0 as usize <= 32 {
                return Err("The application could not be opened.".to_string());
            }
        }
        Action::OpenUrl { url } => {
            webbrowser::open(&url)
                .map_err(|error| format!("The URL could not be opened: {error}"))?;
        }
        Action::Finish(_) | Action::NeedsInput(_) | Action::Escalate(_) => {}
    }
    Ok(())
}

fn settle(_action: &Action) {}

fn click(x: f64, y: f64) {
    unsafe {
        let _ = windows::Win32::UI::WindowsAndMessaging::SetCursorPos(x as i32, y as i32);
        let inputs = [
            mouse_input(MOUSEEVENTF_LEFTDOWN, 0),
            mouse_input(MOUSEEVENTF_LEFTUP, 0),
        ];
        SendInput(&inputs, size_of::<INPUT>() as i32);
    }
}

fn mouse_input(flags: MOUSE_EVENT_FLAGS, mouse_data: u32) -> INPUT {
    INPUT {
        r#type: INPUT_MOUSE,
        Anonymous: INPUT_0 {
            mi: MOUSEINPUT {
                dx: 0,
                dy: 0,
                mouseData: mouse_data,
                dwFlags: flags,
                time: 0,
                dwExtraInfo: 0,
            },
        },
    }
}

fn keyboard_input(virtual_key: VIRTUAL_KEY, scan: u16, flags: KEYBD_EVENT_FLAGS) -> INPUT {
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: virtual_key,
                wScan: scan,
                dwFlags: flags,
                time: 0,
                dwExtraInfo: 0,
            },
        },
    }
}

fn type_text(text: &str) {
    let mut inputs = Vec::new();
    for code_unit in text.encode_utf16() {
        inputs.push(keyboard_input(VIRTUAL_KEY(0), code_unit, KEYEVENTF_UNICODE));
        inputs.push(keyboard_input(
            VIRTUAL_KEY(0),
            code_unit,
            KEYEVENTF_UNICODE | KEYEVENTF_KEYUP,
        ));
    }
    unsafe {
        SendInput(&inputs, size_of::<INPUT>() as i32);
    }
}

fn press_key(key: &str, modifiers: &[String]) {
    let virtual_key = match key.to_lowercase().as_str() {
        "return" | "enter" => VK_RETURN,
        "tab" => VK_TAB,
        "space" => VK_SPACE,
        "escape" | "esc" => VK_ESCAPE,
        "delete" | "backspace" => VK_BACK,
        "up" => VK_UP,
        "down" => VK_DOWN,
        "left" => VK_LEFT,
        "right" => VK_RIGHT,
        _ => return,
    };
    let modifier_keys = modifiers
        .iter()
        .filter_map(|modifier| match modifier.to_lowercase().as_str() {
            "control" | "ctrl" => Some(VK_CONTROL),
            "shift" => Some(VK_SHIFT),
            "option" | "alt" => Some(VK_MENU),
            "command" | "win" | "windows" => Some(VK_LWIN),
            _ => None,
        })
        .collect::<Vec<_>>();
    let mut inputs = Vec::new();
    for modifier in &modifier_keys {
        inputs.push(keyboard_input(*modifier, 0, KEYBD_EVENT_FLAGS(0)));
    }
    inputs.push(keyboard_input(virtual_key, 0, KEYBD_EVENT_FLAGS(0)));
    inputs.push(keyboard_input(virtual_key, 0, KEYEVENTF_KEYUP));
    for modifier in modifier_keys.iter().rev() {
        inputs.push(keyboard_input(*modifier, 0, KEYEVENTF_KEYUP));
    }
    unsafe {
        SendInput(&inputs, size_of::<INPUT>() as i32);
    }
}

fn scroll(direction: &str, amount: i32) {
    let (flags, data) = match direction.to_lowercase().as_str() {
        "up" => (MOUSEEVENTF_WHEEL, amount * 120),
        "left" => (MOUSEEVENTF_HWHEEL, amount * 120),
        "right" => (MOUSEEVENTF_HWHEEL, -amount * 120),
        _ => (MOUSEEVENTF_WHEEL, -amount * 120),
    };
    let inputs = [mouse_input(flags, data as u32)];
    unsafe {
        SendInput(&inputs, size_of::<INPUT>() as i32);
    }
}

fn last_input_tick() -> u32 {
    unsafe {
        let mut info = LASTINPUTINFO {
            cbSize: size_of::<LASTINPUTINFO>() as u32,
            dwTime: 0,
        };
        if GetLastInputInfo(&mut info).as_bool() {
            info.dwTime
        } else {
            0
        }
    }
}

fn capture_screenshot() -> Option<(Vec<u8>, u32, u32)> {
    let monitor = xcap::Monitor::all()
        .ok()?
        .into_iter()
        .find(|monitor| monitor.is_primary().unwrap_or(false))
        .or_else(|| xcap::Monitor::all().ok()?.into_iter().next())?;
    let image = monitor.capture_image().ok()?;
    let width = image.width();
    let height = image.height();
    let mut cursor = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(image)
        .write_to(&mut cursor, image::ImageFormat::Jpeg)
        .ok()?;
    Some((cursor.into_inner(), width, height))
}
