//! MCP tool probe: request payload, connection states and status mapping.

use futures::executor::block_on;
use serde_json::json;

use super::mcp_tools::{McpConnection, McpToolsRead};
use super::test_support::{Reply, RouteTransport, body_json, connected};

const PROBE: &str = "/v1/hosts/h1/mcp-servers/tools";

#[test]
fn probe_lists_tools_and_maps_connection_and_error_states() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        PROBE,
        vec![
            Reply::json(200, r#"{"tools":[{"name":"search","description":"Find pages"},{"name":"fetch","description":" "}],"connection":"connected","truncated":true}"#),
            Reply::json(200, r#"{"tools":[],"connection":"needs_auth","truncated":false}"#),
            Reply::json(404, r#"{"detail":"Not Found"}"#),
            Reply::json(501, r#"{"detail":"update the host to list MCP tools"}"#),
            Reply::json(503, r#"{"detail":"host MCP probe capacity exhausted"}"#),
        ],
    );
    let core = connected(transport);
    let probe = |plugin| block_on(core.mcp_server_tools("h1", "claude", "docs", plugin, None));
    let Ok(McpToolsRead::Probed(found)) = probe(Some("kit")) else {
        panic!("expected tools")
    };
    assert!(found.connection == McpConnection::Connected && found.truncated);
    assert_eq!(
        (
            found.tools[0].description.as_deref(),
            found.tools[1].description.as_deref()
        ),
        (Some("Find pages"), None)
    );
    let Ok(McpToolsRead::Probed(locked)) = probe(None) else {
        panic!("expected needs_auth")
    };
    assert_eq!(locked.connection, McpConnection::NeedsAuth);
    assert_eq!(probe(None), Ok(McpToolsRead::RouteMissing));
    assert_eq!(probe(None), Ok(McpToolsRead::HostOutdated));
    assert_eq!(probe(None), Ok(McpToolsRead::Busy));
    assert_eq!(
        body_json(&core.transport().writes()[0]),
        json!({"harness": "claude", "server": "docs", "plugin": "kit"})
    );
}
