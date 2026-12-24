//! A started session's `/mcp` panel, merged as the web's composer merges it.

use std::pin::pin;

use futures::executor::block_on;
use serde_json::json;

use super::{
    AgentMcp, AgentMcpServer, LiveMcpRead, LiveMcpServer, McpAccount, McpLive, McpPanelSession,
    McpPanelSources, McpSignIn, SourceRead, mcp_panel, mcp_settings_target,
};
use crate::client::SessionError;
use crate::client::harness_inventory::HostMcpServer;
use crate::client::server_admin::McpService;
use crate::client::test_support::{Reply, RouteTransport, body_json, connected, still_pending};

fn host(name: &str, plugin: Option<&str>, auth: Option<&str>, url: Option<&str>) -> HostMcpServer {
    HostMcpServer {
        name: name.into(),
        harness: "claude".into(),
        plugin: plugin.map(str::to_owned),
        source_id: None,
        url_host: Some("mcp.example.com".into()),
        enabled: None,
        managed: false,
        locked: false,
        auth_status: auth.map(str::to_owned),
        sign_in_url: url.map(str::to_owned),
    }
}

fn agent(servers: &[(&str, &str)], loads_user_settings: bool) -> SourceRead<AgentMcp> {
    SourceRead::Loaded(AgentMcp {
        servers: servers
            .iter()
            .map(|(n, t)| AgentMcpServer {
                name: (*n).into(),
                description: None,
                transport: (*t).into(),
            })
            .collect(),
        loads_user_settings,
    })
}

fn live(name: &str, status: &str) -> LiveMcpServer {
    LiveMcpServer {
        name: name.into(),
        status: status.into(),
        error: (status == "failed").then(|| "spawn failed".to_owned()),
    }
}

fn service(id: &str, auth: &str, connected: bool) -> McpService {
    McpService {
        id: id.into(),
        title: id.into(),
        description: Some(format!("The {id} service")),
        auth: auth.into(),
        connected,
        tools: Vec::new(),
    }
}

fn sources() -> McpPanelSources {
    McpPanelSources {
        host_family: Some("claude".into()),
        has_host: true,
        claude_sdk: false,
        agent: None,
        host: None,
        registry: None,
        live: None,
    }
}

#[test]
fn host_rows_merge_sign_in_and_live_state() {
    let panel = mcp_panel(&McpPanelSources {
        claude_sdk: true,
        agent: Some(agent(&[], true)),
        host: Some(SourceRead::Loaded(vec![
            host(
                "docs",
                Some("kit"),
                Some("sign_in_required"),
                Some("https://sign.example.com/a"),
            ),
            host("files", None, Some("connected"), None),
            host("notes", None, Some("sign_in_required"), Some("file:///etc")),
            HostMcpServer {
                harness: "codex".into(),
                ..host("other", None, None, None)
            },
        ])),
        live: Some(SourceRead::Loaded(LiveMcpRead::Live(vec![
            live("plugin:kit:docs", "needs-auth"),
            live("project", "failed"),
        ]))),
        ..sources()
    });
    assert_eq!(
        panel
            .rows
            .iter()
            .map(|r| r.name.as_str())
            .collect::<Vec<_>>(),
        ["docs", "files", "notes", "project"]
    );
    let docs = &panel.rows[0];
    assert_eq!(
        (
            docs.description.as_deref(),
            docs.account,
            docs.live_name.as_deref()
        ),
        (
            Some("kit plugin \u{00B7} mcp.example.com"),
            Some(McpAccount::SignInRequired),
            Some("plugin:kit:docs")
        )
    );
    assert_eq!(
        docs.sign_in,
        Some(McpSignIn::Url {
            url: "https://sign.example.com/a".into()
        })
    );
    assert_eq!(
        panel.rows[1].live,
        Some(McpLive {
            status: "not-loaded".into(),
            error: None
        })
    );
    assert_eq!(panel.rows[2].sign_in, None);
    assert_eq!(
        (
            panel.rows[3].key.as_str(),
            panel.rows[3].live.as_ref().and_then(|l| l.error.as_deref())
        ),
        ("live:project", Some("spawn failed"))
    );
    assert_eq!((panel.poll_after_ms, panel.status), (Some(5_000), None));
}

#[test]
fn agent_rows_dedup_host_and_apply_registry_state() {
    let panel = mcp_panel(&McpPanelSources {
        agent: Some(agent(
            &[
                ("docs", "http"),
                ("search", "registry"),
                ("vault", "registry"),
                ("gone", "registry"),
            ],
            true,
        )),
        host: Some(SourceRead::Loaded(vec![
            host("docs", Some("kit"), Some("connected"), None),
            host(
                "docs",
                None,
                Some("sign_in_required"),
                Some("https://sign.example.com/b"),
            ),
        ])),
        registry: Some(SourceRead::Loaded(vec![
            service("search", "oauth", false),
            service("vault", "bearer", false),
        ])),
        ..sources()
    });
    assert_eq!(panel.rows.iter().filter(|r| r.name == "docs").count(), 1);
    assert_eq!(
        (
            panel.rows[0].key.as_str(),
            panel.rows[0].account,
            panel.rows[0].description.as_deref()
        ),
        (
            "host:plugin:kit:docs",
            None,
            Some("kit plugin \u{00B7} mcp.example.com")
        )
    );
    assert_eq!(panel.rows[1].account, Some(McpAccount::SignInRequired));
    assert_eq!(
        panel.rows[1].sign_in,
        Some(McpSignIn::Registry {
            service_id: "search".into(),
            typed: false
        })
    );
    assert_eq!(
        panel.rows[2].sign_in,
        Some(McpSignIn::Registry {
            service_id: "vault".into(),
            typed: true
        })
    );
    assert_eq!(panel.rows[3].account, Some(McpAccount::Unavailable));
}

#[test]
fn panel_status_messages_and_settings_target() {
    let failed = mcp_panel(&McpPanelSources {
        claude_sdk: true,
        agent: Some(SourceRead::Failed),
        host: Some(SourceRead::Loaded(vec![
            host("mine", None, None, None),
            HostMcpServer {
                managed: true,
                ..host("pinned", None, None, None)
            },
        ])),
        live: Some(SourceRead::Loaded(LiveMcpRead::NotRunning)),
        ..sources()
    });
    assert_eq!(
        failed
            .rows
            .iter()
            .map(|r| r.name.as_str())
            .collect::<Vec<_>>(),
        ["pinned"]
    );
    assert!(failed.status.as_deref().is_some_and(
        |s| s.contains("only managed MCP servers") && s.contains("send a message to start it")
    ));

    assert!(
        mcp_panel(&McpPanelSources {
            has_host: false,
            ..sources()
        })
        .status
        .as_deref()
        .is_some_and(|s| s.contains("no known host"))
    );
    let unreadable = mcp_panel(&McpPanelSources {
        agent: Some(agent(&[("search", "registry")], true)),
        host: Some(SourceRead::Failed),
        registry: Some(SourceRead::Failed),
        ..sources()
    });
    assert!(unreadable.status.as_deref().is_some_and(|s| {
        s.contains("from this session\u{2019}s host") && s.contains("service connections")
    }));
    assert_eq!(
        mcp_panel(&McpPanelSources {
            live: Some(SourceRead::Loaded(LiveMcpRead::Live(vec![live(
                "a", "pending"
            )]))),
            ..sources()
        })
        .poll_after_ms,
        Some(2_000)
    );

    for (h, host_id, exp_h, exp_host) in [
        (
            Some("codex-native"),
            Some("h1"),
            Some("codex-native"),
            Some("h1"),
        ),
        (Some("native-pi"), None, Some("native-pi"), None),
        (
            Some("claude-sdk"),
            Some("h1"),
            Some("claude-native"),
            Some("h1"),
        ),
        (Some("claude-sdk"), None, None, None),
        (Some("openai-agents"), Some("h2"), None, Some("h2")),
    ] {
        assert_eq!(
            mcp_settings_target(h, host_id),
            (exp_h.map(str::to_owned), exp_host.map(str::to_owned))
        );
    }
}

#[test]
fn session_mcp_panel_fetches_sources_handles_404_live_and_reconnects() {
    let transport = RouteTransport::local();
    transport
        .ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"enabled_connections":["mcp"]}"#)
        .ok("/v1/agents/agent_1", r#"{"name":"Helper","loads_user_settings":true,"mcp_servers":[{"name":"search","transport":"registry"}]}"#)
        .ok("/v1/hosts/h1/mcp-servers", r#"{"mcp_servers":[{"name":"docs","harness":"claude","auth_status":"connected"}]}"#)
        .ok("/v1/mcp-registry/services", r#"{"data":[{"id":"search","title":"Search","auth":"oauth","connected":true}]}"#)
        .ok("/v1/sessions/conv_a/live-mcp-servers", r#"{"live":true,"servers":[{"name":"docs","status":"connected"}]}"#)
        .enqueue("POST", "/v1/sessions/conv_a/live-mcp-servers/reconnect", vec![
            Reply::json(200, r#"{"live":true,"servers":[],"reconnect_error":"token expired"}"#),
            Reply::json(409, r#"{"error":{"message":"This session's agent isn't running yet."}}"#),
        ]);
    let core = connected(transport);
    let session = McpPanelSession {
        session_id: "conv_a",
        agent_id: Some("agent_1"),
        harness: Some("claude-sdk"),
        host_id: Some("h1"),
    };
    let panel = block_on(core.session_mcp_panel(session)).unwrap();
    assert_eq!(
        (
            panel.settings_harness.as_deref(),
            panel.settings_host_id.as_deref()
        ),
        (Some("claude-native"), Some("h1"))
    );
    assert_eq!(
        panel
            .rows
            .iter()
            .map(|r| r.name.as_str())
            .collect::<Vec<_>>(),
        ["docs", "search"]
    );
    assert_eq!(
        (
            panel.rows[0].live.as_ref().map(|l| l.status.as_str()),
            panel.rows[1].account
        ),
        (Some("connected"), Some(McpAccount::Connected))
    );

    assert_eq!(
        block_on(core.reconnect_live_mcp_server("conv_a", "docs")),
        Ok(Some("token expired".into()))
    );
    assert!(matches!(
        block_on(core.reconnect_live_mcp_server("conv_a", "docs")),
        Err(SessionError::Rejected { status: 409, .. })
    ));
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"name": "docs"})
    );
    assert!(matches!(
        block_on(core.session_mcp_panel(McpPanelSession {
            session_id: "a/b",
            ..session
        })),
        Err(SessionError::InvalidIdentifier { .. })
    ));

    let old = RouteTransport::local();
    old.respond(
        None,
        "/v1/sessions/conv_a/live-mcp-servers",
        None,
        Reply::json(404, r#"{"detail":"Not Found"}"#),
    );
    let empty = block_on(connected(old).session_mcp_panel(McpPanelSession {
        session_id: "conv_a",
        agent_id: None,
        harness: Some("claude-sdk"),
        host_id: None,
    }))
    .unwrap();
    assert!(empty.rows.is_empty() && empty.status.is_none());
}

#[test]
fn worker_inherits_parent_host_and_disconnect_cancels_panel_read() {
    let transport = RouteTransport::local();
    transport
        .ok("/v1/sessions", r#"{"object":"list","data":[{"id":"worker","status":"idle","created_at":1,"parent_session_id":"parent"}],"has_more":false}"#)
        .ok("/v1/sessions/parent", r#"{"id":"parent","status":"idle","created_at":1,"host_id":"parent_host","items":[]}"#)
        .ok("/v1/hosts/parent_host/mcp-servers", r#"{"mcp_servers":[{"name":"browser","harness":"codex"},{"name":"elsewhere","harness":"claude"}]}"#)
        .ok("/v1/agents/agent_1", r#"{"mcp_servers":[{"name":"search","transport":"registry"}]}"#);
    let core = connected(transport);
    block_on(core.sessions()).unwrap();
    let session = McpPanelSession {
        session_id: "worker",
        agent_id: Some("agent_1"),
        harness: Some("native-codex"),
        host_id: None,
    };
    let panel = block_on(core.session_mcp_panel(session)).unwrap();
    assert_eq!(panel.settings_host_id.as_deref(), Some("parent_host"));
    assert_eq!(
        panel
            .rows
            .iter()
            .map(|r| r.name.as_str())
            .collect::<Vec<_>>(),
        ["browser", "search"]
    );
    assert!(
        panel
            .rows
            .iter()
            .all(|r| r.live.is_none() && r.sign_in.is_none())
    );
    assert!(
        !core
            .transport()
            .lines()
            .iter()
            .any(|l| l.contains("/mcp-registry/"))
    );

    core.transport()
        .ok("/v1/hosts/parent_host/mcp-servers", r#"{"mcp_servers":[]}"#);
    assert_eq!(
        block_on(core.session_mcp_panel(session))
            .unwrap()
            .rows
            .len(),
        1
    );

    let transport = RouteTransport::local();
    let gate = transport.gate("GET", "/v1/hosts/host_a/mcp-servers");
    transport
        .ok("/v1/hosts/host_a/mcp-servers", r#"{"mcp_servers":[]}"#)
        .ok(
            "/v1/agents/agent_a",
            r#"{"mcp_servers":[{"name":"search","transport":"registry"}]}"#,
        );
    let core = connected(transport);
    let mut pending = pin!(core.session_mcp_panel(McpPanelSession {
        session_id: "conv_a",
        agent_id: Some("agent_a"),
        harness: Some("codex-native"),
        host_id: Some("host_a")
    }));
    assert!(still_pending(pending.as_mut()));
    core.disconnect();
    gate.open();
    assert_eq!(block_on(pending), Err(SessionError::NotConnected));
    assert!(
        !core
            .transport()
            .lines()
            .iter()
            .any(|l| l.contains("/mcp-registry/"))
    );
}
