//! A started session's `/mcp` panel, reconnecting one of its live MCP servers, and closing a
//! `/btw` answer.

use omnigent_core::session_mcp as core;
pub use omnigent_core::session_mcp::{
    McpAccount, McpLive as McpLiveState, McpPanel, McpPanelRow, McpSignIn,
};

use crate::client::ClientCore;
use crate::errors::CoreError;

#[uniffi::export]
impl ClientCore {
    /// The `/mcp` panel for `session_id`, whose agent, harness and routing host are as given;
    /// sources that can't be read become its status.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` before any request.
    pub async fn session_mcp_panel(
        &self,
        session_id: String,
        agent_id: Option<String>,
        harness: Option<String>,
        host_id: Option<String>,
    ) -> Result<McpPanel, CoreError> {
        self.sessions()
            .session_mcp_panel(core::McpPanelSession {
                session_id: &session_id,
                agent_id: agent_id.as_deref(),
                harness: harness.as_deref(),
                host_id: host_id.as_deref(),
            })
            .await
            .map_err(CoreError::from)
    }

    /// Tells `session_id`'s terminal that its `/btw` answer was closed here.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` and the write errors.
    pub async fn dismiss_quick_answer(&self, session_id: String) -> Result<(), CoreError> {
        self.sessions()
            .dismiss_quick_answer(&session_id)
            .await
            .map_err(CoreError::from)
    }

    /// Reconnects `session_id`'s live MCP server `name`; the harness's reason when it refused.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` and the write errors (`Rejected` carries the
    /// server's message).
    pub async fn reconnect_live_mcp_server(
        &self,
        session_id: String,
        name: String,
    ) -> Result<Option<String>, CoreError> {
        self.sessions()
            .reconnect_live_mcp_server(&session_id, &name)
            .await
            .map_err(CoreError::from)
    }
}
