//! A started session's `/mcp` panel.

use serde_json::{Value, json};

use super::automations::has_connection;
use super::harness_inventory::inventory_family;
use super::json::Obj;
use super::requests::{InfoReadMode, malformed, resource_path, session_path, validate_identifier};
use super::{SessionError, lock};
use crate::config::session::canonical_harness;

pub use super::session_mcp_rows::{
    McpAccount, McpLive, McpPanel, McpPanelRow, McpPanelSources, McpSignIn, SourceRead,
    live_name_for_host_server, mcp_panel,
};

client_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum LiveMcpRead {
        Live(Vec<LiveMcpServer>), NotRunning, Unsupported, Unavailable(Option<String>),
    }
}
client_records! {
    [Clone, PartialEq, Eq] pub struct AgentMcpServer { name: String, description: Option<String>, transport: String }
    [Clone, PartialEq, Eq] pub struct AgentMcp { servers: Vec<AgentMcpServer>, loads_user_settings: bool }
    [Clone, PartialEq, Eq] pub struct LiveMcpServer { name: String, status: String, error: Option<String> }
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct McpPanelSession<'a> {
    pub session_id: &'a str,
    pub agent_id: Option<&'a str>,
    pub harness: Option<&'a str>,
    pub host_id: Option<&'a str>,
}
decoders! {
    fn agent_mcp_from(obj, "agent") -> AgentMcp {
        servers: map_objs("mcp_servers", |e| decode_obj! { e => AgentMcpServer { name: req_str, description: non_empty, transport: str_or } }),
        loads_user_settings: bool_or("loads_user_settings", true),
    }
}
fns! {
    #[must_use] pub fn mcp_settings_target(harness: Option<&str>, host_id: Option<&str>) -> (Option<String>, Option<String>) => {
        let settings_harness = match harness {
            Some(h) if h.ends_with("-native") || h.starts_with("native-") => Some(h.to_owned()),
            Some("claude-sdk") if host_id.is_some() => Some("claude-native".to_owned()),
            _ => None,
        };
        (settings_harness, host_id.map(str::to_owned))
    };
    fn read [T] (answer: Result<T, SessionError>) -> SourceRead<T> => answer.map_or(SourceRead::Failed, SourceRead::Loaded);
    pub fn live_mcp_read_from(value: &Value) -> Result<LiveMcpRead, String> => {
        let obj = Obj::of(value, "live MCP servers")?;
        if obj.opt_bool("live")? != Some(true) {
            return Ok(match obj.str("reason")?.as_deref() {
                Some("not_running") => LiveMcpRead::NotRunning,
                Some("unavailable") => LiveMcpRead::Unavailable(obj.non_empty("detail")?),
                _ => LiveMcpRead::Unsupported,
            });
        }
        Ok(LiveMcpRead::Live(obj.map_objs("servers", |e| decode_obj! { e => LiveMcpServer { name: req_str, status: req_str, error: non_empty } })?))
    };
}
client_methods! {
    pub dispatched session_mcp_panel(&self, session: McpPanelSession<'_>) -> McpPanel => {
        validate_identifier(session.session_id)?;
        let harness = canonical_harness(session.harness);
        let claude_sdk = harness == "claude-sdk";
        let epoch = lock(&self.state).epoch;
        let family = if claude_sdk { Some("claude") } else { inventory_family(&harness) };
        let host_id = match session.host_id {
            Some(host) => Some(host.to_owned()),
            None => self.session_inventory_host(session.session_id, family.is_some()).await,
        };
        let host_family = family.filter(|_| !claude_sdk || host_id.is_some());
        let current = || self.is_current_epoch(epoch).then_some(()).ok_or(SessionError::NotConnected);
        current()?;
        let ((agent, registry), host, live) = futures::future::join3(
            async {
                let Some(id) = session.agent_id else { return (None, None); };
                let agent = read(self.agent_mcp(id).await);
                let has_registry = matches!(&agent, SourceRead::Loaded(a) if a.servers.iter().any(|s| s.transport == "registry"));
                let registry = if has_registry {
                    match self.session_registry(epoch).await {
                        Err(SessionError::HttpStatus { status: 404 }) | Ok(None) => None,
                        Ok(Some(services)) => Some(SourceRead::Loaded(services)),
                        Err(_) => Some(SourceRead::Failed),
                    }
                } else { None };
                (Some(agent), registry)
            },
            async { match (host_family, host_id.as_deref()) { (Some(_), Some(id)) => Some(read(self.host_mcp_servers(id).await)), _ => None } },
            async { if claude_sdk { Some(read(self.live_mcp_servers(session.session_id).await)) } else { None } },
        ).await;
        current()?;
        let mut panel = mcp_panel(&McpPanelSources {
            host_family: host_family.map(str::to_owned), has_host: host_id.is_some(),
            claude_sdk, agent, host, registry, live,
        });
        (panel.settings_harness, panel.settings_host_id) = mcp_settings_target(Some(&harness), host_id.as_deref());
        Ok(panel)
    };
    async fn session_registry(&self, epoch: u64) -> Option<Vec<super::server_admin::McpService>> => {
        let info = self.server_info(InfoReadMode::Share).await?;
        let enabled = Obj::of(&info, "server info").and_then(|o| has_connection(o.0, "mcp")).map_err(malformed("/v1/info"))?;
        if !self.is_current_epoch(epoch) { return Err(SessionError::NotConnected); }
        if enabled { self.mcp_services().await.map(Some) } else { Ok(None) }
    };
    pub async fn reconnect_live_mcp_server(&self, session_id: &str, name: &str) -> Option<String> => {
        let path = session_path(session_id, "/live-mcp-servers/reconnect")?;
        let reply = dispatch!(self, self.write_json("POST", &path, &json!({"name": name})).await)?;
        Ok(reply.get("reconnect_error").and_then(Value::as_str).filter(|t| !t.is_empty()).map(str::to_owned))
    };
    async fn agent_mcp(&self, agent_id: &str) -> AgentMcp => {
        let path = resource_path("/v1/agents", agent_id, "")?;
        agent_mcp_from(&self.get_json(&path, &[]).await?).map_err(malformed(&path))
    };
    async fn live_mcp_servers(&self, session_id: &str) -> LiveMcpRead => {
        let path = session_path(session_id, "/live-mcp-servers")?;
        match self.get_json(&path, &[]).await {
            Ok(value) => live_mcp_read_from(&value).map_err(malformed(&path)),
            Err(SessionError::HttpStatus { status: 404 }) => Ok(LiveMcpRead::Unsupported),
            Err(error) => Err(error),
        }
    };
}
