//! Session-scoped Chrome stream.

use omnigent_protocol::remote_browser::{
    AttachMode, ControlState, Holder, MessageError, NavState, Owner, Viewport,
};
use serde::Deserialize;
use serde_json::{Value, json};

use super::{
    AttachConfig, AttachFailure, AttachOptions, AttachOutput, AttemptId,
    CLOSE_CONTROL_NOT_PERMITTED, CLOSE_NORMAL, CLOSE_TAB_GONE, ConnectionState, JitterSource,
    LinkError, Loss, Notice, RemoteBrowserAttach, SocketMessage, plain_resize,
};
use crate::macros::{build, choose, lut, methods, pub_enums, pub_structs};

mod input;
pub(super) use input::send_input;

pub_structs! {
    #[derive(Debug, Clone, Deserialize, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "ChromeBrowserPage"))] pub struct ChromePage { pub id: String, #[serde(default)] pub title: String, #[serde(default)] pub url: String }
    #[derive(Debug, Default, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "ChromeBrowserState"))] pub struct ChromeState { pub tab_controls: bool, pub selected: Option<String>, pub pages: Vec<ChromePage> }
    #[derive(Deserialize)] struct FrameHeader { seq: u64, width: u32, height: u32 }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "ChromeBrowserAction"))] pub enum ChromeTabAction {
        New,
        Select(#[cfg_attr(feature = "uniffi", uniffi(name = "id"))] String),
        Close(#[cfg_attr(feature = "uniffi", uniffi(name = "id"))] String),
    }
    #[derive(Deserialize)] #[serde(tag = "type", rename_all = "snake_case")] enum RunnerMessage {
        Ready { read_only: bool, #[serde(default)] tab_controls: bool },
        State { #[serde(default)] url: String, #[serde(default)] title: String, #[serde(default)] loading: bool, #[serde(default)] can_go_back: bool, #[serde(default)] can_go_forward: bool, tab_id: Option<String>, #[serde(default)] tabs: Vec<ChromePage> },
        Notice { message: String }, Profile, DesignResult, #[serde(other)] Other,
    }
}

methods! {
    fn header(bytes: &[u8]) -> Result<(FrameHeader, usize), &'static str> {
        let (length, data) = bytes.split_first_chunk::<4>().ok_or("missing frame length")?;
        let size = usize::try_from(u32::from_be_bytes(*length)).map_err(|_| "invalid frame length")?;
        if !(1..=4096).contains(&size) { return Err("invalid frame header length"); }
        let fields = serde_json::from_slice(data.get(..size).ok_or("truncated frame header")?).map_err(|_| "invalid frame header fields")?;
        Ok((fields, size + 4))
    }
    fn malformed(message: &str) -> AttachOutput {
        AttachOutput::Notice(Notice::MalformedMessage(build! { MessageError::Invalid { message_type: "chrome_browser".into(), message: message.into() } }))
    }
    fn send(attempt: AttemptId, body: &Value, out: &mut Vec<AttachOutput>) {
        out.push(build! { AttachOutput::Send { attempt, message: SocketMessage::Text(body.to_string()) } });
    }
}

impl<J: JitterSource> RemoteBrowserAttach<J> {
    methods! {
        pub fn new_chrome(config: AttachConfig, options: AttachOptions, jitter: J) -> Self => "A session Chrome viewer using the same connection lifecycle as hosted tabs." {
            build! { Self { chrome: Some(ChromeState::default()), ..Self::new(config, options, jitter) } }
        }
        pub(super) fn chrome_message(&mut self, attempt: AttemptId, message: SocketMessage, out: &mut Vec<AttachOutput>) {
            let text = lut! { message; SocketMessage::Text(t) => t; SocketMessage::Binary(b) => return self.chrome_frame(attempt, b, out); };
            let Ok(message) = serde_json::from_str::<RunnerMessage>(&text) else { out.push(malformed("invalid Chrome message")); return; };
            let Some(chrome) = &mut self.chrome else { return; };
            lut! { message;
                RunnerMessage::Ready { read_only, tab_controls } => {
                    if self.tab.mode.is_some() { return; }
                    chrome.tab_controls = tab_controls;
                    self.chrome_ready(read_only, out);
                };
                RunnerMessage::State { url, title, loading, can_go_back, can_go_forward, tab_id, tabs } => {
                    let nav = build! { NavState { title, url, loading, can_go_back, can_go_forward, progress: choose! { loading => 0.0; 1.0 }, favicon_url: None } };
                    if self.tab.nav.as_ref() != Some(&nav) || chrome.selected != tab_id || chrome.pages != tabs {
                        (chrome.selected, chrome.pages, self.tab.nav) = (tab_id, tabs, Some(nav));
                        out.push(AttachOutput::TabChanged);
                    }
                };
                RunnerMessage::Notice { message } => out.push(AttachOutput::Notice(Notice::ChromeNotice(message)));
                RunnerMessage::Profile | RunnerMessage::DesignResult => {};
                RunnerMessage::Other => out.push(AttachOutput::Notice(Notice::UnknownMessage { message_type: "chrome_browser".into() }));
            }
        }
        fn chrome_ready(&mut self, read_only: bool, out: &mut Vec<AttachOutput>) {
            let writable = !read_only && self.options.mode == AttachMode::Control;
            let mode = choose! { writable => AttachMode::Control; AttachMode::View };
            self.tab.mode = Some(mode.clone());
            self.tab.codecs = vec!["jpeg".into()];
            self.tab.control = writable.then_some(build! { ControlState { owner: Owner::User, holder: Some(Holder::This), user_id: None, handoff: None, agent: None } });
            if let Some(cur) = &mut self.attempt { cur.hello = true; }
            self.check_chrome_stream(out);
            self.set_state(ConnectionState::Attached { mode }, out);
            self.sync_chrome_viewport(out);
        }
        fn check_chrome_stream(&mut self, out: &mut Vec<AttachOutput>) {
            if self.tab.mode.is_some() && self.tab.viewport.is_some() && let Some(token) = self.watchdog_timer.take() {
                out.push(AttachOutput::CancelTimer { token });
                self.retry.on_live();
            }
        }
        fn chrome_frame(&mut self, attempt: AttemptId, mut bytes: Vec<u8>, out: &mut Vec<AttachOutput>) {
            let (FrameHeader { seq, width, height }, offset) = lut! { header(&bytes); Ok(h) => h; Err(r) => { out.push(malformed(r)); return; }; };
            send(attempt, &json!({"type":"frame_ack","seq":seq}), out);
            if !(1..=16384).contains(&width) || !(1..=16384).contains(&height) || !bytes.get(offset..).is_some_and(|d| d.starts_with(&[0xff, 0xd8])) {
                out.push(malformed("invalid Chrome frame dimensions or image"));
                return;
            }
            if let Some(cur) = &mut self.attempt {
                if cur.chrome_sequence.is_some_and(|last| seq <= last) { return; }
                cur.chrome_sequence = Some(seq);
            }
            let viewport = build! { Viewport { w: width, h: height, dpr: 1.0 } };
            if self.tab.viewport != Some(viewport) {
                self.tab.viewport = Some(viewport);
                self.check_chrome_stream(out);
                out.push(AttachOutput::TabChanged);
            }
            bytes.drain(..offset);
            out.push(build! { AttachOutput::ChromeFrame { width, height, jpeg: bytes } });
        }
        pub(super) fn sync_chrome_viewport(&mut self, out: &mut Vec<AttachOutput>) {
            let (Some(attempt), Some(desired)) = (self.attempt.as_ref().filter(|a| a.hello), &self.desired_viewport) else { return; };
            let request = plain_resize(desired.viewport);
            if self.sent_viewport.as_ref() != Some(&request) {
                input::resize(attempt.id, desired.viewport, out);
                self.sent_viewport = Some(request);
            }
        }
        pub(super) fn chrome_action(&mut self, now_ms: u64, action: ChromeTabAction, out: &mut Vec<AttachOutput>) {
            let (Some(chrome), Ok(attempt)) = (&self.chrome, self.gate(true)) else { return; };
            let known = |id: &str| chrome.pages.iter().any(|p| p.id == id);
            let message = lut! { action;
                ChromeTabAction::New if chrome.tab_controls => json!({"type":"new_tab"});
                ChromeTabAction::Select(id) if known(&id) => json!({"type":"select_tab","id":id});
                ChromeTabAction::Close(id) if chrome.tab_controls && known(&id) => json!({"type":"close_tab","id":id});
                _ => return;
            };
            self.flush_input(now_ms, attempt, out);
            send(attempt, &message, out);
        }
        pub(super) fn chrome_close(&self, code: u16, reason: &str) -> Option<Loss> {
            let detail = lut! { code;
                CLOSE_CONTROL_NOT_PERMITTED => "Only the session owner can open Chrome.";
                CLOSE_TAB_GONE => "Enable Chrome on this session’s host, then try again.";
                4460 => "The sandbox needs Chrome and a compatible Omnigent runner.";
                4461 => "Check sandbox CLI access on the Mac, then retry.";
                4462 => "Open one of your own running sandbox sessions, then retry.";
                4463 => "Couldn’t start Chrome over SSH. Check the Mac’s connection and retry.";
                CLOSE_NORMAL if !self.attempt.as_ref().is_some_and(|a| a.hello) => "This session’s runner does not support Chrome. Update the runner and try again.";
                CLOSE_NORMAL | 4405 | 4409 | 4410 | 4502 | 4503 => return Some(Loss::Retry(build! { LinkError::SocketClosed { code, reason: reason.into() } }));
                _ => return None;
            };
            Some(Loss::Fail(AttachFailure::ServerError { reason: detail.into() }))
        }
    }
}
