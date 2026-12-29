use std::future::Future;
use std::sync::{Arc, Mutex};

use ashpd::desktop::remote_desktop::{
    Axis as PortalAxis, DeviceType, KeyState, NotifyKeyboardKeysymOptions,
    NotifyPointerAxisDiscreteOptions, NotifyPointerButtonOptions,
    NotifyPointerMotionAbsoluteOptions, RemoteDesktop, SelectDevicesOptions,
};
use ashpd::desktop::screencast::{Screencast, SelectSourcesOptions, SourceType};
use ashpd::desktop::screenshot::Screenshot;
use ashpd::desktop::{PersistMode, Session};
use atspi::proxy::accessible::AccessibleProxy;
use atspi::proxy::action::ActionProxy;
use atspi::proxy::application::ApplicationProxy;
use atspi::proxy::component::ComponentProxy;
use atspi::proxy::editable_text::EditableTextProxy;
use atspi::proxy::value::ValueProxy;
use atspi::zbus::Connection;
use atspi::{AccessibilityConnection, CoordType, Interface, ObjectRefOwned, State};

use super::computer_use_machine::{
    Action, Actors, AppIdentity, Element, Observation, Rect, decide_with_vision,
};
use super::vision::VisionClient;

struct PortalSession {
    remote_desktop: RemoteDesktop,
    session: Session<RemoteDesktop>,
    _screencast: Screencast,
    stream_id: u32,
    stream_position: (i32, i32),
    stream_size: (i32, i32),
}

static PORTAL_SESSION: Mutex<Option<PortalSession>> = Mutex::new(None);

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
        last_input_tick: Arc::new(|| 0),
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
        .map_err(|error| format!("Couldn't start the desktop runtime: {error}"))?
        .block_on(future)
}

async fn create_portal_session() -> Result<PortalSession, String> {
    let remote_desktop = RemoteDesktop::new()
        .await
        .map_err(|error| format!("Couldn't connect to the remote desktop portal: {error}"))?;
    let screencast = Screencast::new()
        .await
        .map_err(|error| format!("Couldn't connect to the screencast portal: {error}"))?;
    let session = remote_desktop
        .create_session(Default::default())
        .await
        .map_err(|error| format!("Couldn't create a desktop session: {error}"))?;
    remote_desktop
        .select_devices(
            &session,
            SelectDevicesOptions::default().set_devices(DeviceType::KEYBOARD | DeviceType::POINTER),
        )
        .await
        .map_err(|error| format!("Couldn't request desktop input access: {error}"))?;
    screencast
        .select_sources(
            &session,
            SelectSourcesOptions::default()
                .set_sources(SourceType::MONITOR)
                .set_multiple(false)
                .set_persist_mode(PersistMode::DoNot),
        )
        .await
        .map_err(|error| format!("Couldn't request screen access: {error}"))?;
    let response = remote_desktop
        .start(&session, None, Default::default())
        .await
        .map_err(|error| format!("Couldn't start the desktop session: {error}"))?
        .response()
        .map_err(|error| format!("Desktop access was not granted: {error}"))?;
    let stream = response
        .streams()
        .first()
        .ok_or_else(|| "The desktop session did not provide a screen.".to_string())?;
    Ok(PortalSession {
        remote_desktop,
        session,
        _screencast: screencast,
        stream_id: stream.pipe_wire_node_id(),
        stream_position: stream.position().unwrap_or((0, 0)),
        stream_size: stream.size().unwrap_or((1920, 1080)),
    })
}

async fn with_portal_session<T>(
    action: impl for<'a> FnOnce(
        &'a PortalSession,
    ) -> std::pin::Pin<Box<dyn Future<Output = Result<T, String>> + 'a>>,
) -> Result<T, String> {
    {
        let mut session = PORTAL_SESSION
            .lock()
            .map_err(|_| "The desktop session is unavailable.".to_string())?;
        if session.is_none() {
            *session = Some(create_portal_session().await?);
        }
    }
    let session = PORTAL_SESSION
        .lock()
        .map_err(|_| "The desktop session is unavailable.".to_string())?;
    let session = session
        .as_ref()
        .ok_or_else(|| "The desktop session is unavailable.".to_string())?;
    action(session).await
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
    let screenshot = if include_screenshot {
        capture_screenshot().await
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
                let component = component_proxy(connection.connection(), &node).await?;
                let (x, y, width, height) = component
                    .get_extents(CoordType::Screen)
                    .await
                    .map_err(|error| format!("The control has no bounds: {error}"))?;
                click(
                    x as f64 + width as f64 / 2.0,
                    y as f64 + height as f64 / 2.0,
                )
                .await?;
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
        Action::TypeText(text) => type_text(&text).await?,
        Action::Key { key, modifiers } => press_key(&key, &modifiers).await?,
        Action::Scroll { direction, amount } => scroll(&direction, amount).await?,
        Action::ClickPoint { x, y } => click(x, y).await?,
        Action::Finish(_) | Action::NeedsInput(_) | Action::Escalate(_) => {}
        Action::OpenApplication { .. } | Action::OpenUrl { .. } => {}
    }
    Ok(())
}

fn perform(action: Action) -> Result<(), String> {
    block_on(perform_async(action))
}

async fn click(x: f64, y: f64) -> Result<(), String> {
    with_portal_session(|session| {
        Box::pin(async move {
            let x = (x - session.stream_position.0 as f64).clamp(0.0, session.stream_size.0 as f64);
            let y = (y - session.stream_position.1 as f64).clamp(0.0, session.stream_size.1 as f64);
            session
                .remote_desktop
                .notify_pointer_motion_absolute(
                    &session.session,
                    session.stream_id,
                    x,
                    y,
                    NotifyPointerMotionAbsoluteOptions::default(),
                )
                .await
                .map_err(|error| format!("The pointer could not move: {error}"))?;
            session
                .remote_desktop
                .notify_pointer_button(
                    &session.session,
                    0x110,
                    KeyState::Pressed,
                    NotifyPointerButtonOptions::default(),
                )
                .await
                .map_err(|error| format!("The click could not be performed: {error}"))?;
            session
                .remote_desktop
                .notify_pointer_button(
                    &session.session,
                    0x110,
                    KeyState::Released,
                    NotifyPointerButtonOptions::default(),
                )
                .await
                .map_err(|error| format!("The click could not be performed: {error}"))?;
            Ok(())
        })
    })
    .await
}

async fn tap_keysym(session: &PortalSession, keysym: i32) -> Result<(), String> {
    session
        .remote_desktop
        .notify_keyboard_keysym(
            &session.session,
            keysym,
            KeyState::Pressed,
            NotifyKeyboardKeysymOptions::default(),
        )
        .await
        .map_err(|error| format!("The key could not be pressed: {error}"))?;
    session
        .remote_desktop
        .notify_keyboard_keysym(
            &session.session,
            keysym,
            KeyState::Released,
            NotifyKeyboardKeysymOptions::default(),
        )
        .await
        .map_err(|error| format!("The key could not be released: {error}"))?;
    Ok(())
}

async fn press_key(key: &str, modifiers: &[String]) -> Result<(), String> {
    let key = match key.to_lowercase().as_str() {
        "return" | "enter" => 0xff0d,
        "tab" => 0xff09,
        "space" => 0x20,
        "escape" | "esc" => 0xff1b,
        "delete" | "backspace" => 0xff08,
        "up" => 0xff52,
        "down" => 0xff54,
        "left" => 0xff51,
        "right" => 0xff53,
        _ => return Err("The key is not supported.".to_string()),
    };
    let modifier_keys = modifiers
        .iter()
        .filter_map(|modifier| match modifier.to_lowercase().as_str() {
            "control" | "ctrl" => Some(0xffe3),
            "shift" => Some(0xffe1),
            "option" | "alt" => Some(0xffe9),
            "command" | "meta" | "super" => Some(0xffeb),
            _ => None,
        })
        .collect::<Vec<_>>();
    with_portal_session(|session| {
        Box::pin(async move {
            for modifier in &modifier_keys {
                session
                    .remote_desktop
                    .notify_keyboard_keysym(
                        &session.session,
                        *modifier,
                        KeyState::Pressed,
                        NotifyKeyboardKeysymOptions::default(),
                    )
                    .await
                    .map_err(|error| format!("The key could not be pressed: {error}"))?;
            }
            tap_keysym(session, key).await?;
            for modifier in modifier_keys.iter().rev() {
                session
                    .remote_desktop
                    .notify_keyboard_keysym(
                        &session.session,
                        *modifier,
                        KeyState::Released,
                        NotifyKeyboardKeysymOptions::default(),
                    )
                    .await
                    .map_err(|error| format!("The key could not be released: {error}"))?;
            }
            Ok(())
        })
    })
    .await
}

async fn type_text(text: &str) -> Result<(), String> {
    let text = text.to_string();
    with_portal_session(|session| {
        Box::pin(async move {
            for character in text.chars() {
                let codepoint = character as u32;
                let keysym = if codepoint <= 0xff {
                    codepoint as i32
                } else {
                    (0x0100_0000 | codepoint) as i32
                };
                tap_keysym(session, keysym).await?;
            }
            Ok(())
        })
    })
    .await
}

async fn scroll(direction: &str, amount: i32) -> Result<(), String> {
    let (axis, steps) = match direction.to_lowercase().as_str() {
        "up" => (PortalAxis::Vertical, amount),
        "down" => (PortalAxis::Vertical, -amount),
        "left" => (PortalAxis::Horizontal, amount),
        "right" => (PortalAxis::Horizontal, -amount),
        _ => (PortalAxis::Vertical, -amount),
    };
    with_portal_session(|session| {
        Box::pin(async move {
            session
                .remote_desktop
                .notify_pointer_axis_discrete(
                    &session.session,
                    axis,
                    steps,
                    NotifyPointerAxisDiscreteOptions::default(),
                )
                .await
                .map_err(|error| format!("The view could not be scrolled: {error}"))?;
            Ok(())
        })
    })
    .await
}

async fn capture_screenshot() -> Option<(Vec<u8>, u32, u32)> {
    let request = Screenshot::request().interactive(false).send().await.ok()?;
    let screenshot = request.response().ok()?;
    let uri = screenshot.uri().to_string();
    let path = url::Url::parse(&uri).ok()?.to_file_path().ok()?;
    let bytes = std::fs::read(path).ok()?;
    let image = image::load_from_memory(&bytes).ok()?;
    let width = image.width();
    let height = image.height();
    let mut cursor = std::io::Cursor::new(Vec::new());
    image.write_to(&mut cursor, image::ImageFormat::Jpeg).ok()?;
    Some((cursor.into_inner(), width, height))
}
