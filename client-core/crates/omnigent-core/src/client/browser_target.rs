//! Which browser a session's agent drives: the session's `omnigent.browser_target` label.

use serde_json::{Value, json};

use super::requests::{session_not_found, session_path};
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;

/// The session label that holds the choice.
pub const BROWSER_TARGET_LABEL: &str = "omnigent.browser_target";

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum BrowserTarget => "Browser target for a session's agent." {
        #[default] Auto, Local, Remote,
    }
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
    pub async fn browser_relay_refusal(
        &self,
        session_id: &str,
        action: &str,
        args: &Value,
        advanced_enabled: bool,
    ) -> Result<Option<String>, SessionError> {
        let advanced = match action {
            "go_back" | "go_forward" | "reload" | "tabs" | "hover" | "drag" | "scroll"
            | "press_key" | "select_option" | "check" | "press" | "evaluate" => true,
            "click" => {
                args.get("button").is_some_and(|v| v != "left")
                    || args.get("double_click") == Some(&Value::Bool(true))
            }
            _ => false,
        };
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
    pub async fn browser_target(&self, session_id: &str) -> Result<BrowserTarget, SessionError> {
        dispatch!(
            self,
            self.browser_session(session_id).await.map(|session| {
                BrowserTarget::from_label(
                    session
                        .get("labels")
                        .and_then(|labels| labels.get(BROWSER_TARGET_LABEL))
                        .and_then(Value::as_str),
                )
            })
        )
    }

    /// Points `session_id`'s agent at `target` (`PATCH /v1/sessions/{id}` with the label).
    pub async fn set_browser_target(
        &self,
        session_id: &str,
        target: BrowserTarget,
    ) -> Result<(), SessionError> {
        let path = session_path(session_id, "")?;
        let body = json!({"labels": {BROWSER_TARGET_LABEL: target.label()}});
        self.write_empty("PATCH", &path, Some(&body)).await
    }

    pub(super) async fn browser_session(&self, session_id: &str) -> Result<Value, SessionError> {
        let path = session_path(session_id, "")?;
        self.get_json(&path, &[])
            .await
            .map_err(session_not_found(session_id))
    }
}

#[cfg(test)]
#[path = "browser_target_tests.rs"]
mod tests;
