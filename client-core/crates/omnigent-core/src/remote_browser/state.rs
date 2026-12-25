//! Tab state kept current from host messages.

use crate::macros::{build, choose, fmt, lut, methods, pub_consts, pub_structs, table};
use omnigent_protocol::remote_browser::{
    AttachMode, ControlState, CursorUpdate, DialogOpened, Holder, HostHello, HostMessage,
    MobileEmulation, NavState, Owner, ScrollMetrics, SelectionState, Settings, Stats,
    TabClosedReason, TextInputMode, TextInputUpdate, Viewport, ViewportScope,
};

pub_consts! {
    pub const KNOWN_CURSORS: [&str; 27] = table! {
        "default", "pointer", "text", "crosshair", "wait", "progress", "help", "move", "not-allowed",
        "grab", "grabbing", "none", "ew-resize", "ns-resize", "nesw-resize", "nwse-resize",
        "col-resize", "row-resize", "zoom-in", "zoom-out", "copy", "alias", "cell", "context-menu",
        "vertical-text", "all-scroll", "custom"
    } => "The CSS cursor keywords of protocol v1.";
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] pub struct TabState {
        pub profile: Option<String>, pub host_version: Option<String>, pub mode: Option<AttachMode>,
        pub features: Vec<String>, pub codecs: Vec<String>, pub nav: Option<NavState>,
        pub control: Option<ControlState>, pub cursor: CursorUpdate, pub text_input: TextInputUpdate,
        pub viewport: Option<Viewport>, pub viewport_scope: ViewportScope, pub mobile: MobileEmulation,
        pub agent_viewport: Option<Viewport>, pub selection: Option<SelectionState>,
        pub scroll: Option<ScrollMetrics>, pub settings: Option<Settings>, pub stats: Option<Stats>,
        pub dialogs: Vec<DialogOpened>, pub closed: Option<TabClosedReason>,
    }
    #[derive(Debug, Clone, PartialEq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "RemoteCursorImage"))] pub struct CursorImage { pub png: Vec<u8>, pub hotspot_x: f64, pub hotspot_y: f64, pub scale: f64 }
}

impl Default for TabState {
    fn default() -> Self {
        build! { Self {
            profile: None, host_version: None, mode: None, features: Vec::new(), codecs: Vec::new(),
            nav: None, control: None, cursor: build! { CursorUpdate { cursor: "default".to_owned(), custom: None } },
            text_input: build! { TextInputUpdate { mode: TextInputMode::None, caret_rect: None } },
            viewport: None, viewport_scope: ViewportScope::Tab, mobile: MobileEmulation::Off,
            agent_viewport: None, selection: None, scroll: None, settings: None, stats: None,
            dialogs: Vec::new(), closed: None,
        } }
    }
}

impl TabState {
    methods! {
        pub fn apply_hello(&mut self, hello: &HostHello) => "Applies `hello`." {
            (self.profile, self.host_version, self.mode) = (Some(hello.profile.clone()), Some(hello.host_version.clone()), Some(hello.mode.clone()));
            self.features.clone_from(&hello.features);
            self.codecs.clone_from(&hello.codecs);
            (self.viewport, self.viewport_scope, self.mobile, self.agent_viewport, self.selection, self.scroll) = (Some(hello.viewport), ViewportScope::Tab, MobileEmulation::Off, None, None, None);
            (self.control, self.settings) = (Some(hello.control.clone()), Some(hello.settings.clone()));
            self.dialogs.clear();
        }
        pub fn apply(&mut self, message: &HostMessage) -> bool => "Applies one host message; returns whether visible state changed." {
            let before = self.clone();
            lut! { message;
                HostMessage::Hello(h) => self.apply_hello(h);
                HostMessage::Nav(n) => self.nav = Some(n.clone());
                HostMessage::Cursor(c) => self.cursor = c.clone();
                HostMessage::TextInput(i) => self.text_input = i.clone();
                HostMessage::Control(u) => self.control = Some(u.state.clone());
                HostMessage::Dialog(d) => { self.dialogs.retain(|o| o.id != d.id); self.dialogs.push(d.clone()); };
                HostMessage::DialogClosed { id } => self.dialogs.retain(|o| &o.id != id);
                HostMessage::Viewport(u) => {
                    self.viewport = Some(u.viewport);
                    self.viewport_scope = u.scope.clone().unwrap_or(ViewportScope::Tab);
                    self.mobile = u.mobile.clone().unwrap_or(MobileEmulation::Off);
                    self.agent_viewport = u.agent;
                };
                HostMessage::Selection(s) => self.selection = Some(*s);
                HostMessage::Scroll(s) => self.scroll = Some(*s);
                HostMessage::Settings(s) => self.settings = Some(s.clone());
                HostMessage::Stats(s) => self.stats = Some(s.clone());
                HostMessage::TabClosed { reason } => self.closed = Some(reason.clone());
                HostMessage::Pong { .. } | HostMessage::Error(_) | HostMessage::Clipboard(_) | HostMessage::Unknown { .. } => {};
            }
            *self != before
        }
        #[must_use] pub fn has_feature(&self, feature: &str) -> bool => "Whether host announced `feature`." { self.features.iter().any(|f| f == feature) }
        #[must_use] pub fn holds_control(&self) -> bool => "Whether this connection holds user control." {
            self.control.as_ref().is_some_and(|c| c.owner == Owner::User && c.holder == Some(Holder::This))
        }
        #[must_use] pub fn in_grace_period(&self) -> bool => "Whether user owns tab with no active holder." {
            self.control.as_ref().is_some_and(|c| c.owner == Owner::User && c.holder.is_none())
        }
        #[must_use] pub fn cursor_keyword(&self) -> &str => "CSS cursor to draw; unknown draws as `default`." {
            let c = self.cursor.cursor.as_str();
            choose! { KNOWN_CURSORS.contains(&c) => c; "default" }
        }
        pub const fn reset_connection(&mut self) => "Forgets per-connection data before reconnect." { self.stats = None; }
        #[must_use] pub fn custom_cursor(&self) -> Option<Result<CursorImage, String>> => "Decoded custom cursor image." {
            use base64::Engine;
            let c = self.cursor.custom.as_ref()?;
            Some(base64::engine::general_purpose::STANDARD.decode(&c.png_base64)
                .map(|png| build! { CursorImage { png, hotspot_x: c.hotspot_x, hotspot_y: c.hotspot_y, scale: c.scale } })
                .map_err(|e| fmt! { "the custom cursor image is not base64: {e}" }))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::remote_browser::test_support::message_text;
    use crate::testing::{asserts, eqs};
    fn host(name: &str) -> HostMessage {
        HostMessage::decode(&message_text(&format!("host_to_client/{name}"))).unwrap()
    }
    #[test]
    fn applies_every_fixture_message() {
        let mut s = TabState::default();
        asserts! {
            s.apply(&host("hello")); s.profile.as_deref() == Some("default"); !s.holds_control();
            s.apply(&host("nav")); !s.apply(&host("nav"));
            s.apply(&host("control_user_this")); s.holds_control();
            s.apply(&host("control_grace")); s.in_grace_period();
            s.apply(&host("cursor_custom")); s.custom_cursor().unwrap().unwrap().png.starts_with(b"\x89PNG");
            s.apply(&host("cursor_unknown")); s.custom_cursor().is_none(); s.cursor_keyword() == "default";
            s.apply(&host("cursor")); s.cursor_keyword() == "pointer";
            s.apply(&host("text_input")); s.text_input.mode == TextInputMode::Email;
            s.apply(&host("dialog")); s.apply(&host("dialog_alert")); s.dialogs.len() == 2;
            s.apply(&host("dialog_closed")); s.dialogs[0].id == "dlg_2";
            s.apply(&host("viewport")); s.viewport.unwrap().w == 1440;
            s.apply(&host("viewport_control_v1_1")); s.viewport_scope == ViewportScope::Control;
            s.mobile == MobileEmulation::Layout; s.agent_viewport.unwrap().w == 1280;
            s.apply(&host("viewport")); s.viewport_scope == ViewportScope::Tab; s.agent_viewport.is_none();
            s.apply(&host("selection_v1_1")); s.selection.unwrap().length == 11;
            s.apply(&host("scroll_v1_1")); s.scroll.is_some();
            !s.apply(&host("clipboard_v1_1")); !s.has_feature("edit");
            s.apply(&host("hello_v1_1")); s.has_feature("edit") && s.scroll.is_none();
            s.apply(&host("settings")); s.apply(&host("stats"));
        }
        s.reset_connection();
        asserts! { s.stats.is_none(); !s.apply(&host("pong")); !s.apply(&host("unknown_type")); s.apply(&host("tab_closed")); }
        eqs! { s.closed => Some(TabClosedReason::Crashed); }
    }
}
