//! Agent browser actions.
//!
//! The server's `browser.action_request` events arrive as `CoreEvent::BrowserActionRequested`,
//! once per action id. A host that can act claims the action, runs it only when the claim is
//! granted, and posts the result object; see `omnigent_core::browser`.

pub use omnigent_core::browser::{BrowserActionClaim, BrowserActionDelivery};
pub use omnigent_core::browser_target::BrowserTarget;
use serde_json::Value;

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::http::HttpRequest;
use crate::macros::session_methods;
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

session_methods! {
    /// Claims `action_id` of `session_id`. The server waits 2 s for a claim.
    async fn claim_browser_action(
        session_id: String,
        action_id: String,
    ) -> BrowserActionClaim
        => |s| s.claim_browser_action(&session_id, &action_id);
    /// Advertise the native legacy browser relay when the server does not offer `DevTools`.
    fn set_native_browser_relay(advanced: bool) -> ()
        => |s| s.set_native_browser_relay(advanced);
    /// The browser `session_id`'s agent uses, from its `omnigent.browser_target` label.
    async fn browser_target(session_id: String) -> BrowserTarget
        => |s| s.browser_target(&session_id);
    /// Points `session_id`'s agent at `target`; its next browser call lands there.
    async fn set_browser_target(session_id: String, target: BrowserTarget) -> ()
        => |s| s.set_browser_target(&session_id, target);
}

#[uniffi::export]
impl ClientCore {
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
            .map_err(remote_browser_error)
    }
}
