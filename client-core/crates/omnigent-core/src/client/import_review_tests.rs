//! Import review: installed harnesses, credentials, active plugins and offline hosts.

use futures::executor::block_on;

use crate::client::SessionError;
use crate::client::test_support::{Reply, RouteTransport, connected};

fn hosts(status: &str) -> String {
    format!(
        r#"{{"hosts":[{{"host_id":"h1","name":"Work Mac","status":"{status}",
            "configured_harnesses":{{"claude-native":true,"codex-native":"needs-auth","cursor-native":"binary-missing"}},
            "gateway_inference":{{"claude-native":true}}}}]}}"#
    )
}

#[test]
fn import_review_maps_installed_harnesses_credentials_and_active_plugins() {
    let core = connected(RouteTransport::local());
    core.transport().ok("/v1/hosts", hosts("online"));
    core.transport().ok(
        "/v1/hosts/h1/mcp-servers",
        r#"{"mcp_servers":[{"name":"docs","harness":"claude","transport":"http","scope":"user"},
            {"name":"figma","harness":"claude","transport":"http","scope":"user","plugin":"design"}]}"#,
    );
    core.transport().ok(
        "/v1/skills",
        r#"{"skills":[{"name":"toolkit:lint","description":""},{"name":"review","description":"Diff"}],"warnings":[]}"#,
    );
    core.transport().respond(
        Some("GET"),
        "/v1/hosts/h1/plugins",
        None,
        Reply::json(
            200,
            r#"{"plugins":[{"name":"disabled-one","marketplace":"m","enabled":false}]}"#,
        ),
    );
    let review = block_on(core.import_review("h1")).unwrap();
    assert!(review.online && review.host_name == "Work Mac");
    assert_eq!(
        review
            .harnesses
            .iter()
            .map(|h| h.label.as_str())
            .collect::<Vec<_>>(),
        ["Claude Code", "Codex"]
    );
    let claude = &review.harnesses[0];
    assert_eq!(
        claude.credential.as_deref(),
        Some("Databricks Unity Gateway")
    );
    assert_eq!(claude.mcp_servers, ["docs", "Figma"]);
    assert_eq!(claude.plugins, ["toolkit", "design"]);
    assert_eq!(claude.skills, ["review"]);
    assert!(review.harnesses[1].credential.is_none() && review.harnesses[1].skills == ["review"]);
}

#[test]
fn offline_and_unknown_hosts_are_handled() {
    let core = connected(RouteTransport::local());
    core.transport().ok("/v1/hosts", hosts("offline"));
    let review = block_on(core.import_review("h1")).unwrap();
    assert!(!review.online && review.harnesses.is_empty());
    assert!(matches!(
        block_on(core.import_review("h2")),
        Err(SessionError::InvalidInput { .. })
    ));
}
