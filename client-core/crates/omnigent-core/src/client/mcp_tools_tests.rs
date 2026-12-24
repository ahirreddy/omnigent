//! MCP tool probe: request payload, connection states and status mapping.

use serde_json::json;

use super::mcp_tools::{McpConnection as Conn, McpToolsRead as R};
use super::test_support::{RouteTransport, connected, run};

#[test]
fn probe_lists_tools_and_maps_connection_and_error_states() {
    let ok = r#"{"tools":[{"name":"search","description":"Find pages"},{"name":"fetch","description":" "}],"connection":"connected","truncated":true}"#;
    let auth = r#"{"tools":[],"connection":"needs_auth","truncated":false}"#;
    let nf = r#"{"detail":"Not Found"}"#;
    let old = r#"{"detail":"update the host to list MCP tools"}"#;
    let busy = r#"{"detail":"host MCP probe capacity exhausted"}"#;
    let t = RouteTransport::local();
    let replies = [(200, ok), (200, auth), (404, nf), (501, old), (503, busy)];
    t.queue("POST", "/v1/hosts/h1/mcp-servers/tools", replies);
    let c = connected(t);
    let probe = |p| run(c.mcp_server_tools("h1", "claude", "docs", p, None));
    let Ok(R::Probed(found)) = probe(Some("kit")) else {
        panic!("expected tools")
    };
    assert!(found.connection == Conn::Connected && found.truncated);
    assert!(
        found.tools[0].description.as_deref() == Some("Find pages")
            && found.tools[1].description.is_none()
    );
    let Ok(R::Probed(locked)) = probe(None) else {
        panic!("expected needs_auth")
    };
    assert_eq!(locked.connection, Conn::NeedsAuth);
    for want in [R::RouteMissing, R::HostOutdated, R::Busy] {
        assert_eq!(probe(None), Ok(want));
    }
    let want = json!({"harness": "claude", "server": "docs", "plugin": "kit"});
    assert_eq!(c.transport().write_bodies()[0], want);
}
