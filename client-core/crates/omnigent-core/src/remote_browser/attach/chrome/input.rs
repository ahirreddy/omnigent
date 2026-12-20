//! Translate the native viewer's validated inputs to the Chrome runner's JSON.

use omnigent_protocol::remote_browser::{
    ClientMessage, ImeOp, KeyEvent, KeyKind, MouseButton, MouseEvent, MouseKind, NavOp, Viewport,
    modifiers,
};
use serde_json::{Value, json};

use super::{AttachOutput, AttemptId, send};

pub(in crate::remote_browser::attach) fn send_input(
    attempt: AttemptId,
    message: &ClientMessage,
    out: &mut Vec<AttachOutput>,
) {
    let body = match message {
        ClientMessage::Mouse(event) if event.kind != MouseKind::Leave => mouse(event),
        ClientMessage::Key(event) if event.kind == KeyKind::Char => {
            // Return is already carried on key down. Other text arrives after native translation.
            let Some(text) = event
                .text
                .as_deref()
                .filter(|s| !matches!(*s, "\r" | "\n" | "\t" | ""))
            else {
                return;
            };
            json!({"type":"text", "text":text})
        }
        ClientMessage::Key(event) => key(event),
        ClientMessage::Ime(event) if event.op == ImeOp::Commit => {
            json!({"type":"text","text":event.text})
        }
        ClientMessage::Nav(command) => match command.op {
            NavOp::Navigate => json!({"type":"navigate","url":command.url}),
            NavOp::Back | NavOp::Forward | NavOp::Reload => json!({"type":command.op}),
            _ => return,
        },
        ClientMessage::Resize(request) => return resize(attempt, request.viewport, out),
        _ => return,
    };
    send(attempt, &body, out);
}

pub(super) fn resize(attempt: AttemptId, page: Viewport, out: &mut Vec<AttachOutput>) {
    send(
        attempt,
        &json!({
            "type":"resize", "width": page.w.clamp(200, 3840), "height": page.h.clamp(200, 2160),
            "device_scale_factor": page.dpr.clamp(1.0, 2.0),
        }),
        out,
    );
}

const fn mask(flags: u32, bit: u32, value: u32) -> u32 {
    if flags & bit == 0 { 0 } else { value }
}

const fn modifier_mask(flags: u32) -> u32 {
    mask(flags, modifiers::ALT, 1)
        | mask(flags, modifiers::CTRL, 2)
        | mask(flags, modifiers::META, 4)
        | mask(flags, modifiers::SHIFT, 8)
}

fn mouse(event: &MouseEvent) -> Value {
    let flags = event.modifiers;
    let buttons = mask(flags, modifiers::LEFT_BUTTON, 1)
        | mask(flags, modifiers::RIGHT_BUTTON, 2)
        | mask(flags, modifiers::MIDDLE_BUTTON, 4);
    let button = event.button.as_ref().map_or("none", MouseButton::as_str);
    json!({
        "type":"mouse", "event":event.kind, "x":event.x, "y":event.y,
        "button":button, "buttons":buttons, "modifiers":modifier_mask(flags),
        "click_count":event.clicks.unwrap_or(1).min(3),
        "delta_x":event.dx.unwrap_or_default(), "delta_y":event.dy.unwrap_or_default(),
    })
}

fn key(event: &KeyEvent) -> Value {
    let down = event.kind == KeyKind::RawKeyDown;
    let mut message = json!({
        "type":"key", "event":if down { "down" } else { "up" },
        "key":event.key, "code":event.code,
        "key_code":virtual_key(&event.code),
        "modifiers":modifier_mask(event.modifiers),
    });
    if down
        && event.key == "Enter"
        && let Some(body) = message.as_object_mut()
    {
        body.insert("text".into(), json!("\r"));
    }
    message
}

// Input.dispatchKeyEvent expects Windows virtual keys, independent of the viewer's OS.
fn virtual_key(code: &str) -> u8 {
    match code {
        "Backspace" => 8,
        "Tab" => 9,
        "Enter" | "NumpadEnter" => 13,
        "ShiftLeft" | "ShiftRight" => 16,
        "ControlLeft" | "ControlRight" => 17,
        "AltLeft" | "AltRight" => 18,
        "Escape" => 27,
        "Space" => 32,
        "PageUp" => 33,
        "PageDown" => 34,
        "End" => 35,
        "Home" => 36,
        "ArrowLeft" => 37,
        "ArrowUp" => 38,
        "ArrowRight" => 39,
        "ArrowDown" => 40,
        "Insert" => 45,
        "Delete" => 46,
        "MetaLeft" => 91,
        "MetaRight" => 92,
        "Semicolon" => 186,
        "Equal" => 187,
        "Comma" => 188,
        "Minus" => 189,
        "Period" => 190,
        "Slash" => 191,
        "Backquote" => 192,
        "BracketLeft" => 219,
        "Backslash" => 220,
        "BracketRight" => 221,
        "Quote" => 222,
        _ => match code.as_bytes() {
            [b'K', b'e', b'y', letter @ b'A'..=b'Z'] => *letter,
            [b'D', b'i', b'g', b'i', b't', digit @ b'0'..=b'9'] => *digit,
            _ => code
                .strip_prefix('F')
                .and_then(|s| s.parse::<u8>().ok())
                .filter(|n| (1..=24).contains(n))
                .map_or(0, |n| 111 + n),
        },
    }
}
