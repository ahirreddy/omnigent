//! Which browser a session's agent drives: the session's `omnigent.browser_target` label.
//!
//! `local` is the owner's Mac app browser (with their logins), `remote` the runner's browser
//! host (works while the Mac sleeps), and no label means `auto`. The server lets only the
//! owner of an unshared session choose `local`.

use serde_json::{Value, json};

use super::requests::validate_identifier;
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;

/// The session label that holds the choice.
pub const BROWSER_TARGET_LABEL: &str = "omnigent.browser_target";

/// The browser a session's agent uses.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
pub enum BrowserTarget {
    /// The runner decides at each connection (absent label).
    #[default]
    Auto,
    /// The owner's Mac app browser.
    Local,
    /// The runner's browser host.
    Remote,
}

impl BrowserTarget {
    /// Reads a label value; anything unknown is `Auto`, as the runner reads it.
    #[must_use]
    pub fn from_label(value: Option<&str>) -> Self {
        match value {
            Some("local") => Self::Local,
            Some("remote") => Self::Remote,
            _ => Self::Auto,
        }
    }

    /// The label value to write; empty clears the label back to `Auto`.
    #[must_use]
    pub const fn label(self) -> &'static str {
        match self {
            Self::Auto => "",
            Self::Local => "local",
            Self::Remote => "remote",
        }
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// Advertise the Mac's trusted legacy relay on session creation, when the server needs it.
    pub fn set_native_browser_relay(&self, advanced: bool) {
        *lock(&self.native_browser_relay) = Some(advanced);
    }

    /// Check the local switch and the issuing session's original grant before advanced input.
    ///
    /// # Errors
    ///
    /// Returns the session read error when the grant cannot be checked.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn browser_relay_refusal(
        &self,
        session_id: &str,
        action: &str,
        args: &Value,
        advanced_enabled: bool,
    ) -> Result<Option<String>, SessionError> {
        let advanced = matches!(
            action,
            "go_back"
                | "go_forward"
                | "reload"
                | "tabs"
                | "hover"
                | "drag"
                | "scroll"
                | "press_key"
                | "select_option"
                | "check"
                | "press"
                | "evaluate"
        ) || (action == "click"
            && (args.get("button").is_some_and(|v| v != "left")
                || args.get("double_click") == Some(&Value::Bool(true))));
        if !advanced {
            return Ok(None);
        }
        if !advanced_enabled {
            return Ok(Some(format!(
                "browser_{action} is disabled in the browser settings."
            )));
        }
        let session = self.browser_session(session_id).await?;
        let mode = session
            .pointer("/labels/omnigent.browser_agent_tools")
            .and_then(Value::as_str);
        Ok((mode != Some("on")).then(|| {
            format!("browser_{action} needs a session created with advanced browser tools enabled.")
        }))
    }

    /// The browser `session_id`'s agent uses (`GET /v1/sessions/{id}`, its labels).
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request, [`SessionError::SessionNotFound`]
    /// for a 404, and the read errors.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn browser_target(&self, session_id: &str) -> Result<BrowserTarget, SessionError> {
        let result = self.browser_session(session_id).await.map(|session| {
            BrowserTarget::from_label(
                session
                    .get("labels")
                    .and_then(|labels| labels.get(BROWSER_TARGET_LABEL))
                    .and_then(Value::as_str),
            )
        });
        self.dispatch();
        result
    }

    /// Points `session_id`'s agent at `target` (`PATCH /v1/sessions/{id}` with the label). The
    /// agent's next browser call lands in the new browser; its open tabs stay where they are.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidIdentifier`] before any request; [`SessionError::Forbidden`] when
    /// the caller may not choose `target` (`Local` needs the owner of an unshared session); the
    /// write errors.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn set_browser_target(
        &self,
        session_id: &str,
        target: BrowserTarget,
    ) -> Result<(), SessionError> {
        let result = self.write_browser_target(session_id, target).await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub(super) async fn browser_session(&self, session_id: &str) -> Result<Value, SessionError> {
        validate_identifier(session_id)?;
        let path = format!("/v1/sessions/{session_id}");
        let session = match self.get_json(&path, &[]).await {
            Err(SessionError::HttpStatus { status: 404 }) => {
                return Err(SessionError::SessionNotFound {
                    session_id: session_id.to_owned(),
                });
            }
            other => other?,
        };
        Ok(session)
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn write_browser_target(
        &self,
        session_id: &str,
        target: BrowserTarget,
    ) -> Result<(), SessionError> {
        validate_identifier(session_id)?;
        let path = format!("/v1/sessions/{session_id}");
        let body = json!({"labels": {BROWSER_TARGET_LABEL: target.label()}});
        self.write(self.prepare("PATCH", &path, &[], Some(&body))?)
            .await
            .map(|_| ())
    }
}

#[cfg(test)]
#[path = "browser_target_tests.rs"]
mod tests;
