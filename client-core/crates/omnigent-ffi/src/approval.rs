//! Approval modes: the records, the menu rule and the switch. The rules are
//! `omnigent_core::config::approval`'s.

use omnigent_core::config::approval as core;
pub use omnigent_core::config::approval::{ApprovalModeOption, ApprovalRisk};
use omnigent_core::config::session::SessionConfiguration as CoreConfiguration;

use crate::client::ClientCore;
use crate::configuration::SessionConfiguration;
use crate::errors::CoreError;
use crate::sessions::SessionSummary;

/// A session's approval modes and the current one.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ApprovalModeMenu {
    /// The harness display label, for example `Codex`.
    pub harness: String,
    /// The switchable modes in the harness's order, then the current mode when it is not
    /// switchable.
    pub options: Vec<ApprovalModeOption>,
    /// The current wire value; `None` when not reported.
    pub selected: Option<String>,
    /// The switchable mode after the current one (shift+tab); `None` when the current mode is
    /// unknown or not switchable.
    pub next: Option<String>,
}

/// The approval-mode menu for `configuration`, or `None` when its harness has no live switch.
#[must_use]
#[uniffi::export]
pub fn approval_mode_menu(configuration: SessionConfiguration) -> Option<ApprovalModeMenu> {
    let menu = core::approval_mode_menu(&CoreConfiguration::from(configuration))?;
    let next = menu.next().map(|option| option.value.clone());
    Some(ApprovalModeMenu {
        harness: menu.harness,
        options: menu.options,
        selected: menu.selected,
        next,
    })
}

/// The approval modes a new session of `wrapper` can launch in, its default selected; `None`
/// when the harness takes no launch mode.
#[must_use]
#[uniffi::export]
pub fn launch_approval_mode_menu(wrapper: Option<String>) -> Option<ApprovalModeMenu> {
    let menu = core::launch_approval_mode_menu(wrapper.as_deref())?;
    Some(ApprovalModeMenu {
        harness: menu.harness,
        options: menu.options,
        selected: menu.selected,
        next: None,
    })
}

#[uniffi::export]
impl ClientCore {
    /// Switches `session_id`'s live approval mode to `value`, also while a turn runs. Never
    /// retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `Busy` while another change is in flight, `ReadOnly` below owner
    /// level, `Archived`, `StreamNotReady`, `Configuration` when the mode cannot be switched to or
    /// the harness landed on another one (that one is kept), `DeliveryUncertain` when the
    /// acknowledgement shows no mode, and the read and write errors.
    pub async fn set_approval_mode(
        &self,
        session_id: String,
        value: String,
    ) -> Result<SessionSummary, CoreError> {
        self.sessions()
            .set_approval_mode(&value, &session_id)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }
}
