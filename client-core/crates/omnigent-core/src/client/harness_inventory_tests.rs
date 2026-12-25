//! A harness's MCP servers, skills, and plugins on a host, in main's wire shapes.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::super::SessionError as E;
use super::super::test_support::{RouteTransport, connected, json_str, path_of, query_value, run};
use super::{
    HostMcpServer, HostPlugin, InventoryRead, McpRow, McpSwitch, harness_inventory,
    inventory_family, mcp_server_display_name, skill_pages_open,
};
use crate::slash::Skill;

const MCP: &str = "/v1/hosts/h1/mcp-servers";
const PLUGINS: &str = "/v1/hosts/h1/plugins";

fn skill(name: &str) -> Skill {
    Skill {
        name: name.into(),
        description: format!("about {name}"),
        display_name: None,
    }
}
fn server(name: &str, harness: &str, plugin: &str) -> HostMcpServer {
    HostMcpServer {
        name: name.into(),
        harness: harness.into(),
        plugin: (!plugin.is_empty()).then(|| plugin.to_owned()),
        source_id: None,
        url_host: Some("mcp.example.com".into()),
        enabled: None,
        managed: false,
        locked: false,
        auth_status: None,
        sign_in_url: None,
    }
}
fn host_plugin(id: Option<&str>, name: &str, mkt: &str, enabled: bool) -> HostPlugin {
    HostPlugin {
        id: id.map(str::to_owned),
        name: name.into(),
        marketplace: mkt.into(),
        version: None,
        description: None,
        enabled,
        skills: Vec::new(),
        mcp_servers: Vec::new(),
        has_skill_entries: false,
        has_mcp_entries: false,
        has_hooks: false,
        has_commands: false,
    }
}

#[test]
fn grouping_plugin_notices_and_inventory_isolation() {
    assert_eq!(
        [
            inventory_family("claude-native"),
            inventory_family("gemini-native")
        ],
        [Some("claude"), None]
    );
    assert!(skill_pages_open("codex") && !skill_pages_open("pi"));
    assert_eq!(mcp_server_display_name("github"), "GitHub");
    let srvs = [
        server("linear", "claude", ""),
        server("lint", "claude", "toolkit"),
        server("other", "codex", ""),
    ];
    let inv = harness_inventory(
        "claude",
        &srvs,
        &[skill("review"), skill("toolkit:lint")],
        None,
    );
    let ids: Vec<_> = inv.mcp_servers.iter().map(|r| r.id.as_str()).collect();
    assert_eq!(ids, ["claude:linear", "claude:plugin:toolkit:lint"]);
    assert!(inv.skills.len() == 1 && inv.plugins[0].detail == "1 skill · 1 MCP");
    let mut off = server("db", "claude", "data");
    (off.enabled, off.source_id) = (Some(false), Some("m1".into()));
    let mut data_p = host_plugin(Some("p1"), "data", "official", true);
    data_p.version = Some("1.2".into());
    data_p.skills = vec![(Some("s1".into()), "query".into())];
    data_p.mcp_servers = vec![(Some("m1".into()), "db".into())];
    (
        data_p.has_skill_entries,
        data_p.has_mcp_entries,
        data_p.has_hooks,
    ) = (true, true, true);
    let old_p = host_plugin(None, "old", "community", false);
    let inv = harness_inventory("claude", &[off], &[], Some(&[data_p, old_p]));
    assert!(inv.plugins[0].mcp_servers[0].is_off && inv.plugins[0].detail.contains("Hooks"));
    assert!(
        inv.plugins[1]
            .mcp_notice
            .as_deref()
            .unwrap()
            .contains("disabled")
    );

    let t = RouteTransport::local();
    t.queue("GET", MCP, [
        (501, r#"{"detail":"update host"}"#),
        (200, r#"{"mcp_servers":[{"name":"github","harness":"claude","transport":"http","scope":"user","managed":false,"enabled":"false","locked":false,"url_host":"api.example.com"}]}"#),
    ]);
    t.queue("GET", PLUGINS, [
        (404, r#"{"detail":"not found"}"#),
        (501, r#"{"detail":"update host"}"#),
        (200, r#"{"plugins":[{"id":"p1","harness":"claude","name":"data","marketplace":"m","enabled":true,"skills":["q"],"mcp_servers":[],"has_hooks":false,"has_commands":true,"skill_entries":[{"id":"s1","name":"q"}]}]}"#),
    ]);
    t.ok(
        "/v1/skills",
        r#"{"skills":[{"name":"review","description":"Review"}],"warnings":[]}"#,
    );
    t.ok(
        "/v1/hosts/h1/harnesses/claude-native/skills/data:q",
        r##"{"name":"data:q","description":"Q","content":"# Q","truncated":true}"##,
    );
    let c = connected(t);
    let r = run(c.host_harness_inventory("h1", "claude-native")).unwrap();
    assert!(r.mcp_servers == InventoryRead::Unsupported && r.skills == InventoryRead::Loaded);
    let sreq = c
        .transport()
        .taken()
        .into_iter()
        .find(|r| path_of(r) == "/v1/skills")
        .unwrap();
    assert_eq!(
        query_value(&sreq, "harness").as_deref(),
        Some("claude-native")
    );
    assert!(matches!(
        run(c.host_harness_inventory("h1", "gemini-native")),
        Err(E::InvalidInput { .. })
    ));
    assert_eq!(
        run(c.host_mcp_servers("h1")).unwrap()[0].enabled,
        Some(false)
    );
    assert_eq!(run(c.host_plugins("h1")), Ok(None));
    assert!(run(c.host_plugins("h1")).unwrap().unwrap()[0].has_skill_entries);
    let sc = run(c.host_skill_content("h1", "claude-native", "data:q", Some("s1"))).unwrap();
    assert!(sc.truncated && sc.content == "# Q");
}

#[test]
fn mcp_switch_toggles_unlocked_servers_and_blocks_locked() {
    let t = RouteTransport::local();
    let list = r#"{"mcp_servers":[{"name":"github","harness":"claude","transport":"http","scope":"user","enabled":true,"locked":false},{"name":"jira","harness":"codex","transport":"http","scope":"user","enabled":false,"locked":true},{"name":"notes","harness":"pi","transport":"stdio","scope":"user","enabled":true}]}"#;
    let tog = r#"{"server":{"name":"github","harness":"claude","transport":"http","scope":"user","enabled":false,"locked":false}}"#;
    t.ok(MCP, list).ok("/v1/hosts/h1/mcp-servers/enabled", tog);
    let c = connected(t);
    let srvs = run(c.host_mcp_servers("h1")).unwrap();
    let sw: Vec<_> = srvs.iter().map(HostMcpServer::has_switch).collect();
    assert!(sw == [true, true, false] && srvs[1].locked);
    let mk_sw = |h: &str, enabled, locked| McpSwitch {
        harness: h.into(),
        enabled,
        locked,
    };
    let row = McpRow {
        id: "claude:github".into(),
        title: "GitHub".into(),
        detail: None,
        plugin: Some("tools".into()),
        is_off: false,
        name: "github".into(),
        source_id: Some("s1".into()),
        switch: Some(mk_sw("claude", true, false)),
    };
    assert_eq!(
        run(c.set_host_mcp_server_enabled("h1", &row, false))
            .unwrap()
            .enabled,
        Some(false)
    );
    let want = r#"{"harness":"claude","server":"github","plugin":"tools","source_id":"s1","enabled":false}"#;
    assert_eq!(c.transport().last_body(), json_str(want));
    let locked = McpRow {
        switch: Some(mk_sw("codex", false, true)),
        ..row
    };
    assert!(matches!(
        run(c.set_host_mcp_server_enabled("h1", &locked, true)),
        Err(E::InvalidIdentifier { .. })
    ));
    assert_eq!(c.transport().writes().len(), 1);
}
