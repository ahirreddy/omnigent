//! Which browser a session's agent drives, for the session header's browser menu.

pub use omnigent_core::browser_target::BrowserTarget;

use crate::client::ClientCore;
use crate::errors::CoreError;

#[uniffi::export]
impl ClientCore {
    /// Advertise the native legacy browser relay when the server does not offer `DevTools`.
    pub fn set_native_browser_relay(&self, advanced: bool) {
        self.sessions().set_native_browser_relay(advanced);
    }

    /// The reason an advanced tool may not run, from the current switch and the session grant.
    ///
    /// # Errors
    ///
    /// Malformed arguments or a failed session lookup.
    pub async fn browser_relay_refusal(
        &self,
        session_id: String,
        action: String,
        args_json: String,
        advanced_enabled: bool,
    ) -> Result<Option<String>, CoreError> {
        let args = serde_json::from_str(&args_json).map_err(|error| CoreError::Decode {
            message: error.to_string(),
        })?;
        self.sessions()
            .browser_relay_refusal(&session_id, &action, &args, advanced_enabled)
            .await
            .map_err(CoreError::from)
    }

    /// The browser `session_id`'s agent uses, from its `omnigent.browser_target` label.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`].
    pub async fn browser_target(&self, session_id: String) -> Result<BrowserTarget, CoreError> {
        self.sessions()
            .browser_target(&session_id)
            .await
            .map_err(CoreError::from)
    }

    /// Points `session_id`'s agent at `target`; its next browser call lands there. Only the
    /// owner of an unshared session may choose `Local`.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`], a forbidden one when the caller may not choose `target`.
    pub async fn set_browser_target(
        &self,
        session_id: String,
        target: BrowserTarget,
    ) -> Result<(), CoreError> {
        self.sessions()
            .set_browser_target(&session_id, target)
            .await
            .map_err(CoreError::from)
    }
}
