//! MCP tool probe: request payload, connection states and status mapping.

use super::mcp_tools::{McpConnection as Conn, McpToolsRead as R};
use crate::client::test_support::prelude::*;

#[test]
fn probe_lists_tools_and_maps_connection_and_error_states() {
    let c = core_queue(
        "POST",
        "/v1/hosts/h1/mcp-servers/tools",
        [
            (
                200,
                r#"{"tools":[{"name":"search","description":"Find pages"},{"name":"fetch","description":" "}],"connection":"connected","truncated":true}"#,
            ),
            (
                200,
                r#"{"tools":[],"connection":"needs_auth","truncated":false}"#,
            ),
            (404, r#"{"detail":"Not Found"}"#),
            (501, r#"{"detail":"update the host to list MCP tools"}"#),
            (503, r#"{"detail":"host MCP probe capacity exhausted"}"#),
        ],
    );
    let probe = |p| run(c.mcp_server_tools("h1", "claude", "docs", p, None));
    let Ok(R::Probed(found)) = probe(Some("kit")) else {
        panic!("expected tools")
    };
    let Ok(R::Probed(locked)) = probe(None) else {
        panic!("expected needs_auth")
    };
    assert!(found.truncated);
    eqs! {
        (found.connection, found.tools[0].description.as_deref(), found.tools[1].description.as_deref(), locked.connection) => (Conn::Connected, Some("Find pages"), None, Conn::NeedsAuth);
        (probe(None), probe(None), probe(None)) => (Ok(R::RouteMissing), Ok(R::HostOutdated), Ok(R::Busy));
        c.transport().write_bodies()[0] => json!({"harness": "claude", "server": "docs", "plugin": "kit"});
    }
}
