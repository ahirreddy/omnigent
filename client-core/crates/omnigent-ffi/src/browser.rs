//! Agent browser actions.
//!
//! The server's `browser.action_request` events arrive as `CoreEvent::BrowserActionRequested`,
//! once per action id. A host that can act claims the action, runs it only when the claim is
//! granted, and posts the result object; see `omnigent_core::browser`.

pub use omnigent_core::browser::{BrowserActionClaim, BrowserActionDelivery};
use serde_json::Value;

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::http::HttpRequest;
use crate::remote_browser::remote_browser_error;

/// One agent browser action the server asked for.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct BrowserActionRequest {
    /// The session whose stream delivered it; claim and post to this session.
    pub session_id: String,
    /// The server's correlation id, for example `baction_…`.
    pub action_id: String,
    /// The `browser_` tool name without the prefix, for example `navigate`.
    pub action: String,
    /// The tool arguments, a JSON object.
    pub args_json: String,
}

impl From<omnigent_core::reducer::BrowserActionRequest> for BrowserActionRequest {
    fn from(request: omnigent_core::reducer::BrowserActionRequest) -> Self {
        Self {
            args_json: Value::Object(request.args).to_string(),
            session_id: request.session_id,
            action_id: request.action_id,
            action: request.action,
        }
    }
}

#[uniffi::export]
impl ClientCore {
    /// Claims `action_id` of `session_id`. The server waits 2 s for a claim.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `DeliveryUncertain` when the outcome is unclear (do not run the
    /// action), `Forbidden` without edit access, and the other write errors.
    pub async fn claim_browser_action(
        &self,
        session_id: String,
        action_id: String,
    ) -> Result<BrowserActionClaim, CoreError> {
        self.sessions()
            .claim_browser_action(&session_id, &action_id)
            .await
            .map_err(CoreError::from)
    }

    /// Posts a claimed action's result object (`{ok, error?, data?, data_url?}`, as JSON). The
    /// server waits 30 s for it.
    ///
    /// # Errors
    ///
    /// [`CoreError::Decode`] when `result_json` is not a JSON object (nothing is sent);
    /// [`CoreError::Session`] kind `BrowserAction` for a missing or refused claim token, and the
    /// other write errors.
    pub async fn post_browser_action_result(
        &self,
        session_id: String,
        action_id: String,
        claim_token: String,
        result_json: String,
    ) -> Result<BrowserActionDelivery, CoreError> {
        let result: Value =
            serde_json::from_str(&result_json).map_err(|error| CoreError::Decode {
                message: format!("browser action result: {error}"),
            })?;
        if !result.is_object() {
            return Err(CoreError::Decode {
                message: "browser action result: not a JSON object".to_owned(),
            });
        }
        self.sessions()
            .post_browser_action_result(&session_id, &action_id, &claim_token, result)
            .await
            .map_err(CoreError::from)
    }

    /// The WebSocket upgrade this Mac app dials so `session_id`'s runner on another machine
    /// reaches the app's agent `DevTools` gate through the server. `ticket` comes from the
    /// runner's `devtools.tunnel` request; the request carries the connection's credentials.
    ///
    /// # Errors
    ///
    /// [`CoreError::RemoteBrowser`] when not connected or for a malformed session id or ticket.
    pub fn browser_devtools_tunnel_request(
        &self,
        session_id: String,
        ticket: String,
    ) -> Result<HttpRequest, CoreError> {
        self.sessions()
            .browser_devtools_tunnel_request(&session_id, &ticket)
            .map(HttpRequest::from)
            .map_err(remote_browser_error)
    }
}
