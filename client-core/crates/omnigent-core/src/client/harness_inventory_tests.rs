//! Host MCP server reads and import-review harness inventory grouping.

use super::super::test_support::prelude::*;
use super::{
    HostMcpServer, InventoryRead, harness_inventory, inventory_family, mcp_server_display_name,
};
use crate::slash::Skill;
use SessionError as E;

const MCP: &str = "/v1/hosts/h1/mcp-servers";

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
        url_host: Some("mcp.example.com".into()),
        managed: false,
        auth_status: None,
        sign_in_url: None,
    }
}

#[test]
fn grouping_and_inventory_reads() {
    let srvs = [
        server("linear", "claude", ""),
        server("lint", "claude", "toolkit"),
        server("other", "codex", ""),
    ];
    let inv = harness_inventory("claude", &srvs, &[skill("review"), skill("toolkit:lint")]);
    let c = core_local();
    c.transport()
        .queue(
            "GET",
            MCP,
            [
                (501, r#"{"detail":"update host"}"#),
                (
                    200,
                    r#"{"mcp_servers":[{"name":"github","harness":"claude","transport":"http","scope":"user","managed":false,"url_host":"api.example.com"}]}"#,
                ),
            ],
        )
        .ok(
            "/v1/skills",
            r#"{"skills":[{"name":"review","description":"Review"}],"warnings":[]}"#,
        );
    let r = run(c.host_inventory("h1", "claude-native")).unwrap();
    let sreq = c
        .transport()
        .taken()
        .into_iter()
        .find(|r| path_of(r) == "/v1/skills")
        .unwrap();
    let bad = run(c.host_inventory("h1", "gemini-native"));
    let host_srvs = run(c.host_mcp_servers("h1")).unwrap();
    asserts! {
        r.mcp_servers == InventoryRead::Unsupported && r.skills == InventoryRead::Loaded && r.plugins == InventoryRead::Loaded;
        host_srvs[0].url_host.as_deref() == Some("api.example.com");
    }
    chk! { bad => Err(E::InvalidInput { .. }); }
    eqs! {
        [inventory_family("claude-native"), inventory_family("gemini-native")] => [Some("claude"), None];
        (mcp_server_display_name("github").as_str(), inv.mcp_servers.as_slice(), inv.skills.as_slice(), inv.plugins.as_slice()) => (
            "GitHub", &["Linear".into(), "lint".into()][..], &["review".into()][..], &["toolkit".into()][..]
        );
        query_value(&sreq, "harness").as_deref() => Some("claude-native");
    }
}
