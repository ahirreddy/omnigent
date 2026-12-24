//! A harness's MCP servers, skills, and plugins on a host, in main's wire shapes.

use futures::executor::block_on;
use serde_json::json;

use super::super::SessionError;
use super::super::test_support::{Reply, RouteTransport, connected, path_of, query_value};
use super::{
    HostMcpServer, HostPlugin, InventoryRead, McpRow, McpSwitch, harness_inventory,
    inventory_family, mcp_server_display_name, skill_pages_open,
};
use crate::slash::Skill;

fn skill(name: &str) -> Skill {
    Skill {
        name: name.into(),
        description: format!("about {name}"),
        display_name: None,
    }
}

fn server(name: &str, harness: &str, plugin: Option<&str>) -> HostMcpServer {
    HostMcpServer {
        name: name.into(),
        harness: harness.into(),
        plugin: plugin.map(str::to_owned),
        source_id: None,
        url_host: Some("mcp.example.com".into()),
        enabled: None,
        managed: false,
        locked: false,
        auth_status: None,
        sign_in_url: None,
    }
}

#[test]
fn families_display_names_and_grouping_without_plugin_list() {
    assert_eq!(
        (
            inventory_family("claude-native"),
            inventory_family("pi-native"),
            inventory_family("gemini-native")
        ),
        (Some("claude"), Some("pi"), None)
    );
    assert!(skill_pages_open("codex") && !skill_pages_open("pi"));
    for (raw, want) in [
        ("github", "GitHub"),
        ("PAGERDUTY", "PagerDuty"),
        ("My-Server", "my-server"),
    ] {
        assert_eq!(mcp_server_display_name(raw), want);
    }

    let servers = [
        server("linear", "claude", None),
        server("lint", "claude", Some("toolkit")),
        server("other", "codex", None),
    ];
    let inventory = harness_inventory(
        "claude",
        &servers,
        &[skill("review"), skill("toolkit:lint")],
        None,
    );
    assert_eq!(
        inventory
            .mcp_servers
            .iter()
            .map(|r| r.id.as_str())
            .collect::<Vec<_>>(),
        ["claude:linear", "claude:plugin:toolkit:lint"]
    );
    assert_eq!(
        (
            inventory.mcp_servers[0].title.as_str(),
            inventory.mcp_servers[1].detail.as_deref()
        ),
        ("Linear", Some("toolkit plugin \u{00B7} mcp.example.com"))
    );
    assert_eq!(
        (inventory.skills.len(), inventory.skills[0].name.as_str()),
        (1, "review")
    );
    let plugin = &inventory.plugins[0];
    assert_eq!(
        (
            plugin.id.as_str(),
            plugin.detail.as_str(),
            plugin.skills[0].title.as_str()
        ),
        ("claude:toolkit", "1 skill \u{00B7} 1 MCP", "lint")
    );
}

#[test]
fn claudes_plugin_list_builds_details_and_notices() {
    let mut off = server("db", "claude", Some("data"));
    off.enabled = Some(false);
    off.source_id = Some("m1".into());
    let plugins = [
        HostPlugin {
            id: Some("p1".into()),
            name: "data".into(),
            marketplace: "official".into(),
            version: Some("1.2".into()),
            description: Some("Data tools".into()),
            enabled: true,
            skills: vec![(Some("s1".into()), "query".into())],
            mcp_servers: vec![(Some("m1".into()), "db".into())],
            has_skill_entries: true,
            has_mcp_entries: true,
            has_hooks: true,
            has_commands: false,
        },
        HostPlugin {
            id: None,
            name: "old".into(),
            marketplace: "community".into(),
            version: None,
            description: None,
            enabled: false,
            skills: vec![(None, "a".into()), (None, "b".into())],
            mcp_servers: Vec::new(),
            has_skill_entries: false,
            has_mcp_entries: false,
            has_hooks: false,
            has_commands: false,
        },
    ];
    let inventory = harness_inventory("claude", &[off], &[], Some(&plugins));
    let data = &inventory.plugins[0];
    assert_eq!(
        data.detail,
        "v1.2 \u{00B7} official \u{00B7} Enabled \u{00B7} 1 skill \u{00B7} 1 MCP \u{00B7} Hooks"
    );
    assert_eq!(
        (
            data.skills[0].source_id.as_deref(),
            data.skills[0].name.as_str()
        ),
        (Some("s1"), "data:query")
    );
    assert!(data.mcp_servers[0].is_off && data.skills_notice.is_none());
    let old = &inventory.plugins[1];
    assert_eq!(old.id, "claude:old@community");
    assert_eq!(
        old.mcp_notice.as_deref(),
        Some("This plugin is disabled. Enable it in Claude Code to inspect MCP tools.")
    );
    assert!(
        old.skills_notice
            .as_deref()
            .is_some_and(|text| text.starts_with("Update"))
    );
}

#[test]
fn host_inventory_isolates_failures_and_reads_mcp_plugins_and_skills() {
    let core = connected(RouteTransport::local());
    core.transport()
        .enqueue("GET", "/v1/hosts/h1/mcp-servers", vec![
            Reply::json(501, r#"{"detail":"update host"}"#),
            Reply::json(200, r#"{"mcp_servers":[{"name":"github","harness":"claude","transport":"http","scope":"user","managed":false,"enabled":"false","locked":false,"url_host":"api.example.com"}]}"#),
        ])
        .ok("/v1/skills", r#"{"skills":[{"name":"review","description":"Review diff"}],"warnings":[]}"#)
        .enqueue("GET", "/v1/hosts/h1/plugins", vec![
            Reply::json(404, r#"{"detail":"not found"}"#),
            Reply::json(501, r#"{"detail":"update host"}"#),
            Reply::json(200, r#"{"plugins":[{"id":"p1","harness":"claude","name":"data","marketplace":"m","enabled":true,"skills":["q"],"mcp_servers":[],"has_hooks":false,"has_commands":true,"skill_entries":[{"id":"s1","name":"q"}]}]}"#),
        ])
        .ok("/v1/hosts/h1/harnesses/claude-native/skills/data:q", r##"{"name":"data:q","description":"Query","content":"# Q","truncated":true}"##);

    let read = block_on(core.host_harness_inventory("h1", "claude-native")).unwrap();
    assert_eq!(
        (read.mcp_servers, read.skills, read.plugins),
        (
            InventoryRead::Unsupported,
            InventoryRead::Loaded,
            InventoryRead::Loaded
        )
    );
    let skills_req = core
        .transport()
        .taken()
        .into_iter()
        .find(|r| path_of(r) == "/v1/skills")
        .unwrap();
    assert_eq!(
        (
            query_value(&skills_req, "path").as_deref(),
            query_value(&skills_req, "harness").as_deref()
        ),
        (Some("~"), Some("claude-native"))
    );
    assert!(matches!(
        block_on(core.host_harness_inventory("h1", "gemini-native")),
        Err(SessionError::InvalidInput { .. })
    ));

    let servers = block_on(core.host_mcp_servers("h1")).unwrap();
    assert_eq!(
        (servers[0].enabled, servers[0].url_host.as_deref()),
        (Some(false), Some("api.example.com"))
    );
    assert_eq!(block_on(core.host_plugins("h1")), Ok(None));
    let plugins = block_on(core.host_plugins("h1")).unwrap().unwrap();
    assert!(plugins[0].has_skill_entries && !plugins[0].has_mcp_entries);

    let content =
        block_on(core.host_skill_content("h1", "claude-native", "data:q", Some("s1"))).unwrap();
    assert!(content.truncated && content.content == "# Q");
    assert_eq!(
        query_value(core.transport().taken().last().unwrap(), "source_id").as_deref(),
        Some("s1")
    );
}

#[test]
fn mcp_switch_toggles_unlocked_servers_and_blocks_locked() {
    let core = connected(RouteTransport::local());
    core.transport()
        .ok("/v1/hosts/h1/mcp-servers", r#"{"mcp_servers":[
            {"name":"github","harness":"claude","transport":"http","scope":"user","enabled":true,"locked":false},
            {"name":"jira","harness":"codex","transport":"http","scope":"user","enabled":false,"locked":true},
            {"name":"notes","harness":"pi","transport":"stdio","scope":"user","enabled":true},
            {"name":"docs","harness":"claude","transport":"http","scope":"user"}]}"#)
        .ok("/v1/hosts/h1/mcp-servers/enabled", r#"{"server":{"name":"github","harness":"claude","transport":"http","scope":"user","enabled":false,"locked":false}}"#);
    let servers = block_on(core.host_mcp_servers("h1")).unwrap();
    assert_eq!(
        servers
            .iter()
            .map(HostMcpServer::has_switch)
            .collect::<Vec<_>>(),
        [true, true, false, false]
    );
    assert!(servers[1].locked && !servers[1].managed);

    let row = McpRow {
        id: "claude:github".into(),
        title: "GitHub".into(),
        detail: None,
        plugin: Some("tools".into()),
        is_off: false,
        name: "github".into(),
        source_id: Some("s1".into()),
        switch: Some(McpSwitch {
            harness: "claude".into(),
            enabled: true,
            locked: false,
        }),
    };
    assert_eq!(
        block_on(core.set_host_mcp_server_enabled("h1", &row, false))
            .unwrap()
            .enabled,
        Some(false)
    );
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"harness": "claude", "server": "github", "plugin": "tools", "source_id": "s1", "enabled": false})
        ]
    );
    for switch in [
        None,
        Some(McpSwitch {
            harness: "codex".into(),
            enabled: false,
            locked: true,
        }),
    ] {
        let fixed = McpRow {
            switch,
            ..row.clone()
        };
        assert!(matches!(
            block_on(core.set_host_mcp_server_enabled("h1", &fixed, true)),
            Err(SessionError::InvalidIdentifier { .. })
        ));
    }
    assert_eq!(core.transport().writes().len(), 1);
}
