use std::future::Future;
use std::sync::Arc;

use atspi::proxy::accessible::AccessibleProxy;
use atspi::proxy::action::ActionProxy;
use atspi::proxy::application::ApplicationProxy;
use atspi::proxy::component::ComponentProxy;
use atspi::proxy::editable_text::EditableTextProxy;
use atspi::proxy::value::ValueProxy;
use atspi::zbus::Connection;
use atspi::{AccessibilityConnection, CoordType, Interface, ObjectRefOwned, State};
use enigo::{Axis, Button, Coordinate, Direction, Enigo, Key, Keyboard, Mouse, Settings};

use super::computer_use_machine::{
    Action, Actors, AppIdentity, Element, Observation, Rect, decide,
};

pub fn live_actors(api_base_url: String) -> Result<Actors, String> {
    let decision_base_url = api_base_url.clone();
    Ok(Actors {
        observe: Arc::new(|target_process_name, include_screenshot| {
            observe(target_process_name, include_screenshot)
        }),
        decide: Arc::new(move |request, observation, step, last_action| {
            decide(
                &decision_base_url,
                &request,
                &observation,
                step,
                last_action,
            )
        }),
        perform: Arc::new(perform),
        settle_and_observe: Arc::new(|_, target_process_name, include_screenshot| {
            observe(target_process_name, include_screenshot)
        }),
        request_app_permission: Arc::new(|app| {
            rfd::MessageDialog::new()
                .set_title("Agent Please")
                .set_description(format!("Allow Agent Please to control {}?", app.name))
                .set_buttons(rfd::MessageButtons::OkCancel)
                .show()
                == rfd::MessageDialogResult::Ok
        }),
        last_input_tick: Arc::new(last_input_tick),
    })
}

#[derive(Clone, Debug)]
struct Node {
    name: String,
    path: String,
}

fn node(reference: ObjectRefOwned) -> Option<Node> {
    Some(Node {
        name: reference.name_as_str()?.to_string(),
        path: reference.path_as_str().to_string(),
    })
}

fn block_on<T>(future: impl Future<Output = Result<T, String>>) -> Result<T, String> {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|error| format!("Couldn't start the AT-SPI runtime: {error}"))?
        .block_on(future)
}

async fn accessible_proxy<'a>(
    connection: &'a Connection,
    node: &Node,
) -> Result<AccessibleProxy<'a>, String> {
    AccessibleProxy::builder(connection)
        .destination(node.name.clone())
        .map_err(|error| format!("The application is unavailable: {error}"))?
        .path(node.path.clone())
        .map_err(|error| format!("The control is unavailable: {error}"))?
        .build()
        .await
        .map_err(|error| format!("The control is unavailable: {error}"))
}

async fn action_proxy<'a>(
    connection: &'a Connection,
    node: &Node,
) -> Result<ActionProxy<'a>, String> {
    ActionProxy::builder(connection)
        .destination(node.name.clone())
        .map_err(|error| format!("The application is unavailable: {error}"))?
        .path(node.path.clone())
        .map_err(|error| format!("The control is unavailable: {error}"))?
        .build()
        .await
        .map_err(|error| format!("The control is unavailable: {error}"))
}

async fn value_proxy<'a>(
    connection: &'a Connection,
    node: &Node,
) -> Result<ValueProxy<'a>, String> {
    ValueProxy::builder(connection)
        .destination(node.name.clone())
        .map_err(|error| format!("The application is unavailable: {error}"))?
        .path(node.path.clone())
        .map_err(|error| format!("The control is unavailable: {error}"))?
        .build()
        .await
        .map_err(|error| format!("The control is unavailable: {error}"))
}

async fn component_proxy<'a>(
    connection: &'a Connection,
    node: &Node,
) -> Result<ComponentProxy<'a>, String> {
    ComponentProxy::builder(connection)
        .destination(node.name.clone())
        .map_err(|error| format!("The application is unavailable: {error}"))?
        .path(node.path.clone())
        .map_err(|error| format!("The control is unavailable: {error}"))?
        .build()
        .await
        .map_err(|error| format!("The control is unavailable: {error}"))
}

async fn editable_text_proxy<'a>(
    connection: &'a Connection,
    node: &Node,
) -> Result<EditableTextProxy<'a>, String> {
    EditableTextProxy::builder(connection)
        .destination(node.name.clone())
        .map_err(|error| format!("The application is unavailable: {error}"))?
        .path(node.path.clone())
        .map_err(|error| format!("The control is unavailable: {error}"))?
        .build()
        .await
        .map_err(|error| format!("The control is unavailable: {error}"))
}

async fn application_proxy<'a>(
    connection: &'a Connection,
    node: &Node,
) -> Result<ApplicationProxy<'a>, String> {
    ApplicationProxy::builder(connection)
        .destination(node.name.clone())
        .map_err(|error| format!("The application is unavailable: {error}"))?
        .path(node.path.clone())
        .map_err(|error| format!("The control is unavailable: {error}"))?
        .build()
        .await
        .map_err(|error| format!("The control is unavailable: {error}"))
}

async fn active_application(connection: &AccessibilityConnection) -> Result<Node, String> {
    let root_proxy = connection
        .root_accessible_on_registry()
        .await
        .map_err(|error| format!("Couldn't read the desktop: {error}"))?;
    let children = root_proxy
        .get_children()
        .await
        .map_err(|error| format!("Couldn't list applications: {error}"))?;
    let mut stack = children
        .into_iter()
        .filter_map(node)
        .map(|node| (node, 0usize))
        .collect::<Vec<_>>();
    let mut visited = 0usize;
    while let Some((candidate, depth)) = stack.pop() {
        visited += 1;
        if visited > 200 {
            break;
        }
        let proxy = match accessible_proxy(connection.connection(), &candidate).await {
            Ok(proxy) => proxy,
            Err(_) => continue,
        };
        let state = proxy.get_state().await.ok();
        let is_active = state
            .is_some_and(|state| state.contains(State::Active) || state.contains(State::Focused));
        if is_active {
            let application = proxy
                .get_application()
                .await
                .map_err(|error| format!("Couldn't resolve the application: {error}"))?;
            if let Some(application) = node(application) {
                return Ok(application);
            }
        }
        if depth < 4 {
            if let Ok(children) = proxy.get_children().await {
                for child in children.into_iter().filter_map(node) {
                    stack.push((child, depth + 1));
                }
            }
        }
    }
    Err("No active application is available.".to_string())
}

async fn application_identity(
    connection: &AccessibilityConnection,
    application: &Node,
) -> Result<AppIdentity, String> {
    let accessible = accessible_proxy(connection.connection(), application).await?;
    let name = accessible
        .name()
        .await
        .ok()
        .filter(|name| !name.is_empty())
        .unwrap_or_else(|| "Application".to_string());
    let process_id = match application_proxy(connection.connection(), application).await {
        Ok(proxy) => proxy.id().await.unwrap_or(0).max(0) as u32,
        Err(_) => 0,
    };
    Ok(AppIdentity { process_id, name })
}

async fn observe_async(
    target_process_name: Option<String>,
    include_screenshot: bool,
) -> Result<Observation, String> {
    let connection = AccessibilityConnection::new()
        .await
        .map_err(|error| format!("Couldn't connect to AT-SPI: {error}"))?;
    let application = active_application(&connection).await?;
    let app = application_identity(&connection, &application).await?;
    if let Some(target) = target_process_name
        && !app.name.to_lowercase().contains(&target.to_lowercase())
    {
        return Err(format!("{target} is not the active application."));
    }
    let mut elements = Vec::new();
    let mut focused_element_id = None;
    let mut stack = vec![(application.clone(), "0".to_string(), 0usize)];
    while let Some((candidate, path, depth)) = stack.pop() {
        if elements.len() >= 200 {
            break;
        }
        let proxy = match accessible_proxy(connection.connection(), &candidate).await {
            Ok(proxy) => proxy,
            Err(_) => continue,
        };
        let role = proxy.get_localized_role_name().await.unwrap_or_default();
        let title = proxy.name().await.ok().filter(|name| !name.is_empty());
        let state = proxy.get_state().await.ok();
        let is_focused = state
            .as_ref()
            .is_some_and(|state| state.contains(State::Focused));
        if is_focused {
            focused_element_id = Some(path.clone());
        }
        let interfaces = proxy.get_interfaces().await.ok();
        let mut actions = Vec::new();
        if interfaces
            .as_ref()
            .is_some_and(|interfaces| interfaces.contains(Interface::Action))
            && let Ok(action) = action_proxy(connection.connection(), &candidate).await
            && action.nactions().await.unwrap_or(0) > 0
        {
            actions.push("Invoke".to_string());
        }
        let value = if interfaces
            .as_ref()
            .is_some_and(|interfaces| interfaces.contains(Interface::Value))
        {
            if let Ok(value) = value_proxy(connection.connection(), &candidate).await {
                value
                    .current_value()
                    .await
                    .ok()
                    .map(|value| value.to_string())
                    .filter(|value| !value.is_empty())
            } else {
                None
            }
        } else {
            None
        };
        let frame = if interfaces
            .as_ref()
            .is_some_and(|interfaces| interfaces.contains(Interface::Component))
        {
            if let Ok(component) = component_proxy(connection.connection(), &candidate).await {
                component
                    .get_extents(CoordType::Screen)
                    .await
                    .ok()
                    .and_then(|(x, y, width, height)| {
                        if width <= 0 || height <= 0 {
                            None
                        } else {
                            Some(Rect {
                                x: x as f64,
                                y: y as f64,
                                width: width as f64,
                                height: height as f64,
                            })
                        }
                    })
            } else {
                None
            }
        } else {
            None
        };
        let is_secure = role.to_lowercase().contains("password");
        elements.push(Element {
            id: path.clone(),
            role,
            title,
            value: if is_secure { None } else { value },
            frame,
            actions,
            is_secure,
        });
        if depth < 16
            && let Ok(children) = proxy.get_children().await
        {
            let children = children
                .into_iter()
                .filter_map(node)
                .enumerate()
                .collect::<Vec<_>>();
            for (index, child) in children.into_iter().rev() {
                stack.push((child, format!("{path}.{index}"), depth + 1));
            }
        }
    }
    let window_title = match accessible_proxy(connection.connection(), &application).await {
        Ok(proxy) => proxy.name().await.ok().filter(|name| !name.is_empty()),
        Err(_) => None,
    };
    let screenshot_jpeg = if include_screenshot {
        capture_screenshot()
    } else {
        None
    };
    Ok(Observation {
        app,
        window_title,
        focused_element_id,
        elements,
        screenshot_jpeg,
    })
}

fn observe(
    target_process_name: Option<String>,
    include_screenshot: bool,
) -> Result<Observation, String> {
    block_on(observe_async(target_process_name, include_screenshot))
}

async fn node_at_path(
    connection: &AccessibilityConnection,
    root: &Node,
    path: &str,
) -> Result<Node, String> {
    let mut current = root.clone();
    for component in path.split('.').skip(1) {
        let index = component
            .parse::<usize>()
            .map_err(|_| "The control path is invalid.".to_string())?;
        let proxy = accessible_proxy(connection.connection(), &current).await?;
        let mut children = proxy
            .get_children()
            .await
            .map_err(|error| format!("The control is unavailable: {error}"))?
            .into_iter()
            .filter_map(node);
        current = children
            .nth(index)
            .ok_or_else(|| "The control is no longer available.".to_string())?;
    }
    Ok(current)
}

async fn perform_async(action: Action) -> Result<(), String> {
    match action {
        Action::OpenApplication { application_id } => {
            std::process::Command::new(application_id)
                .spawn()
                .map_err(|error| format!("The application could not be opened: {error}"))?;
            return Ok(());
        }
        Action::OpenUrl { url } => {
            webbrowser::open(&url)
                .map_err(|error| format!("The URL could not be opened: {error}"))?;
            return Ok(());
        }
        _ => {}
    }
    let connection = AccessibilityConnection::new()
        .await
        .map_err(|error| format!("Couldn't connect to AT-SPI: {error}"))?;
    let application = active_application(&connection).await?;
    match action {
        Action::Press { element_id } => {
            let node = node_at_path(&connection, &application, &element_id).await?;
            if let Ok(action) = action_proxy(connection.connection(), &node).await
                && action.nactions().await.unwrap_or(0) > 0
            {
                action
                    .do_action(0)
                    .await
                    .map_err(|error| format!("The control could not be invoked: {error}"))?;
            } else {
                let proxy = accessible_proxy(connection.connection(), &node).await?;
                let state = proxy.get_state().await.ok();
                if state.is_some_and(|state| state.contains(State::Focused)) {
                    let mut enigo = input_controller()?;
                    enigo
                        .key(Key::Return, Direction::Click)
                        .map_err(|error| format!("The control could not be pressed: {error}"))?;
                } else {
                    let component = component_proxy(connection.connection(), &node).await?;
                    let (x, y, width, height) = component
                        .get_extents(CoordType::Screen)
                        .await
                        .map_err(|error| format!("The control has no bounds: {error}"))?;
                    click(
                        x as f64 + width as f64 / 2.0,
                        y as f64 + height as f64 / 2.0,
                    )?;
                }
            }
        }
        Action::SetValue { element_id, value } => {
            let node = node_at_path(&connection, &application, &element_id).await?;
            if let Ok(editable_text) = editable_text_proxy(connection.connection(), &node).await {
                editable_text
                    .set_text_contents(&value)
                    .await
                    .map_err(|error| format!("The value could not be set: {error}"))?;
            } else {
                let value_proxy = value_proxy(connection.connection(), &node).await?;
                let value = value
                    .parse::<f64>()
                    .map_err(|_| "The control requires a numeric value.".to_string())?;
                value_proxy
                    .set_current_value(value)
                    .await
                    .map_err(|error| format!("The value could not be set: {error}"))?;
            }
        }
        Action::TypeText(text) => {
            input_controller()?
                .text(&text)
                .map_err(|error| format!("The text could not be entered: {error}"))?;
        }
        Action::Key { key, modifiers } => press_key(&key, &modifiers)?,
        Action::Scroll { direction, amount } => scroll(&direction, amount)?,
        Action::ClickPoint { x, y } => click(x, y)?,
        Action::Finish(_) | Action::NeedsInput(_) | Action::Escalate(_) => {}
        Action::OpenApplication { .. } | Action::OpenUrl { .. } => {}
    }
    Ok(())
}

fn perform(action: Action) -> Result<(), String> {
    block_on(perform_async(action))
}

fn input_controller() -> Result<Enigo, String> {
    Enigo::new(&Settings::default())
        .map_err(|error| format!("Couldn't control the desktop: {error}"))
}

fn click(x: f64, y: f64) -> Result<(), String> {
    let mut enigo = input_controller()?;
    enigo
        .move_mouse(x as i32, y as i32, Coordinate::Abs)
        .map_err(|error| format!("The pointer could not move: {error}"))?;
    enigo
        .button(Button::Left, Direction::Click)
        .map_err(|error| format!("The click could not be performed: {error}"))?;
    Ok(())
}

fn press_key(key: &str, modifiers: &[String]) -> Result<(), String> {
    let key = match key.to_lowercase().as_str() {
        "return" | "enter" => Key::Return,
        "tab" => Key::Tab,
        "space" => Key::Space,
        "escape" | "esc" => Key::Escape,
        "delete" | "backspace" => Key::Backspace,
        "up" => Key::UpArrow,
        "down" => Key::DownArrow,
        "left" => Key::LeftArrow,
        "right" => Key::RightArrow,
        _ => return Err("The key is not supported.".to_string()),
    };
    let modifier_keys = modifiers
        .iter()
        .filter_map(|modifier| match modifier.to_lowercase().as_str() {
            "control" | "ctrl" => Some(Key::Control),
            "shift" => Some(Key::Shift),
            "option" | "alt" => Some(Key::Alt),
            "command" | "meta" | "super" => Some(Key::Meta),
            _ => None,
        })
        .collect::<Vec<_>>();
    let mut enigo = input_controller()?;
    for modifier in &modifier_keys {
        enigo
            .key(*modifier, Direction::Press)
            .map_err(|error| format!("The key could not be pressed: {error}"))?;
    }
    enigo
        .key(key, Direction::Click)
        .map_err(|error| format!("The key could not be pressed: {error}"))?;
    for modifier in modifier_keys.iter().rev() {
        enigo
            .key(*modifier, Direction::Release)
            .map_err(|error| format!("The key could not be released: {error}"))?;
    }
    Ok(())
}

fn scroll(direction: &str, amount: i32) -> Result<(), String> {
    let (length, axis) = match direction.to_lowercase().as_str() {
        "up" => (-amount, Axis::Vertical),
        "down" => (amount, Axis::Vertical),
        "left" => (-amount, Axis::Horizontal),
        "right" => (amount, Axis::Horizontal),
        _ => (amount, Axis::Vertical),
    };
    input_controller()?
        .scroll(length, axis)
        .map_err(|error| format!("The view could not be scrolled: {error}"))?;
    Ok(())
}

fn last_input_tick() -> u32 {
    use x11rb::connection::Connection as _;
    use x11rb::protocol::screensaver::ConnectionExt as _;

    let Ok((connection, screen_number)) = x11rb::connect(None) else {
        return 0;
    };
    let root = connection.setup().roots[screen_number].root;
    connection
        .screensaver_query_info(root)
        .ok()
        .and_then(|cookie| cookie.reply().ok())
        .map(|reply| reply.ms_since_user_input)
        .unwrap_or(0)
}

fn capture_screenshot() -> Option<Vec<u8>> {
    let monitor = xcap::Monitor::all()
        .ok()?
        .into_iter()
        .find(|monitor| monitor.is_primary().unwrap_or(false))
        .or_else(|| xcap::Monitor::all().ok()?.into_iter().next())?;
    let image = monitor.capture_image().ok()?;
    let mut cursor = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(image)
        .write_to(&mut cursor, image::ImageFormat::Jpeg)
        .ok()?;
    Some(cursor.into_inner())
}
