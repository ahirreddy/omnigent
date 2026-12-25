//! Import review: installed harnesses, credentials, active plugins and offline hosts.

use crate::client::test_support::prelude::*;
fn hosts(status: &str) -> String {
    format!(
        r#"{{"hosts":[{{"host_id":"h1","name":"Work Mac","status":"{status}","configured_harnesses":{{"claude-native":true,"codex-native":"needs-auth","cursor-native":"binary-missing"}},"gateway_inference":{{"claude-native":true}}}}]}}"#
    )
}

#[test]
fn import_review_maps_installed_harnesses_credentials_plugins_and_offline() {
    let t = RouteTransport::local();
    t.ok("/v1/hosts", hosts("online"))
     .ok("/v1/hosts/h1/mcp-servers", r#"{"mcp_servers":[{"name":"docs","harness":"claude","transport":"http","scope":"user"},{"name":"figma","harness":"claude","transport":"http","scope":"user","plugin":"design"}]}"#)
     .ok("/v1/skills", r#"{"skills":[{"name":"toolkit:lint","description":""},{"name":"review","description":"Diff"}],"warnings":[]}"#)
     .on_ok("GET", "/v1/hosts/h1/plugins", r#"{"plugins":[{"name":"disabled-one","marketplace":"m","enabled":false}]}"#);
    let c = connected(t);
    let rev = run(c.import_review("h1")).unwrap();
    c.transport().ok("/v1/hosts", hosts("offline"));
    let off = run(c.import_review("h1")).unwrap();
    let cl = &rev.harnesses[0];
    asserts! { rev.online && !off.online && off.harnesses.is_empty(); }
    chk! { run(c.import_review("h2")) => Err(SessionError::InvalidInput { .. }); }
    eqs! {
        (rev.host_name.as_str(), rev.harnesses.iter().map(|h| h.label.as_str()).collect::<Vec<_>>()) => ("Work Mac", vec!["Claude Code", "Codex"]);
        (cl.credential.as_deref(), cl.mcp_servers.as_slice(), cl.plugins.as_slice(), cl.skills.as_slice()) => (Some("Databricks Unity Gateway"), &["docs".into(), "Figma".into()][..], &["toolkit".into(), "design".into()][..], &["review".into()][..]);
        (rev.harnesses[1].credential.as_deref(), rev.harnesses[1].skills.as_slice()) => (None, &["review".into()][..]);
    }
}
