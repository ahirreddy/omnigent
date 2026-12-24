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

fn err<T>(r: Result<T, E>) -> E {
    r.err().unwrap()
}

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
fn lists_agents_across_pages_and_removes_with_in_use_guard() {
    let p1 =
        r#"{"data":[{"id":"a1","name":"one","harness":"codex"}],"has_more":true,"last_id":"a1"}"#;
    let p2 = r#"{"data":[{"id":"a2","name":"two"}],"has_more":false}"#;
    let in_use = r#"{"error":{"code":"agent_in_use","message":"2 session(s) still use 'r'"},"sessions_in_use":"2"}"#;
    let c = connected(RouteTransport::local());
    let t = c.transport();
    t.respond(None, "/v1/agents", None, Reply::json(200, p1));
    t.respond(None, "/v1/agents", Some("a1"), Reply::json(200, p2));
    t.queue(
        "DELETE",
        "/v1/agents/a1",
        [(409, in_use), (200, r#"{"id":"a1","deleted":true}"#)],
    );
    let agents = run(c.managed_agents(true)).unwrap();
    let ids: Vec<_> = agents.iter().map(|a| a.id.as_str()).collect();
    assert_eq!(ids, ["a1", "a2"]);
    let taken = t.taken();
    let first = taken.iter().find(|r| path_of(r) == "/v1/agents").unwrap();
    assert_eq!(query_value(first, "scope").as_deref(), Some("user"));
    let got = run(c.remove_agent("a1", false)).unwrap();
    let msg = "2 session(s) still use 'r'";
    assert!(matches!(got, AgentRemoval::InUse { message } if message == msg));
    assert_eq!(run(c.remove_agent("a1", true)), Ok(AgentRemoval::Removed));
    let force = query_value(&t.writes()[1], "force");
    assert_eq!(force.as_deref(), Some("true"));
}

#[test]
fn installs_bundle_as_multipart_and_checks_input_and_ack() {
    let c = connected(RouteTransport::local());
    c.transport().queue_ok(
        "POST",
        "/v1/agents",
        [r#"{"id":"a1","name":"reviewer"}"#, "[]"],
    );
    let install = |b: &[u8], bound: &str| run(c.install_agent_bundle(b, "agent.tar.gz", bound));
    assert_eq!(install(b"\x1f\x8bgz", "B0und").unwrap().name, "reviewer");
    let w = c.transport().writes();
    let ct = "multipart/form-data; boundary=B0und";
    assert_eq!(header(&w[0], "Content-Type"), Some(ct));
    let body = String::from_utf8_lossy(w[0].body.as_deref().unwrap()).into_owned();
    let head =
        "--B0und\r\nContent-Disposition: form-data; name=\"bundle\"; filename=\"agent.tar.gz\"";
    assert!(body.starts_with(head) && body.ends_with("\r\n--B0und--\r\n"));
    for bad in [b"".as_slice(), b"x--B0undy"] {
        assert!(matches!(err(install(bad, "B0und")), E::InvalidInput { .. }));
    }
    assert_eq!(c.transport().writes().len(), 1);
    let e = err(install(b"tar", "B"));
    assert!(matches!(e, E::DeliveryUncertain { detail } if detail.contains("/v1/agents")));
}

#[test]
fn config_carries_etag_and_rejects_unreadable_ack() {
    let cfg = r#"{"id":"a1","name":"r","version":2,"model":"m","harness":"codex"}"#;
    let c = core_ok("/v1/agents/a1/config", cfg);
    c.transport()
        .queue_ok("PATCH", "/v1/agents/a1", [cfg, "[]"]);
    assert_eq!(run(c.agent_config("a1")).unwrap().version, 2);
    let m = json!({"model": "m"});
    run(c.update_agent_config("a1", Some("\"v2\""), &m)).unwrap();
    let p = &c.transport().writes()[0];
    assert!(p.method == "PATCH" && header(p, "If-Match") == Some("\"v2\""));
    let e = err(run(c.update_agent_config("a1", None, &m)));
    assert!(matches!(e, E::DeliveryUncertain { .. }));
}

#[test]
fn unsaved_agent_uploads_multipart_and_launches_on_host() {
    let hosts = r#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#;
    let s1 = r#"{"session_id":"conv_new","agent_id":"ag_new"}"#;
    let s2 = r#"{"id":"conv_2","status":"idle","created_at":1,"permission_level":4}"#;
    let r1 = r#"{"runner_id":"run_1"}"#;
    let c = core_ok("/v1/hosts", hosts);
    let t = c.transport();
    t.queue("POST", "/v1/sessions", [(201, s1), (200, s2)]);
    t.queue("POST", "/v1/hosts/host_a/runners", [(201, r1), (500, "{}")]);
    let sel1 = host_sel(" /work/app ");
    let cr = run(c.create_session_with_agent(&draft(), &sel1, "", "B0und")).unwrap();
    assert_eq!(cr.receipt.session_id, "conv_new");
    assert!(matches!(cr.launch, RunnerLaunch::Launched { runner_id } if runner_id == "run_1"));
    let w = t.writes();
    let ct = "multipart/form-data; boundary=B0und";
    assert_eq!(header(&w[0], "Content-Type"), Some(ct));
    let body = String::from_utf8_lossy(w[0].body.as_deref().unwrap()).into_owned();
    let meta =
        "name=\"metadata\"\r\nContent-Type: application/json\r\n\r\n{\"workspace\":\"/work/app\"}";
    assert!(body.contains(meta) && body.contains("name=\"bundle\"; filename=\"reviewer.tar.gz\""));
    let want = r#"{"session_id":"conv_new","workspace":"/work/app","git":{"branch_name":"feat","base_branch":"main"}}"#;
    assert_eq!(body_json(&w[1]), json_str(want));
    let mut sel2 = host_sel("/w");
    sel2.project_id = Some("p1".into());
    let second = run(c.create_session_with_agent(&draft(), &sel2, " Title ", "B")).unwrap();
    assert!(matches!(second.launch, RunnerLaunch::Failed(_)));
    let w2 = t.writes();
    let b2 = String::from_utf8_lossy(w2[2].body.as_deref().unwrap()).into_owned();
    assert!(b2.contains(r#""project_id":"p1""#) && b2.contains(r#""title":"Title""#));
}

#[test]
fn unsaved_agent_validates_draft_host_workspace_branch_and_project() {
    let off = r#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"offline"}]}"#;
    let c = core_ok("/v1/hosts", off);
    let go = |d: &AgentDraft, s: &CreationSelection| {
        err(run(c.create_session_with_agent(d, s, "", "B")))
    };
    let mut unnamed = draft();
    unnamed.name = String::new();
    assert!(matches!(
        go(&unnamed, &host_sel("/w")),
        E::InvalidInput { .. }
    ));
    assert!(matches!(go(&draft(), &host_sel("/w")), E::Creation(_)));
    let on = r#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#;
    c.transport().ok("/v1/hosts", on);
    let mut bad_br = host_sel("/w");
    bad_br.git.as_mut().unwrap().branch_name = "..".into();
    let mut bad_p = host_sel("/w");
    bad_p.project_id = Some("../p".into());
    assert!(matches!(
        go(&draft(), &host_sel("relative")),
        E::Creation(_)
    ));
    assert!(matches!(go(&draft(), &bad_br), E::Creation(_)));
    assert!(matches!(go(&draft(), &bad_p), E::InvalidIdentifier { .. }));
    assert_eq!(c.transport().writes(), []);
}
