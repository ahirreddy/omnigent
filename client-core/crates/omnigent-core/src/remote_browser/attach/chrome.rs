//! Session-scoped Chrome stream. The runner sends state and independent JPEGs,
//! including state before ready. A static page can then stay silent indefinitely.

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

mod input;
pub(super) use input::send_input;

/// A page advertised by the current runner.
#[derive(Debug, Clone, Deserialize, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "ChromeBrowserPage"))]
pub struct ChromePage {
    /// Opaque page identifier.
    pub id: String,
    /// Document title.
    #[serde(default)]
    pub title: String,
    /// Page address.
    #[serde(default)]
    pub url: String,
}

/// The host's page list and capabilities for this connection.
#[derive(Debug, Default, Clone, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "ChromeBrowserState"))]
pub struct ChromeState {
    /// Whether this runner understands new and close.
    pub tab_controls: bool,
    /// Currently shown page.
    pub selected: Option<String>,
    /// Pages belonging to the session.
    pub pages: Vec<ChromePage>,
}

/// A user action on the host's pages.
#[derive(Debug, Clone, PartialEq, Eq)]
#[cfg_attr(
    feature = "uniffi",
    derive(uniffi::Enum),
    uniffi(name = "ChromeBrowserAction")
)]
pub enum ChromeTabAction {
    /// Create and show a blank page.
    New,
    /// Show a page from the latest state.
    Select(#[cfg_attr(feature = "uniffi", uniffi(name = "id"))] String),
    /// Close a page from the latest state.
    Close(#[cfg_attr(feature = "uniffi", uniffi(name = "id"))] String),
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum RunnerMessage {
    Ready {
        read_only: bool,
        #[serde(default)]
        tab_controls: bool,
    },
    State {
        #[serde(default)]
        url: String,
        #[serde(default)]
        title: String,
        #[serde(default)]
        loading: bool,
        #[serde(default)]
        can_go_back: bool,
        #[serde(default)]
        can_go_forward: bool,
        tab_id: Option<String>,
        #[serde(default)]
        tabs: Vec<ChromePage>,
    },
    Notice {
        message: String,
    },
    // Profile export and design requests have no native viewer controls.
    Profile,
    DesignResult,
    #[serde(other)]
    Other,
}

#[derive(Deserialize)]
struct FrameHeader {
    seq: u64,
    width: u32,
    height: u32,
}

fn header(bytes: &[u8]) -> Result<(FrameHeader, usize), &'static str> {
    let (length, data) = bytes
        .split_first_chunk::<4>()
        .ok_or("missing frame length")?;
    let size = usize::try_from(u32::from_be_bytes(*length)).map_err(|_| "invalid frame length")?;
    if !(1..=4096).contains(&size) {
        return Err("invalid frame header length");
    }
    let data = data.get(..size).ok_or("truncated frame header")?;
    let fields = serde_json::from_slice(data).map_err(|_| "invalid frame header fields")?;
    Ok((fields, size + 4))
}

fn malformed(message: &str) -> AttachOutput {
    AttachOutput::Notice(Notice::MalformedMessage(MessageError::Invalid {
        message_type: "chrome_browser".into(),
        message: message.into(),
    }))
}

fn send(attempt: AttemptId, body: &Value, out: &mut Vec<AttachOutput>) {
    out.push(AttachOutput::Send {
        attempt,
        message: SocketMessage::Text(body.to_string()),
    });
}

impl<J: JitterSource> RemoteBrowserAttach<J> {
    /// A session Chrome viewer using the same connection lifecycle as hosted tabs.
    pub fn new_chrome(config: AttachConfig, options: AttachOptions, jitter: J) -> Self {
        Self {
            chrome: Some(ChromeState::default()),
            ..Self::new(config, options, jitter)
        }
    }

    pub(super) fn chrome_message(
        &mut self,
        attempt: AttemptId,
        message: SocketMessage,
        out: &mut Vec<AttachOutput>,
    ) {
        let text = match message {
            SocketMessage::Text(text) => text,
            SocketMessage::Binary(bytes) => return self.chrome_frame(attempt, bytes, out),
        };
        let Ok(message) = serde_json::from_str::<RunnerMessage>(&text) else {
            out.push(malformed("invalid Chrome message"));
            return;
        };
        let Some(chrome) = &mut self.chrome else {
            return;
        };
        match message {
            RunnerMessage::Ready {
                read_only,
                tab_controls,
            } => {
                if self.tab.mode.is_some() {
                    return;
                }
                chrome.tab_controls = tab_controls;
                self.chrome_ready(read_only, out);
            }
            RunnerMessage::State {
                url,
                title,
                loading,
                can_go_back,
                can_go_forward,
                tab_id,
                tabs,
            } => {
                let nav = NavState {
                    title,
                    url,
                    loading,
                    can_go_back,
                    can_go_forward,
                    progress: if loading { 0.0 } else { 1.0 },
                    favicon_url: None,
                };
                if self.tab.nav.as_ref() != Some(&nav)
                    || chrome.selected != tab_id
                    || chrome.pages != tabs
                {
                    chrome.selected = tab_id;
                    chrome.pages = tabs;
                    self.tab.nav = Some(nav);
                    out.push(AttachOutput::TabChanged);
                }
            }
            RunnerMessage::Notice { message } => {
                out.push(AttachOutput::Notice(Notice::ChromeNotice(message)));
            }
            RunnerMessage::Profile | RunnerMessage::DesignResult => {}
            RunnerMessage::Other => out.push(AttachOutput::Notice(Notice::UnknownMessage {
                message_type: "chrome_browser".into(),
            })),
        }
    }

    fn chrome_ready(&mut self, read_only: bool, out: &mut Vec<AttachOutput>) {
        let writable = !read_only && self.options.mode == AttachMode::Control;
        let mode = if writable {
            AttachMode::Control
        } else {
            AttachMode::View
        };
        self.tab.mode = Some(mode.clone());
        self.tab.codecs = vec!["jpeg".into()];
        self.tab.control = writable.then_some(ControlState {
            owner: Owner::User,
            holder: Some(Holder::This),
            user_id: None,
            handoff: None,
            agent: None,
        });
        if let Some(current) = &mut self.attempt {
            current.hello = true;
        }
        self.check_chrome_stream(out);
        self.set_state(ConnectionState::Attached { mode }, out);
        self.sync_chrome_viewport(out);
    }

    // Keep the startup deadline until the first picture. A static page may then be silent.
    fn check_chrome_stream(&mut self, out: &mut Vec<AttachOutput>) {
        if self.tab.mode.is_some()
            && self.tab.viewport.is_some()
            && let Some(token) = self.watchdog_timer.take()
        {
            out.push(AttachOutput::CancelTimer { token });
            self.retry.on_live();
        }
    }

    fn chrome_frame(
        &mut self,
        attempt: AttemptId,
        mut bytes: Vec<u8>,
        out: &mut Vec<AttachOutput>,
    ) {
        let (FrameHeader { seq, width, height }, offset) = match header(&bytes) {
            Ok(header) => header,
            Err(reason) => {
                out.push(malformed(reason));
                return;
            }
        };
        // Free the runner's two-frame window even if this image must be dropped.
        send(attempt, &json!({"type":"frame_ack","seq":seq}), out);
        if !(1..=16384).contains(&width)
            || !(1..=16384).contains(&height)
            || !bytes
                .get(offset..)
                .is_some_and(|data| data.starts_with(&[0xff, 0xd8]))
        {
            out.push(malformed("invalid Chrome frame dimensions or image"));
            return;
        }
        if let Some(current) = &mut self.attempt {
            if current.chrome_sequence.is_some_and(|last| seq <= last) {
                return;
            }
            current.chrome_sequence = Some(seq);
        }
        let viewport = Viewport {
            w: width,
            h: height,
            dpr: 1.0,
        };
        if self.tab.viewport != Some(viewport) {
            self.tab.viewport = Some(viewport);
            self.check_chrome_stream(out);
            out.push(AttachOutput::TabChanged);
        }
        bytes.drain(..offset);
        out.push(AttachOutput::ChromeFrame {
            width,
            height,
            jpeg: bytes,
        });
    }

    pub(super) fn sync_chrome_viewport(&mut self, out: &mut Vec<AttachOutput>) {
        let Some(attempt) = self.attempt.as_ref().filter(|attempt| attempt.hello) else {
            return;
        };
        let Some(desired) = &self.desired_viewport else {
            return;
        };
        let request = plain_resize(desired.viewport);
        if self.sent_viewport.as_ref() != Some(&request) {
            input::resize(attempt.id, desired.viewport, out);
            self.sent_viewport = Some(request);
        }
    }

    pub(super) fn chrome_action(
        &mut self,
        now_ms: u64,
        action: ChromeTabAction,
        out: &mut Vec<AttachOutput>,
    ) {
        let (Some(chrome), Ok(attempt)) = (&self.chrome, self.gate(true)) else {
            return;
        };
        let known = |id: &str| chrome.pages.iter().any(|page| page.id == id);
        let message = match action {
            ChromeTabAction::New if chrome.tab_controls => json!({"type":"new_tab"}),
            ChromeTabAction::Select(id) if known(&id) => json!({"type":"select_tab","id":id}),
            ChromeTabAction::Close(id) if chrome.tab_controls && known(&id) => {
                json!({"type":"close_tab","id":id})
            }
            _ => return,
        };
        self.flush_input(now_ms, attempt, out);
        send(attempt, &message, out);
    }

    pub(super) fn chrome_close(&self, code: u16, reason: &str) -> Option<Loss> {
        let detail = match code {
            CLOSE_CONTROL_NOT_PERMITTED => "Only the session owner can open Chrome.",
            CLOSE_TAB_GONE => "Enable Chrome on this session’s host, then try again.",
            4460 => "The sandbox needs Chrome and a compatible Omnigent runner.",
            4461 => "Check sandbox CLI access on the Mac, then retry.",
            4462 => "Open one of your own running sandbox sessions, then retry.",
            4463 => "Couldn’t start Chrome over SSH. Check the Mac’s connection and retry.",
            CLOSE_NORMAL if !self.attempt.as_ref().is_some_and(|attempt| attempt.hello) => {
                "This session’s runner does not support Chrome. Update the runner and try again."
            }
            CLOSE_NORMAL | 4405 | 4409 | 4410 | 4502 | 4503 => {
                return Some(Loss::Retry(LinkError::SocketClosed {
                    code,
                    reason: reason.into(),
                }));
            }
            _ => return None,
        };
        Some(Loss::Fail(AttachFailure::ServerError {
            reason: detail.into(),
        }))
    }
}
