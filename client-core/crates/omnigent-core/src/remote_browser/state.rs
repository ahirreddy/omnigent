//! The tab state one attach knows: navigation, control, cursor, text input, viewport, settings, stats and open dialogs, kept current from host messages.

use crate::macros::{pub_structs, table};
use omnigent_protocol::remote_browser::{
    AttachMode, ControlState, CursorUpdate, DialogOpened, Holder, HostHello, HostMessage,
    MobileEmulation, NavState, Owner, ScrollMetrics, SelectionState, Settings, Stats,
    TabClosedReason, TextInputMode, TextInputUpdate, Viewport, ViewportScope,
};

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
        Self {
            profile: None,
            host_version: None,
            mode: None,
            features: Vec::new(),
            codecs: Vec::new(),
            nav: None,
            control: None,
            cursor: CursorUpdate {
                cursor: "default".to_owned(),
                custom: None,
            },
            text_input: TextInputUpdate {
                mode: TextInputMode::None,
                caret_rect: None,
            },
            viewport: None,
            viewport_scope: ViewportScope::Tab,
            mobile: MobileEmulation::Off,
            agent_viewport: None,
            selection: None,
            scroll: None,
            settings: None,
            stats: None,
            dialogs: Vec::new(),
            closed: None,
        }
    }
}

impl TabState {
    /// Applies `hello`.
    pub fn apply_hello(&mut self, hello: &HostHello) {
        self.profile = Some(hello.profile.clone());
        self.host_version = Some(hello.host_version.clone());
        self.mode = Some(hello.mode.clone());
        self.features.clone_from(&hello.features);
        self.codecs.clone_from(&hello.codecs);
        self.viewport = Some(hello.viewport);
        // The `viewport` message right after setup carries the v1.1 fields.
        self.viewport_scope = ViewportScope::Tab;
        self.mobile = MobileEmulation::Off;
        self.agent_viewport = None;
        self.selection = None;
        self.scroll = None;
        self.control = Some(hello.control.clone());
        self.settings = Some(hello.settings.clone());
        // Dialogs are re-sent after setup on every connection.
        self.dialogs.clear();
    }

    /// Applies one host message. Returns whether anything visible changed.
    pub fn apply(&mut self, message: &HostMessage) -> bool {
        let before = self.clone();
        match message {
            HostMessage::Hello(hello) => self.apply_hello(hello),
            HostMessage::Nav(nav) => self.nav = Some(nav.clone()),
            HostMessage::Cursor(cursor) => self.cursor = cursor.clone(),
            HostMessage::TextInput(input) => self.text_input = input.clone(),
            HostMessage::Control(update) => self.control = Some(update.state.clone()),
            HostMessage::Dialog(dialog) => {
                self.dialogs.retain(|open| open.id != dialog.id);
                self.dialogs.push(dialog.clone());
            }
            HostMessage::DialogClosed { id } => self.dialogs.retain(|open| &open.id != id),
            HostMessage::Viewport(update) => {
                self.viewport = Some(update.viewport);
                self.viewport_scope = update.scope.clone().unwrap_or(ViewportScope::Tab);
                self.mobile = update.mobile.clone().unwrap_or(MobileEmulation::Off);
                self.agent_viewport = update.agent;
            }
            HostMessage::Selection(selection) => self.selection = Some(*selection),
            HostMessage::Scroll(scroll) => self.scroll = Some(*scroll),
            HostMessage::Settings(settings) => self.settings = Some(settings.clone()),
            HostMessage::Stats(stats) => self.stats = Some(stats.clone()),
            HostMessage::TabClosed { reason } => self.closed = Some(reason.clone()),
            HostMessage::Pong { .. }
            | HostMessage::Error(_)
            | HostMessage::Clipboard(_)
            | HostMessage::Unknown { .. } => {}
        }
        *self != before
    }

    /// Whether the host announced a protocol v1.1 feature ([`omnigent_protocol::remote_browser::features`]).
    #[must_use]
    pub fn has_feature(&self, feature: &str) -> bool {
        self.features.iter().any(|known| known == feature)
    }

    /// Whether this connection holds the user's control.
    #[must_use]
    pub fn holds_control(&self) -> bool {
        self.control.as_ref().is_some_and(|control| {
            control.owner == Owner::User && control.holder == Some(Holder::This)
        })
    }

    /// Whether the user owns the tab but no connection holds control (the grace period after the holder left).
    #[must_use]
    pub fn in_grace_period(&self) -> bool {
        self.control
            .as_ref()
            .is_some_and(|control| control.owner == Owner::User && control.holder.is_none())
    }

    /// The CSS cursor to draw; unknown keywords draw as `default`.
    #[must_use]
    pub fn cursor_keyword(&self) -> &str {
        let cursor = self.cursor.cursor.as_str();
        if KNOWN_CURSORS.contains(&cursor) {
            cursor
        } else {
            "default"
        }
    }

    /// Forgets per-connection data before a reconnect (stats stop until asked again).
    pub const fn reset_connection(&mut self) {
        self.stats = None;
    }
}

impl TabState {
    /// The custom cursor image, when the cursor is `custom`.
    #[must_use]
    pub fn custom_cursor(&self) -> Option<Result<CursorImage, String>> {
        use base64::Engine;
        let custom = self.cursor.custom.as_ref()?;
        Some(
            base64::engine::general_purpose::STANDARD
                .decode(&custom.png_base64)
                .map(|png| CursorImage {
                    png,
                    hotspot_x: custom.hotspot_x,
                    hotspot_y: custom.hotspot_y,
                    scale: custom.scale,
                })
                .map_err(|error| format!("the custom cursor image is not base64: {error}")),
        )
    }
}

/// The CSS cursor keywords of protocol v1.
pub const KNOWN_CURSORS: [&str; 27] = table! {
    "default", "pointer", "text", "crosshair", "wait", "progress", "help", "move", "not-allowed",
    "grab", "grabbing", "none", "ew-resize", "ns-resize", "nesw-resize", "nwse-resize",
    "col-resize", "row-resize", "zoom-in", "zoom-out", "copy", "alias", "cell", "context-menu",
    "vertical-text", "all-scroll", "custom"
};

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
