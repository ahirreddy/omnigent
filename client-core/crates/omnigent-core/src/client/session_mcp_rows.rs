use super::harness_inventory::HostMcpServer;
use super::server_admin::McpService;
use super::session_mcp::{AgentMcp, AgentMcpServer, LiveMcpRead, LiveMcpServer};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SourceRead<T> {
    Loaded(T),
    Failed,
}
impl<T> SourceRead<T> {
    const fn loaded(&self) -> Option<&T> {
        match self {
            Self::Loaded(value) => Some(value),
            Self::Failed => None,
        }
    }
}
client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum McpAccount {
        Connected, SignInRequired, Unavailable,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum McpSignIn {
        Url { url: String }, Registry { service_id: String, typed: bool },
    }
}
client_records! {
    [Clone, PartialEq, Eq] pub struct McpPanelSources {
        host_family: Option<String>, has_host: bool, claude_sdk: bool,
        agent: Option<SourceRead<AgentMcp>>, host: Option<SourceRead<Vec<HostMcpServer>>>,
        registry: Option<SourceRead<Vec<McpService>>>, live: Option<SourceRead<LiveMcpRead>>,
    }
    uniffi("McpLiveState") pub struct McpLive { status: String, error: Option<String> }
    uniffi pub struct McpPanelRow {
        key: String, name: String, description: Option<String>, account: Option<McpAccount>,
        sign_in: Option<McpSignIn>, live: Option<McpLive>, live_name: Option<String>,
    }
    [Clone, PartialEq, Eq, Hash, Default] uniffi pub struct McpPanel {
        rows: Vec<McpPanelRow>, status: Option<String>, poll_after_ms: Option<u32>,
        ?settings_harness: Option<String>, ?settings_host_id: Option<String>,
    }
}
const HOST_SIGN_IN_POLL_MS: u32 = 5_000;
const LIVE_PENDING_POLL_MS: u32 = 2_000;

fns! {
    #[must_use] pub fn live_name_for_host_server(server: &HostMcpServer) -> String =>
        server.plugin.as_ref().map_or_else(|| server.name.clone(), |p| format!("plugin:{p}:{}", server.name));
    fn live_note(live: &SourceRead<LiveMcpRead>) -> Option<String> => match live {
        SourceRead::Failed => Some("Couldn\u{2019}t read this session\u{2019}s live MCP connections.".to_owned()),
        SourceRead::Loaded(LiveMcpRead::NotRunning) => Some("Live connection status appears once this session\u{2019}s agent is running; send a message to start it.".to_owned()),
        SourceRead::Loaded(LiveMcpRead::Unavailable(detail)) => Some(detail.as_ref().map_or_else(
            || "Couldn\u{2019}t read this session\u{2019}s live MCP connections.".to_owned(),
            |d| format!("Couldn\u{2019}t read this session\u{2019}s live MCP connections: {d}"),
        )),
        SourceRead::Loaded(LiveMcpRead::Live(_) | LiveMcpRead::Unsupported) => None,
    };
    fn status(sources: &McpPanelSources, has_registry: bool) -> Option<String> => {
        let agent_note = matches!(sources.agent, Some(SourceRead::Failed) if sources.claude_sdk)
            .then_some("Couldn\u{2019}t load this session\u{2019}s agent, so only managed MCP servers are shown.");
        let host_note = if sources.host_family.is_none() { None }
            else if !sources.has_host { Some("Host MCP servers unavailable: this session has no known host.") }
            else if matches!(sources.host, Some(SourceRead::Failed)) { Some("Couldn\u{2019}t load MCP servers from this session\u{2019}s host.") }
            else { agent_note };
        let registry_note = (has_registry && matches!(sources.registry, Some(SourceRead::Failed)))
            .then_some("Couldn\u{2019}t check MCP service connections.");
        let notes: Vec<String> = [host_note.map(str::to_owned), registry_note.map(str::to_owned)]
            .into_iter().flatten().chain(sources.live.as_ref().and_then(live_note)).collect();
        (!notes.is_empty()).then(|| notes.join(" "))
    };
    const fn empty_row(key: String, name: String) -> McpPanelRow =>
        McpPanelRow { key, name, description: None, account: None, sign_in: None, live: None, live_name: None };
    fn host_row(server: &HostMcpServer) -> McpPanelRow => {
        let detail: Vec<String> = [server.plugin.as_ref().map(|p| format!("{p} plugin")), server.url_host.clone()]
            .into_iter().flatten().filter(|p| !p.is_empty()).collect();
        let live_name = live_name_for_host_server(server);
        let sign_in_url = server.sign_in_url.as_ref().filter(|u| {
            let l = u.to_ascii_lowercase();
            l.starts_with("https://") || l.starts_with("http://")
        });
        McpPanelRow {
            description: (!detail.is_empty()).then(|| detail.join(" \u{00B7} ")),
            account: match server.auth_status.as_deref() {
                Some("connected") => Some(McpAccount::Connected),
                Some("sign_in_required") => Some(McpAccount::SignInRequired),
                _ => None,
            },
            sign_in: sign_in_url.map(|u| McpSignIn::Url { url: u.clone() }),
            ..empty_row(format!("host:{live_name}"), server.name.clone())
        }
    };
    fn live_fields(row: &mut McpPanelRow, server: &LiveMcpServer) => {
        row.live = Some(McpLive { status: server.status.clone(), error: server.error.clone() });
        row.live_name = Some(server.name.clone());
    };
    fn registry_fields(row: &mut McpPanelRow, services: &[McpService]) => {
        let Some(service) = services.iter().find(|s| s.id == row.name) else { row.account = Some(McpAccount::Unavailable); return; };
        if let Some(d) = service.description.as_ref().filter(|t| !t.is_empty()) { row.description = Some(d.clone()); }
        row.account = Some(if service.connected { McpAccount::Connected } else { McpAccount::SignInRequired });
        if !service.connected {
            row.sign_in = Some(McpSignIn::Registry { service_id: service.id.clone(), typed: matches!(service.auth.as_str(), "bearer" | "databricks") });
        }
    };
    fn host_and_live_rows(host_servers: &[&HostMcpServer], live: Option<&[LiveMcpServer]>) -> Vec<McpPanelRow> => {
        let mut unclaimed: Vec<&LiveMcpServer> = live.into_iter().flatten().collect();
        let mut rows: Vec<McpPanelRow> = host_servers.iter().map(|server| {
            let mut row = host_row(server);
            let live_name = live_name_for_host_server(server);
            if let Some(index) = unclaimed.iter().position(|l| l.name == live_name) { live_fields(&mut row, unclaimed.remove(index)); }
            else if live.is_some() { row.live = Some(McpLive { status: "not-loaded".to_owned(), error: None }); }
            row
        }).collect();
        for server in unclaimed {
            let mut row = empty_row(format!("live:{}", server.name), server.name.clone());
            live_fields(&mut row, server);
            rows.push(row);
        }
        rows
    };
    fn place_agent_row(rows: &mut Vec<McpPanelRow>, server: &AgentMcpServer, services: Option<&[McpService]>) => {
        let host_indices: Vec<usize> = rows.iter().enumerate()
            .filter(|(_, r)| r.key.starts_with("host:") && r.name == server.name).map(|(i, _)| i).collect();
        let first = host_indices.first().and_then(|i| rows.get(*i));
        let mut row = McpPanelRow {
            description: server.description.clone().or_else(|| first.and_then(|r| r.description.clone())),
            ..empty_row(first.map_or_else(|| format!("agent:{}", server.name), |r| r.key.clone()), server.name.clone())
        };
        if server.transport == "registry" && let Some(services) = services { registry_fields(&mut row, services); }
        for index in host_indices.iter().skip(1).rev() { rows.remove(*index); }
        match host_indices.first().and_then(|i| rows.get_mut(*i)) { Some(slot) => *slot = row, None => rows.push(row) }
    };
    #[must_use] pub fn mcp_panel(sources: &McpPanelSources) -> McpPanel => {
        let agent = sources.agent.as_ref().and_then(SourceRead::loaded);
        let user_servers_loaded = !sources.claude_sdk || agent.is_some_and(|a| a.loads_user_settings);
        let host_servers: Vec<&HostMcpServer> = match (&sources.host_family, &sources.host) {
            (Some(family), Some(SourceRead::Loaded(servers))) =>
                servers.iter().filter(|s| &s.harness == family && (s.managed || user_servers_loaded)).collect(),
            _ => Vec::new(),
        };
        let live = match &sources.live { Some(SourceRead::Loaded(LiveMcpRead::Live(s))) => Some(s.as_slice()), _ => None };
        let mut rows = host_and_live_rows(&host_servers, live);
        let services = sources.registry.as_ref().and_then(SourceRead::loaded).map(Vec::as_slice);
        let agent_servers = agent.map(|a| a.servers.as_slice()).unwrap_or_default();
        for server in agent_servers { place_agent_row(&mut rows, server, services); }
        let has_registry = agent_servers.iter().any(|s| s.transport == "registry");
        let awaits_sign_in = host_servers.iter().any(|s| s.auth_status.as_deref() == Some("sign_in_required"));
        let connecting = live.is_some_and(|s| s.iter().any(|s| s.status == "pending"));
        McpPanel {
            rows, status: status(sources, has_registry),
            poll_after_ms: if connecting { Some(LIVE_PENDING_POLL_MS) } else { awaits_sign_in.then_some(HOST_SIGN_IN_POLL_MS) },
            settings_harness: None, settings_host_id: None,
        }
    };
}
