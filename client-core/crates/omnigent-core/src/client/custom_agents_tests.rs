//! Custom agents over REST: multipart bundle install and unsaved agent session launch.

use super::super::fork::RunnerLaunch;
use super::super::test_support::prelude::*;
use crate::creation::{CreationGit, CreationSelection};
use crate::custom_agents::AgentDraft;
use SessionError as E;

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
fn install_agent_bundle_contract() {
    let c = core_local();
    let t = c.transport();
    t.queue_ok(
        "POST",
        "/v1/agents",
        [r#"{"id":"a1","name":"reviewer"}"#, "[]"],
    );
    let inst = run(c.install_agent_bundle(b"\x1f\x8bgz", "agent.tar.gz", "B0und")).unwrap();
    let w = t.writes();
    let body = String::from_utf8_lossy(w[0].body.as_deref().unwrap()).into_owned();
    let (e_empty, e_bad) = (
        run(c.install_agent_bundle(b"", "a.tar.gz", "B")),
        run(c.install_agent_bundle(b"tar", "a.tar.gz", "B")),
    );
    asserts! { body.contains("name=\"bundle\"; filename=\"agent.tar.gz\"") && body.ends_with("\r\n--B0und--\r\n"); }
    chk! {
        e_empty => Err(E::InvalidInput { .. });
        e_bad => Err(E::DeliveryUncertain { .. });
    }
    eqs! {
        (inst.name.as_str(), header(&w[0], "Content-Type")) => ("reviewer", Some("multipart/form-data; boundary=B0und"));
    }
}

#[test]
fn unsaved_agent_multipart_launch_and_validation() {
    let c = core_ok(
        "/v1/hosts",
        r#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#,
    );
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
    )
    .queue(
        "POST",
        "/v1/hosts/host_a/runners",
        [(201, r#"{"runner_id":"run_1"}"#), (500, "{}")],
    );
    let cr =
        run(c.create_session_with_agent(&draft(), &host_sel(" /work/app "), "", "B0und")).unwrap();
    let w = t.writes();
    let body = String::from_utf8_lossy(w[0].body.as_deref().unwrap()).into_owned();
    let mut sel2 = host_sel("/w");
    sel2.project_id = Some("p1".into());
    let second = run(c.create_session_with_agent(&draft(), &sel2, " Title ", "B")).unwrap();
    let b2 = String::from_utf8_lossy(t.writes()[2].body.as_deref().unwrap()).into_owned();
    let mut unnamed = draft();
    unnamed.name = String::new();
    let (e_name, e_rel) = (
        run(c.create_session_with_agent(&unnamed, &host_sel("/w"), "", "B")),
        run(c.create_session_with_agent(&draft(), &host_sel("relative"), "", "B")),
    );
    asserts! {
        body.contains("{\"workspace\":\"/work/app\"}") && body.contains("filename=\"reviewer.tar.gz\"");
        b2.contains(r#""project_id":"p1""#) && b2.contains(r#""title":"Title""#);
    }
    chk! {
        cr.launch => RunnerLaunch::Launched { runner_id } if runner_id == "run_1";
        second.launch => RunnerLaunch::Failed(_);
        e_name => Err(E::InvalidInput { .. });
        e_rel => Err(E::Creation(_));
    }
    eqs! {
        (cr.receipt.session_id.as_str(), body_json(&w[1])) => ("conv_new", json!({"session_id": "conv_new", "workspace": "/work/app", "git": {"branch_name": "feat", "base_branch": "main"}}));
    }
}
