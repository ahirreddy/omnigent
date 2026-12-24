//! A harness's MCP servers, skills, and plugins on a host, in main's wire shapes.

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
fn q_specs(t: &RouteTransport, path: &str, specs: &[&str]) {
    t.queue(
        "GET",
        path,
        specs.iter().copied().map(|spec| {
            let (st, body) = spec.split_once('|').unwrap();
            (st.parse::<u16>().unwrap(), body)
        }),
    );
}

#[test]
fn families_display_names_grouping_and_plugin_notices() {
    let fams = ["claude-native", "pi-native", "gemini-native"].map(inventory_family);
    assert!(fams == [Some("claude"), Some("pi"), None] && skill_pages_open("codex"));
    assert!(!skill_pages_open("pi"));
    let names = ["github", "PAGERDUTY", "My-Server"].map(mcp_server_display_name);
    assert_eq!(names, ["GitHub", "PagerDuty", "my-server"]);
    let srvs = [
        server("linear", "claude", ""),
        server("lint", "claude", "toolkit"),
        server("other", "codex", ""),
    ];
    let sks = [skill("review"), skill("toolkit:lint")];
    let inv = harness_inventory("claude", &srvs, &sks, None);
    let ids: Vec<_> = inv.mcp_servers.iter().map(|r| r.id.as_str()).collect();
    assert_eq!(ids, ["claude:linear", "claude:plugin:toolkit:lint"]);
    assert_eq!(inv.mcp_servers[0].title, "Linear");
    let det = "toolkit plugin · mcp.example.com";
    assert_eq!(inv.mcp_servers[1].detail.as_deref(), Some(det));
    assert!(inv.skills.len() == 1 && inv.skills[0].name == "review");
    let p = &inv.plugins[0];
    assert!(p.id == "claude:toolkit" && p.detail == "1 skill · 1 MCP");
    assert_eq!(p.skills[0].title, "lint");
    let mut off = server("db", "claude", "data");
    (off.enabled, off.source_id) = (Some(false), Some("m1".into()));
    let mut data_p = host_plugin(Some("p1"), "data", "official", true);
    (data_p.version, data_p.description) = (Some("1.2".into()), Some("Data tools".into()));
    data_p.skills = vec![(Some("s1".into()), "query".into())];
    data_p.mcp_servers = vec![(Some("m1".into()), "db".into())];
    (
        data_p.has_skill_entries,
        data_p.has_mcp_entries,
        data_p.has_hooks,
    ) = (true, true, true);
    let mut old_p = host_plugin(None, "old", "community", false);
    old_p.skills = vec![(None, "a".into()), (None, "b".into())];
    let inv = harness_inventory("claude", &[off], &[], Some(&[data_p, old_p]));
    let (data, old) = (&inv.plugins[0], &inv.plugins[1]);
    let want_det = "v1.2 · official · Enabled · 1 skill · 1 MCP · Hooks";
    assert_eq!(data.detail, want_det);
    let s0 = &data.skills[0];
    assert!(s0.source_id.as_deref() == Some("s1") && s0.name == "data:query");
    assert!(data.mcp_servers[0].is_off && data.skills_notice.is_none());
    let disabled = "This plugin is disabled. Enable it in Claude Code to inspect MCP tools.";
    assert!(old.id == "claude:old@community" && old.mcp_notice.as_deref() == Some(disabled));
    assert!(old.skills_notice.as_deref().unwrap().starts_with("Update"));
}

#[test]
fn host_inventory_isolates_failures_and_reads_mcp_plugins_and_skills() {
    let t = RouteTransport::local();
    let mcp_s = [
        r#"501|{"detail":"update host"}"#,
        r#"200|{"mcp_servers":[{"name":"github","harness":"claude","transport":"http","scope":"user","managed":false,"enabled":"false","locked":false,"url_host":"api.example.com"}]}"#,
    ];
    let plug_s = [
        r#"404|{"detail":"not found"}"#,
        r#"501|{"detail":"update host"}"#,
        r#"200|{"plugins":[{"id":"p1","harness":"claude","name":"data","marketplace":"m","enabled":true,"skills":["q"],"mcp_servers":[],"has_hooks":false,"has_commands":true,"skill_entries":[{"id":"s1","name":"q"}]}]}"#,
    ];
    q_specs(&t, MCP, &mcp_s);
    q_specs(&t, PLUGINS, &plug_s);
    let skills_body = r#"{"skills":[{"name":"review","description":"Review diff"}],"warnings":[]}"#;
    let content_body =
        r##"{"name":"data:q","description":"Query","content":"# Q","truncated":true}"##;
    t.ok("/v1/skills", skills_body);
    t.ok(
        "/v1/hosts/h1/harnesses/claude-native/skills/data:q",
        content_body,
    );
    let c = connected(t);
    let r = run(c.host_harness_inventory("h1", "claude-native")).unwrap();
    assert!(r.mcp_servers == InventoryRead::Unsupported && r.skills == InventoryRead::Loaded);
    assert_eq!(r.plugins, InventoryRead::Loaded);
    let taken = c.transport().taken();
    let sreq = taken.iter().find(|r| path_of(r) == "/v1/skills").unwrap();
    let q = |k| query_value(sreq, k);
    assert!(q("path").as_deref() == Some("~") && q("harness").as_deref() == Some("claude-native"));
    let bad = run(c.host_harness_inventory("h1", "gemini-native"));
    assert!(matches!(bad, Err(E::InvalidInput { .. })));
    let srvs = run(c.host_mcp_servers("h1")).unwrap();
    assert_eq!(srvs[0].enabled, Some(false));
    assert_eq!(srvs[0].url_host.as_deref(), Some("api.example.com"));
    assert_eq!(run(c.host_plugins("h1")), Ok(None));
    let ps = run(c.host_plugins("h1")).unwrap().unwrap();
    assert!(ps[0].has_skill_entries && !ps[0].has_mcp_entries);
    let sc = run(c.host_skill_content("h1", "claude-native", "data:q", Some("s1"))).unwrap();
    assert!(sc.truncated && sc.content == "# Q");
    let last = c.transport().taken().pop().unwrap();
    assert_eq!(query_value(&last, "source_id").as_deref(), Some("s1"));
}

#[test]
fn mcp_switch_toggles_unlocked_servers_and_blocks_locked() {
    let t = RouteTransport::local();
    let list = r#"{"mcp_servers":[{"name":"github","harness":"claude","transport":"http","scope":"user","enabled":true,"locked":false},{"name":"jira","harness":"codex","transport":"http","scope":"user","enabled":false,"locked":true},{"name":"notes","harness":"pi","transport":"stdio","scope":"user","enabled":true},{"name":"docs","harness":"claude","transport":"http","scope":"user"}]}"#;
    let tog = r#"{"server":{"name":"github","harness":"claude","transport":"http","scope":"user","enabled":false,"locked":false}}"#;
    t.ok(MCP, list).ok("/v1/hosts/h1/mcp-servers/enabled", tog);
    let c = connected(t);
    let srvs = run(c.host_mcp_servers("h1")).unwrap();
    let sw: Vec<_> = srvs.iter().map(HostMcpServer::has_switch).collect();
    assert!(sw == [true, true, false, false] && srvs[1].locked && !srvs[1].managed);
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
    let set = |r: &McpRow, on| run(c.set_host_mcp_server_enabled("h1", r, on));
    assert_eq!(set(&row, false).unwrap().enabled, Some(false));
    let want = r#"{"harness":"claude","server":"github","plugin":"tools","source_id":"s1","enabled":false}"#;
    assert_eq!(c.transport().last_body(), json_str(want));
    for switch in [None, Some(mk_sw("codex", false, true))] {
        let next = McpRow {
            switch,
            ..row.clone()
        };
        assert!(matches!(set(&next, true), Err(E::InvalidIdentifier { .. })));
    }
    assert_eq!(c.transport().writes().len(), 1);
}
