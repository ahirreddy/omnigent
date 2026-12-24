//! A started session's `/mcp` panel, merged as the web's composer merges it.

use std::pin::pin;

use super::{
    AgentMcp, AgentMcpServer, LiveMcpRead, LiveMcpServer, McpAccount, McpLive, McpPanel,
    McpPanelSession, McpPanelSources, McpSignIn, SourceRead, mcp_panel, mcp_settings_target,
};
use crate::client::SessionError as E;
use crate::client::harness_inventory::HostMcpServer;
use crate::client::server_admin::McpService;
use crate::client::test_support::{RouteTransport, connected, json_str, run, still_pending};

const LIVE: &str = "/v1/sessions/conv_a/live-mcp-servers";
const PH: &str = "/v1/hosts/parent_host/mcp-servers";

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
    let mk = |s: &&str| {
        let (n, t) = s.split_once(':').unwrap();
        AgentMcpServer {
            name: n.into(),
            description: None,
            transport: t.into(),
        }
    };
    let servers = specs.iter().map(mk).collect();
    SourceRead::Loaded(AgentMcp {
        servers,
        loads_user_settings,
    })
}
fn live(name: &str, status: &str) -> LiveMcpServer {
    let error = (status == "failed").then(|| "spawn failed".to_owned());
    LiveMcpServer {
        name: name.into(),
        status: status.into(),
        error,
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
fn hit_reg(c: &crate::ClientCore<RouteTransport>) -> bool {
    c.transport()
        .lines()
        .iter()
        .any(|l| l.contains("/mcp-registry/"))
}

#[test]
fn host_rows_merge_sign_in_and_live_state() {
    let raw_h = [
        "docs||kit|sign_in_required|https://sign.example.com/a",
        "files|||connected",
        "notes|||sign_in_required|file:///etc",
        "other|codex",
    ];
    let hosts = Vec::from(raw_h.map(host));
    let lives = vec![
        live("plugin:kit:docs", "needs-auth"),
        live("project", "failed"),
    ];
    let p = panel_of(|s| {
        s.claude_sdk = true;
        s.agent = Some(agent(&[], true));
        s.host = Some(SourceRead::Loaded(hosts));
        s.live = Some(SourceRead::Loaded(LiveMcpRead::Live(lives)));
    });
    assert_eq!(names(&p), ["docs", "files", "notes", "project"]);
    let (docs, files, notes, proj) = (&p.rows[0], &p.rows[1], &p.rows[2], &p.rows[3]);
    let desc = "kit plugin · mcp.example.com";
    assert_eq!(docs.description.as_deref(), Some(desc));
    assert_eq!(docs.account, Some(McpAccount::SignInRequired));
    assert_eq!(docs.live_name.as_deref(), Some("plugin:kit:docs"));
    let url = McpSignIn::Url {
        url: "https://sign.example.com/a".into(),
    };
    assert_eq!(docs.sign_in, Some(url));
    let nl = McpLive {
        status: "not-loaded".into(),
        error: None,
    };
    assert!(files.live == Some(nl) && notes.sign_in.is_none());
    let err = proj.live.as_ref().and_then(|l| l.error.as_deref());
    assert!(proj.key == "live:project" && err == Some("spawn failed"));
    assert!(p.poll_after_ms == Some(5_000) && p.status.is_none());
}

#[test]
fn agent_rows_dedup_host_and_apply_registry_state() {
    let svc = |id: &str, auth: &str| McpService {
        id: id.into(),
        title: id.into(),
        description: Some(format!("The {id} service")),
        auth: auth.into(),
        connected: false,
        tools: Vec::new(),
    };
    let ag = [
        "docs:http",
        "search:registry",
        "vault:registry",
        "gone:registry",
    ];
    let h2 = vec![
        host("docs||kit|connected"),
        host("docs|||sign_in_required|https://sign.example.com/b"),
    ];
    let regs = vec![svc("search", "oauth"), svc("vault", "bearer")];
    let m = panel_of(|s| {
        s.agent = Some(agent(&ag, true));
        s.host = Some(SourceRead::Loaded(h2));
        s.registry = Some(SourceRead::Loaded(regs));
    });
    assert_eq!(m.rows.iter().filter(|r| r.name == "docs").count(), 1);
    let r0 = &m.rows[0];
    assert!(r0.key == "host:plugin:kit:docs" && r0.account.is_none());
    assert_eq!(
        r0.description.as_deref(),
        Some("kit plugin · mcp.example.com")
    );
    let reg = |id: &str, typed| {
        Some(McpSignIn::Registry {
            service_id: id.into(),
            typed,
        })
    };
    assert_eq!(m.rows[1].account, Some(McpAccount::SignInRequired));
    assert!(m.rows[1].sign_in == reg("search", false) && m.rows[2].sign_in == reg("vault", true));
    assert_eq!(m.rows[3].account, Some(McpAccount::Unavailable));
}

#[test]
fn panel_status_messages_and_settings_target() {
    let mut pinned = host("pinned");
    pinned.managed = true;
    let failed = panel_of(|s| {
        s.claude_sdk = true;
        s.agent = Some(SourceRead::Failed);
        s.host = Some(SourceRead::Loaded(vec![host("mine"), pinned]));
        s.live = Some(SourceRead::Loaded(LiveMcpRead::NotRunning));
    });
    assert_eq!(names(&failed), ["pinned"]);
    let st = failed.status.as_deref().unwrap();
    assert!(st.contains("only managed MCP servers") && st.contains("send a message to start it"));
    let no_host = panel_of(|s| s.has_host = false);
    assert!(no_host.status.as_deref().unwrap().contains("no known host"));
    let unread = panel_of(|s| {
        s.agent = Some(agent(&["search:registry"], true));
        (s.host, s.registry) = (Some(SourceRead::Failed), Some(SourceRead::Failed));
    });
    let st = unread.status.as_deref().unwrap();
    assert!(st.contains("from this session’s host") && st.contains("service connections"));
    let live_p = LiveMcpRead::Live(vec![live("a", "pending")]);
    let poll = panel_of(|s| s.live = Some(SourceRead::Loaded(live_p))).poll_after_ms;
    assert_eq!(poll, Some(2_000));
    let targets = [
        "codex-native|h1|codex-native|h1",
        "native-pi||native-pi|",
        "claude-sdk|h1|claude-native|h1",
        "claude-sdk|||",
        "openai-agents|h2||h2",
    ];
    for spec in targets {
        let p: Vec<_> = spec.split('|').collect();
        let got = mcp_settings_target(part(&p, 0), part(&p, 1));
        assert_eq!(
            got,
            (
                part(&p, 2).map(str::to_owned),
                part(&p, 3).map(str::to_owned)
            )
        );
    }
}

#[test]
fn session_mcp_panel_fetches_sources_handles_404_live_and_reconnects() {
    let t = RouteTransport::local();
    let specs = [
        r#"/v1/info|{"single_user":true,"accounts_enabled":false,"enabled_connections":["mcp"]}"#,
        r#"/v1/agents/agent_1|{"name":"Helper","loads_user_settings":true,"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
        r#"/v1/hosts/h1/mcp-servers|{"mcp_servers":[{"name":"docs","harness":"claude","auth_status":"connected"}]}"#,
        r#"/v1/mcp-registry/services|{"data":[{"id":"search","title":"Search","auth":"oauth","connected":true}]}"#,
        r#"/v1/sessions/conv_a/live-mcp-servers|{"live":true,"servers":[{"name":"docs","status":"connected"}]}"#,
    ];
    stubs(&t, &specs);
    let rec_ok = r#"{"live":true,"servers":[],"reconnect_error":"token expired"}"#;
    let rec_409 = r#"{"error":{"message":"This session's agent isn't running yet."}}"#;
    let rec_url = format!("{LIVE}/reconnect");
    t.queue("POST", &rec_url, [(200, rec_ok), (409, rec_409)]);
    let c = connected(t);
    let p = run(c.session_mcp_panel(sess("conv_a|agent_1|claude-sdk|h1"))).unwrap();
    assert_eq!(p.settings_harness.as_deref(), Some("claude-native"));
    assert_eq!(p.settings_host_id.as_deref(), Some("h1"));
    assert_eq!(names(&p), ["docs", "search"]);
    let r0 = p.rows[0].live.as_ref().map(|l| l.status.as_str());
    assert!(r0 == Some("connected") && p.rows[1].account == Some(McpAccount::Connected));
    let rec = || run(c.reconnect_live_mcp_server("conv_a", "docs"));
    assert_eq!(rec(), Ok(Some("token expired".into())));
    assert!(matches!(rec(), Err(E::Rejected { status: 409, .. })));
    assert_eq!(c.transport().last_body(), json_str(r#"{"name":"docs"}"#));
    let bad = run(c.session_mcp_panel(sess("a/b|agent_1|claude-sdk|h1")));
    assert!(matches!(bad, Err(E::InvalidIdentifier { .. })));
    let old = RouteTransport::local();
    old.on("GET", LIVE, 404, r#"{"detail":"Not Found"}"#);
    let empty = run(connected(old).session_mcp_panel(sess("conv_a||claude-sdk"))).unwrap();
    assert_eq!((empty.rows.len(), empty.status), (0, None));
}

#[test]
fn worker_inherits_parent_host_and_disconnect_cancels_panel_read() {
    let t = RouteTransport::local();
    let specs = [
        r#"/v1/sessions|{"object":"list","data":[{"id":"worker","status":"idle","created_at":1,"parent_session_id":"parent"}],"has_more":false}"#,
        r#"/v1/sessions/parent|{"id":"parent","status":"idle","created_at":1,"host_id":"parent_host","items":[]}"#,
        r#"/v1/hosts/parent_host/mcp-servers|{"mcp_servers":[{"name":"browser","harness":"codex"},{"name":"elsewhere","harness":"claude"}]}"#,
        r#"/v1/agents/agent_1|{"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
    ];
    stubs(&t, &specs);
    let c = connected(t);
    run(c.sessions()).unwrap();
    let s = sess("worker|agent_1|native-codex");
    let p = run(c.session_mcp_panel(s)).unwrap();
    assert_eq!(p.settings_host_id.as_deref(), Some("parent_host"));
    assert_eq!(names(&p), ["browser", "search"]);
    assert!(
        p.rows
            .iter()
            .all(|r| r.live.is_none() && r.sign_in.is_none())
    );
    assert!(!hit_reg(&c));
    c.transport().ok(PH, r#"{"mcp_servers":[]}"#);
    assert_eq!(run(c.session_mcp_panel(s)).unwrap().rows.len(), 1);
    let t = RouteTransport::local();
    let gate = t.gate("GET", "/v1/hosts/host_a/mcp-servers");
    let g_specs = [
        r#"/v1/hosts/host_a/mcp-servers|{"mcp_servers":[]}"#,
        r#"/v1/agents/agent_a|{"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
    ];
    stubs(&t, &g_specs);
    let c = connected(t);
    let mut pending = pin!(c.session_mcp_panel(sess("conv_a|agent_a|codex-native|host_a")));
    assert!(still_pending(pending.as_mut()));
    c.disconnect();
    gate.open();
    assert!(run(pending) == Err(E::NotConnected) && !hit_reg(&c));
}
