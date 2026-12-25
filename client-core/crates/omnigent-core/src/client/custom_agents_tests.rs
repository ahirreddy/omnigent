//! Custom agents over REST: listing, multipart bundle install, config edits, removal, and launch.

use serde_json::json;

use super::super::SessionError as E;
use super::super::fork::RunnerLaunch;
use super::super::test_support::{
    Reply, RouteTransport, body_json, connected, core_ok, header, json_str, path_of, query_value,
    run,
};
use crate::creation::{CreationGit, CreationSelection};
use crate::custom_agents::{AgentDraft, AgentRemoval};

fn draft() -> AgentDraft {
    AgentDraft {
        name: "reviewer".into(),
        harness: "claude-sdk".into(),
        model: "claude-sonnet".into(),
        ..AgentDraft::default()
    }
}
fn host_sel(workspace: &str) -> CreationSelection {
    CreationSelection {
        host_id: "host_a".into(),
        workspace: workspace.into(),
        git: Some(CreationGit {
            branch_name: "feat".into(),
            base_branch: Some("main".into()),
            existing_worktree: false,
        }),
        ..CreationSelection::default()
    }
}

#[test]
fn list_remove_install_and_config_etag_contracts() {
    let p1 =
        r#"{"data":[{"id":"a1","name":"one","harness":"codex"}],"has_more":true,"last_id":"a1"}"#;
    let p2 = r#"{"data":[{"id":"a2","name":"two"}],"has_more":false}"#;
    let in_use = r#"{"error":{"code":"agent_in_use","message":"2 session(s) still use 'r'"}}"#;
    let cfg = r#"{"id":"a1","name":"r","version":2,"model":"m","harness":"codex"}"#;
    let c = connected(RouteTransport::local());
    let t = c.transport();
    t.respond(None, "/v1/agents", None, Reply::json(200, p1));
    t.respond(None, "/v1/agents", Some("a1"), Reply::json(200, p2));
    t.queue(
        "DELETE",
        "/v1/agents/a1",
        [(409, in_use), (200, r#"{"id":"a1","deleted":true}"#)],
    );
    t.queue_ok(
        "POST",
        "/v1/agents",
        [r#"{"id":"a1","name":"reviewer"}"#, "[]"],
    );
    t.ok("/v1/agents/a1/config", cfg);
    t.queue_ok("PATCH", "/v1/agents/a1", [cfg, "[]"]);
    let ids: Vec<_> = run(c.managed_agents(true))
        .unwrap()
        .into_iter()
        .map(|a| a.id)
        .collect();
    assert_eq!(ids, ["a1", "a2"]);
    let first = t
        .taken()
        .into_iter()
        .find(|r| path_of(r) == "/v1/agents")
        .unwrap();
    assert_eq!(query_value(&first, "scope").as_deref(), Some("user"));
    let got = run(c.remove_agent("a1", false)).unwrap();
    assert!(matches!(got, AgentRemoval::InUse { message } if message.contains("2 session(s)")));
    assert_eq!(run(c.remove_agent("a1", true)), Ok(AgentRemoval::Removed));
    assert_eq!(
        query_value(&t.writes()[1], "force").as_deref(),
        Some("true")
    );
    assert_eq!(
        run(c.install_agent_bundle(b"\x1f\x8bgz", "agent.tar.gz", "B0und"))
            .unwrap()
            .name,
        "reviewer"
    );
    let w = t.writes();
    assert_eq!(
        header(&w[2], "Content-Type"),
        Some("multipart/form-data; boundary=B0und")
    );
    let body = String::from_utf8_lossy(w[2].body.as_deref().unwrap());
    assert!(
        body.contains("name=\"bundle\"; filename=\"agent.tar.gz\"")
            && body.ends_with("\r\n--B0und--\r\n")
    );
    assert!(matches!(
        run(c.install_agent_bundle(b"", "a.tar.gz", "B")),
        Err(E::InvalidInput { .. })
    ));
    assert!(matches!(
        run(c.install_agent_bundle(b"tar", "a.tar.gz", "B")),
        Err(E::DeliveryUncertain { .. })
    ));
    assert_eq!(run(c.agent_config("a1")).unwrap().version, 2);
    run(c.update_agent_config("a1", Some("\"v2\""), &json!({"model": "m"}))).unwrap();
    assert_eq!(
        header(t.writes().last().unwrap(), "If-Match"),
        Some("\"v2\"")
    );
    assert!(matches!(
        run(c.update_agent_config("a1", None, &json!({}))),
        Err(E::DeliveryUncertain { .. })
    ));
}

#[test]
fn unsaved_agent_multipart_launch_and_validation() {
    let hosts = r#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#;
    let c = core_ok("/v1/hosts", hosts);
    let t = c.transport();
    t.queue(
        "POST",
        "/v1/sessions",
        [
            (201, r#"{"session_id":"conv_new","agent_id":"ag_new"}"#),
            (
                200,
                r#"{"id":"conv_2","status":"idle","created_at":1,"permission_level":4}"#,
            ),
        ],
    );
    t.queue(
        "POST",
        "/v1/hosts/host_a/runners",
        [(201, r#"{"runner_id":"run_1"}"#), (500, "{}")],
    );
    let cr =
        run(c.create_session_with_agent(&draft(), &host_sel(" /work/app "), "", "B0und")).unwrap();
    assert_eq!(cr.receipt.session_id, "conv_new");
    assert!(matches!(cr.launch, RunnerLaunch::Launched { runner_id } if runner_id == "run_1"));
    let w = t.writes();
    let body = String::from_utf8_lossy(w[0].body.as_deref().unwrap());
    assert!(
        body.contains("{\"workspace\":\"/work/app\"}")
            && body.contains("filename=\"reviewer.tar.gz\"")
    );
    let want = r#"{"session_id":"conv_new","workspace":"/work/app","git":{"branch_name":"feat","base_branch":"main"}}"#;
    assert_eq!(body_json(&w[1]), json_str(want));
    let mut sel2 = host_sel("/w");
    sel2.project_id = Some("p1".into());
    let second = run(c.create_session_with_agent(&draft(), &sel2, " Title ", "B")).unwrap();
    assert!(matches!(second.launch, RunnerLaunch::Failed(_)));
    let b2 = String::from_utf8_lossy(t.writes()[2].body.as_deref().unwrap()).into_owned();
    assert!(b2.contains(r#""project_id":"p1""#) && b2.contains(r#""title":"Title""#));
    let mut unnamed = draft();
    unnamed.name = String::new();
    assert!(matches!(
        run(c.create_session_with_agent(&unnamed, &host_sel("/w"), "", "B")),
        Err(E::InvalidInput { .. })
    ));
    assert!(matches!(
        run(c.create_session_with_agent(&draft(), &host_sel("relative"), "", "B")),
        Err(E::Creation(_))
    ));
}
