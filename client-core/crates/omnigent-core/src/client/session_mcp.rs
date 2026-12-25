//! A started session's `/mcp` panel, as the web's composer builds it.

use serde_json::{Value, json};

use super::automations::has_connection;
use super::harness_inventory::inventory_family;
use super::json::Obj;
use super::requests::{InfoReadMode, malformed, resource_path, session_path, validate_identifier};
use super::{ClientCore, SessionError, lock};
use crate::config::session::canonical_harness;
use crate::http::HttpTransport;
use crate::macros::pub_structs;

pub use super::session_mcp_rows::{
    McpAccount, McpLive, McpPanel, McpPanelRow, McpPanelSources, McpSignIn, SourceRead,
    live_name_for_host_server, mcp_panel,
};

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct AgentMcpServer => "One MCP server the session's agent declares." {
        pub name: String, pub description: Option<String>, pub transport: String,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct AgentMcp => "Session agent's MCP servers and user-settings flag." {
        pub servers: Vec<AgentMcpServer>, pub loads_user_settings: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct LiveMcpServer => "One MCP server reported by the running harness." {
        pub name: String, pub status: String, pub error: Option<String>,
    }
}

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum LiveMcpRead => "Harness response for live MCP connections." {
        Live(Vec<LiveMcpServer>), NotRunning, Unsupported, Unavailable(Option<String>),
    }
}

/// Where the panel's "Go to Settings" leads, as the web links it.
#[must_use]
pub fn mcp_settings_target(
    harness: Option<&str>,
    host_id: Option<&str>,
) -> (Option<String>, Option<String>) {
    let settings_harness = match harness {
        Some(harness) if harness.ends_with("-native") || harness.starts_with("native-") => {
            Some(harness.to_owned())
        }
        Some("claude-sdk") if host_id.is_some() => Some("claude-native".to_owned()),
        _ => None,
    };
    (settings_harness, host_id.map(str::to_owned))
}

/// The session a panel describes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct McpPanelSession<'a> {
    pub session_id: &'a str,
    pub agent_id: Option<&'a str>,
    pub harness: Option<&'a str>,
    pub host_id: Option<&'a str>,
}

fn read<T>(answer: Result<T, SessionError>) -> SourceRead<T> {
    answer.map_or(SourceRead::Failed, SourceRead::Loaded)
}

fn agent_mcp_from(value: &Value) -> Result<AgentMcp, String> {
    let obj = Obj::of(value, "agent")?;
    decode_obj! { obj => AgentMcp {
        servers: map_objs("mcp_servers", |e| decode_obj! { e => AgentMcpServer { name: req_str, description: non_empty, transport: str_or } }),
        loads_user_settings: bool_or("loads_user_settings", true),
    }}
}

/// Decodes a live read's answer.
pub fn live_mcp_read_from(value: &Value) -> Result<LiveMcpRead, String> {
    let obj = Obj::of(value, "live MCP servers")?;
    if obj.opt_bool("live")? != Some(true) {
        return Ok(match obj.str("reason")?.as_deref() {
            Some("not_running") => LiveMcpRead::NotRunning,
            Some("unavailable") => LiveMcpRead::Unavailable(obj.non_empty("detail")?),
            _ => LiveMcpRead::Unsupported,
        });
    }
    Ok(LiveMcpRead::Live(obj.map_objs("servers", |e| {
        decode_obj! { e => LiveMcpServer { name: req_str, status: req_str, error: non_empty } }
    })?))
}

impl<T: HttpTransport> ClientCore<T> {
    /// The `/mcp` panel for `session`.
    pub async fn session_mcp_panel(
        &self,
        session: McpPanelSession<'_>,
    ) -> Result<McpPanel, SessionError> {
        validate_identifier(session.session_id)?;
        let harness = canonical_harness(session.harness);
        let claude_sdk = harness == "claude-sdk";
        let epoch = lock(&self.state).epoch;
        let family = if claude_sdk {
            Some("claude")
        } else {
            inventory_family(&harness)
        };
        let host_id = match session.host_id {
            Some(host) => Some(host.to_owned()),
            None => {
                self.session_inventory_host(session.session_id, family.is_some())
                    .await
            }
        };
        // A standalone Claude SDK session has no host inventory.
        let host_family = family.filter(|_| !claude_sdk || host_id.is_some());
        let current = || {
            self.is_current_epoch(epoch)
                .then_some(())
                .ok_or(SessionError::NotConnected)
        };
        current()?;
        let (agent, host, live) = futures::future::join3(
            async {
                match session.agent_id {
                    Some(id) => Some(read(self.agent_mcp(id).await)),
                    None => None,
                }
            },
            async {
                match (host_family, host_id.as_deref()) {
                    (Some(_), Some(id)) => Some(read(self.host_mcp_servers(id).await)),
                    _ => None,
                }
            },
            async {
                if claude_sdk {
                    Some(read(self.live_mcp_servers(session.session_id).await))
                } else {
                    None
                }
            },
        )
        .await;
        current()?;
        let has_registry = matches!(&agent, Some(SourceRead::Loaded(agent))
            if agent.servers.iter().any(|server| server.transport == "registry"));
        let registry = if has_registry {
            match self.session_registry(epoch).await {
                // A server without the registry has no account state to show.
                Err(SessionError::HttpStatus { status: 404 }) | Ok(None) => None,
                Ok(Some(services)) => Some(SourceRead::Loaded(services)),
                Err(_) => Some(SourceRead::Failed),
            }
        } else {
            None
        };
        current()?;
        let mut panel = mcp_panel(&McpPanelSources {
            host_family: host_family.map(str::to_owned),
            has_host: host_id.is_some(),
            claude_sdk,
            agent,
            host,
            registry,
            live,
        });
        (panel.settings_harness, panel.settings_host_id) =
            mcp_settings_target(Some(&harness), host_id.as_deref());
        Ok(panel)
    }

    async fn session_registry(
        &self,
        epoch: u64,
    ) -> Result<Option<Vec<super::server_admin::McpService>>, SessionError> {
        let info = self.server_info(InfoReadMode::Share).await?;
        let enabled = Obj::of(&info, "server info")
            .and_then(|obj| has_connection(obj.0, "mcp"))
            .map_err(malformed("/v1/info"))?;
        if !self.is_current_epoch(epoch) {
            return Err(SessionError::NotConnected);
        }
        if enabled {
            self.mcp_services().await.map(Some)
        } else {
            Ok(None)
        }
    }

    /// Reconnects the session harness's MCP server `name`; `Ok(Some(reason))` when the harness refused.
    pub async fn reconnect_live_mcp_server(
        &self,
        session_id: &str,
        name: &str,
    ) -> Result<Option<String>, SessionError> {
        let path = session_path(session_id, "/live-mcp-servers/reconnect")?;
        let reply = dispatch!(
            self,
            self.write_json("POST", &path, &json!({"name": name})).await
        )?;
        Ok(reply
            .get("reconnect_error")
            .and_then(Value::as_str)
            .filter(|text| !text.is_empty())
            .map(str::to_owned))
    }

    async fn agent_mcp(&self, agent_id: &str) -> Result<AgentMcp, SessionError> {
        let path = resource_path("/v1/agents", agent_id, "")?;
        let value = self.get_json(&path, &[]).await?;
        agent_mcp_from(&value).map_err(malformed(&path))
    }

    async fn live_mcp_servers(&self, session_id: &str) -> Result<LiveMcpRead, SessionError> {
        let path = session_path(session_id, "/live-mcp-servers")?;
        match self.get_json(&path, &[]).await {
            Ok(value) => live_mcp_read_from(&value).map_err(malformed(&path)),
            // A server without the route keeps the inventory-only view.
            Err(SessionError::HttpStatus { status: 404 }) => Ok(LiveMcpRead::Unsupported),
            Err(error) => Err(error),
        }
    }
}

#[cfg(test)]
#[path = "session_mcp_tests.rs"]
mod tests;
