//! Import review: installed harnesses, credentials, active plugins and offline hosts.

use crate::client::SessionError as E;
use crate::client::test_support::{RouteTransport, connected, run};

fn hosts(status: &str) -> String {
    format!(
        r#"{{"hosts":[{{"host_id":"h1","name":"Work Mac","status":"{status}","configured_harnesses":{{"claude-native":true,"codex-native":"needs-auth","cursor-native":"binary-missing"}},"gateway_inference":{{"claude-native":true}}}}]}}"#
    )
}

#[test]
fn import_review_maps_installed_harnesses_credentials_plugins_and_offline() {
    let mcp = r#"{"mcp_servers":[{"name":"docs","harness":"claude","transport":"http","scope":"user"},{"name":"figma","harness":"claude","transport":"http","scope":"user","plugin":"design"}]}"#;
    let skills = r#"{"skills":[{"name":"toolkit:lint","description":""},{"name":"review","description":"Diff"}],"warnings":[]}"#;
    let plugins = r#"{"plugins":[{"name":"disabled-one","marketplace":"m","enabled":false}]}"#;
    let t = RouteTransport::local();
    t.ok("/v1/hosts", hosts("online"))
        .ok("/v1/hosts/h1/mcp-servers", mcp);
    t.ok("/v1/skills", skills)
        .on_ok("GET", "/v1/hosts/h1/plugins", plugins);
    let c = connected(t);
    let rev = run(c.import_review("h1")).unwrap();
    assert!(rev.online && rev.host_name == "Work Mac");
    let labels: Vec<_> = rev.harnesses.iter().map(|h| h.label.as_str()).collect();
    assert_eq!(labels, ["Claude Code", "Codex"]);
    let cl = &rev.harnesses[0];
    assert_eq!(cl.credential.as_deref(), Some("Databricks Unity Gateway"));
    assert!(cl.mcp_servers == ["docs", "Figma"] && cl.plugins == ["toolkit", "design"]);
    assert!(cl.skills == ["review"] && rev.harnesses[1].credential.is_none());
    assert_eq!(rev.harnesses[1].skills, ["review"]);
    c.transport().ok("/v1/hosts", hosts("offline"));
    let off = run(c.import_review("h1")).unwrap();
    assert!(!off.online);
    assert_eq!(off.harnesses.len(), 0);
    let miss = run(c.import_review("h2"));
    assert!(matches!(miss, Err(E::InvalidInput { .. })));
}
