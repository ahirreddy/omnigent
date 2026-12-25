//! A started session's `/mcp` panel merging and source fetching.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::{
    AgentMcp, AgentMcpServer, LiveMcpRead, LiveMcpServer, McpAccount, McpLive, McpPanel,
    McpPanelSession, McpPanelSources, McpSignIn, SourceRead, mcp_panel, mcp_settings_target,
};
use crate::client::SessionError as E;
use crate::client::harness_inventory::HostMcpServer;
use crate::client::server_admin::McpService;
use crate::client::test_support::{RouteTransport, connected, json_str, run, still_pending};
use crate::testing::{asserts, chk, eqs};
use std::pin::pin;
const LIVE: &str = "/v1/sessions/conv_a/live-mcp-servers";
fn part<'a>(p: &[&'a str], i: usize) -> Option<&'a str> {
    p.get(i).copied().filter(|s| !s.is_empty())
}
fn host(spec: &str) -> HostMcpServer {
    let p: Vec<_> = spec.split('|').collect();
    let g = |i| part(&p, i).map(str::to_owned);
    HostMcpServer {
        name: p[0].into(),
        harness: g(1).unwrap_or_else(|| "claude".into()),
        plugin: g(2),
        source_id: None,
        url_host: Some("mcp.example.com".into()),
        enabled: None,
        managed: false,
        locked: false,
        auth_status: g(3),
        sign_in_url: g(4),
    }
}
fn agent(specs: &[&str], loads_user_settings: bool) -> SourceRead<AgentMcp> {
    let servers = specs
        .iter()
        .map(|s| {
            let (n, t) = s.split_once(':').unwrap();
            AgentMcpServer {
                name: n.into(),
                description: None,
                transport: t.into(),
            }
        })
        .collect();
    SourceRead::Loaded(AgentMcp {
        servers,
        loads_user_settings,
    })
}
fn live(name: &str, status: &str) -> LiveMcpServer {
    LiveMcpServer {
        name: name.into(),
        status: status.into(),
        error: (status == "failed").then(|| "spawn failed".into()),
    }
}
fn panel_of(f: impl FnOnce(&mut McpPanelSources)) -> McpPanel {
    let mut s = McpPanelSources {
        host_family: Some("claude".into()),
        has_host: true,
        claude_sdk: false,
        agent: None,
        host: None,
        registry: None,
        live: None,
    };
    f(&mut s);
    mcp_panel(&s)
}
fn sess(spec: &str) -> McpPanelSession<'_> {
    let p: Vec<_> = spec.split('|').collect();
    McpPanelSession {
        session_id: p[0],
        agent_id: part(&p, 1),
        harness: part(&p, 2),
        host_id: part(&p, 3),
    }
}
fn stubs(t: &RouteTransport, specs: &[&str]) {
    for s in specs {
        let (p, b) = s.split_once('|').unwrap();
        t.ok(p, b);
    }
}
fn names(p: &McpPanel) -> Vec<&str> {
    p.rows.iter().map(|r| r.name.as_str()).collect()
}

#[test]
fn host_agent_registry_and_live_panel_merging() {
    let hosts = [
        "docs||kit|sign_in_required|https://sign.example.com/a",
        "files|||connected",
        "notes|||sign_in_required|file:///etc",
        "other|codex",
    ]
    .map(host)
    .to_vec();
    let p = panel_of(|s| {
        (s.claude_sdk, s.agent, s.host, s.live) = (
            true,
            Some(agent(&[], true)),
            Some(SourceRead::Loaded(hosts)),
            Some(SourceRead::Loaded(LiveMcpRead::Live(vec![
                live("plugin:kit:docs", "needs-auth"),
                live("project", "failed"),
            ]))),
        );
    });
    let svc = |id: &str, auth: &str| McpService {
        id: id.into(),
        title: id.into(),
        description: None,
        auth: auth.into(),
        connected: false,
        tools: Vec::new(),
    };
    let m = panel_of(|s| {
        s.agent = Some(agent(
            &[
                "docs:http",
                "search:registry",
                "vault:registry",
                "gone:registry",
            ],
            true,
        ));
        s.host = Some(SourceRead::Loaded(vec![
            host("docs||kit|connected"),
            host("docs|||sign_in_required"),
        ]));
        s.registry = Some(SourceRead::Loaded(vec![
            svc("search", "oauth"),
            svc("vault", "bearer"),
        ]));
    });
    let mut pinned = host("pinned");
    pinned.managed = true;
    let failed = panel_of(|s| {
        (s.claude_sdk, s.agent, s.host, s.live) = (
            true,
            Some(SourceRead::Failed),
            Some(SourceRead::Loaded(vec![host("mine"), pinned])),
            Some(SourceRead::Loaded(LiveMcpRead::NotRunning)),
        );
    });
    asserts! { p.rows[2].sign_in.is_none(); failed.status.is_some(); }
    eqs! {
        (names(&p), p.rows[3].key.as_str(), p.poll_after_ms) => (vec!["docs", "files", "notes", "project"], "live:project", Some(5_000));
        (p.rows[0].sign_in.clone(), p.rows[1].live.clone()) => (Some(McpSignIn::Url { url: "https://sign.example.com/a".into() }), Some(McpLive { status: "not-loaded".into(), error: None }));
        (m.rows.iter().filter(|r| r.name == "docs").count(), m.rows[1].sign_in.clone(), m.rows[2].sign_in.clone(), m.rows[3].account) => (1, Some(McpSignIn::Registry { service_id: "search".into(), typed: false }), Some(McpSignIn::Registry { service_id: "vault".into(), typed: true }), Some(McpAccount::Unavailable));
        (names(&failed), mcp_settings_target(Some("claude-sdk"), Some("h1")), mcp_settings_target(Some("claude-sdk"), None)) => (vec!["pinned"], (Some("claude-native".into()), Some("h1".into())), (None, None));
    }
}

#[test]
fn session_mcp_panel_fetches_reconnects_inherits_parent_and_cancels() {
    let t = RouteTransport::local();
    stubs(
        &t,
        &[
            r#"/v1/info|{"single_user":true,"accounts_enabled":false,"enabled_connections":["mcp"]}"#,
            r#"/v1/agents/agent_1|{"name":"Helper","loads_user_settings":true,"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
            r#"/v1/hosts/h1/mcp-servers|{"mcp_servers":[{"name":"docs","harness":"claude","auth_status":"connected"}]}"#,
            r#"/v1/mcp-registry/services|{"data":[{"id":"search","title":"Search","auth":"oauth","connected":true}]}"#,
            r#"/v1/sessions/conv_a/live-mcp-servers|{"live":true,"servers":[{"name":"docs","status":"connected"}]}"#,
        ],
    );
    t.queue(
        "POST",
        &format!("{LIVE}/reconnect"),
        [
            (
                200,
                r#"{"live":true,"servers":[],"reconnect_error":"expired"}"#,
            ),
            (409, r#"{"error":{"message":"idle"}}"#),
        ],
    );
    let c = connected(t);
    let p1 = run(c.session_mcp_panel(sess("conv_a|agent_1|claude-sdk|h1"))).unwrap();
    let (r1, r2) = (
        run(c.reconnect_live_mcp_server("conv_a", "docs")),
        run(c.reconnect_live_mcp_server("conv_a", "docs")),
    );
    let t2 = RouteTransport::local();
    stubs(
        &t2,
        &[
            r#"/v1/sessions|{"object":"list","data":[{"id":"worker","status":"idle","created_at":1,"parent_session_id":"parent"}],"has_more":false}"#,
            r#"/v1/sessions/parent|{"id":"parent","status":"idle","created_at":1,"host_id":"parent_host","items":[]}"#,
            r#"/v1/hosts/parent_host/mcp-servers|{"mcp_servers":[{"name":"browser","harness":"codex"}]}"#,
            r#"/v1/agents/agent_1|{"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
        ],
    );
    let c2 = connected(t2);
    run(c2.sessions()).unwrap();
    let p2 = run(c2.session_mcp_panel(sess("worker|agent_1|native-codex"))).unwrap();
    let t3 = RouteTransport::local();
    let gate = t3.gate("GET", "/v1/hosts/host_a/mcp-servers");
    stubs(
        &t3,
        &[
            r#"/v1/hosts/host_a/mcp-servers|{"mcp_servers":[]}"#,
            r#"/v1/agents/a|{"mcp_servers":[{"name":"s","transport":"registry"}]}"#,
        ],
    );
    let c3 = connected(t3);
    let mut pending = pin!(c3.session_mcp_panel(sess("conv_a|a|codex-native|host_a")));
    assert!(still_pending(pending.as_mut()));
    c3.disconnect();
    gate.open();
    chk! { r2 => Err(E::Rejected { status: 409, .. }); }
    eqs! {
        (names(&p1), p1.rows[1].account, r1, c.transport().last_body()) => (vec!["docs", "search"], Some(McpAccount::Connected), Ok(Some("expired".into())), json_str(r#"{"name":"docs"}"#));
        (p2.settings_host_id.as_deref(), names(&p2), run(pending)) => (Some("parent_host"), vec!["browser", "search"], Err(E::NotConnected));
    }
}
