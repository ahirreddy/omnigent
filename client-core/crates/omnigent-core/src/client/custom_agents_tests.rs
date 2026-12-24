//! Custom agents over REST: listing, multipart bundle install, config edits, removal, and launch.

use futures::executor::block_on;
use serde_json::json;

use super::super::SessionError;
use super::super::fork::RunnerLaunch;
use super::super::test_support::{
    Reply, RouteTransport, body_json, connected, header, path_of, query_value,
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

fn host_selection(workspace: &str) -> CreationSelection {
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
    let core = connected(RouteTransport::local());
    core.transport()
        .respond(None, "/v1/agents", None, Reply::json(200, r#"{"data":[{"id":"a1","name":"one","harness":"codex"}],"has_more":true,"last_id":"a1"}"#))
        .respond(None, "/v1/agents", Some("a1"), Reply::json(200, r#"{"data":[{"id":"a2","name":"two"}],"has_more":false}"#))
        .enqueue("DELETE", "/v1/agents/a1", vec![
            Reply::json(409, r#"{"error":{"code":"agent_in_use","message":"2 session(s) still use 'r'"},"sessions_in_use":"2"}"#),
            Reply::json(200, r#"{"id":"a1","deleted":true}"#),
        ]);
    let agents = block_on(core.managed_agents(true)).unwrap();
    assert_eq!(
        agents.iter().map(|a| a.id.as_str()).collect::<Vec<_>>(),
        ["a1", "a2"]
    );
    let first_list = core
        .transport()
        .taken()
        .into_iter()
        .find(|r| path_of(r) == "/v1/agents")
        .unwrap();
    assert_eq!(query_value(&first_list, "scope").as_deref(), Some("user"));
    assert_eq!(
        block_on(core.remove_agent("a1", false)),
        Ok(AgentRemoval::InUse {
            message: "2 session(s) still use 'r'".into()
        })
    );
    assert_eq!(
        block_on(core.remove_agent("a1", true)),
        Ok(AgentRemoval::Removed)
    );
    assert_eq!(
        query_value(&core.transport().writes()[1], "force").as_deref(),
        Some("true")
    );
}

#[test]
fn installs_bundle_as_multipart_and_checks_input_and_ack() {
    let core = connected(RouteTransport::local());
    core.transport().enqueue(
        "POST",
        "/v1/agents",
        vec![
            Reply::json(200, r#"{"id":"a1","name":"reviewer"}"#),
            Reply::json(200, "[]"),
        ],
    );
    assert_eq!(
        block_on(core.install_agent_bundle(b"\x1f\x8bgz", "agent.tar.gz", "B0und"))
            .unwrap()
            .name,
        "reviewer"
    );
    let writes = core.transport().writes();
    let req = &writes[0];
    assert_eq!(
        header(req, "Content-Type"),
        Some("multipart/form-data; boundary=B0und")
    );
    let body = String::from_utf8_lossy(req.body.as_deref().unwrap()).into_owned();
    assert!(
        body.starts_with(
            "--B0und\r\nContent-Disposition: form-data; name=\"bundle\"; filename=\"agent.tar.gz\""
        ) && body.ends_with("\r\n--B0und--\r\n")
    );

    assert!(matches!(
        block_on(core.install_agent_bundle(b"", "a.tar.gz", "B0und")),
        Err(SessionError::InvalidInput { .. })
    ));
    assert!(matches!(
        block_on(core.install_agent_bundle(b"x--B0undy", "a.tar.gz", "B0und")),
        Err(SessionError::InvalidInput { .. })
    ));
    assert_eq!(core.transport().writes().len(), 1);
    assert!(
        matches!(block_on(core.install_agent_bundle(b"tar", "a.tar.gz", "B")), Err(SessionError::DeliveryUncertain { detail }) if detail.contains("/v1/agents"))
    );
}

#[test]
fn config_carries_etag_and_rejects_unreadable_ack() {
    let core = connected(RouteTransport::local());
    let config = r#"{"id":"a1","name":"r","version":2,"model":"m","harness":"codex"}"#;
    core.transport().ok("/v1/agents/a1/config", config).enqueue(
        "PATCH",
        "/v1/agents/a1",
        vec![Reply::json(200, config), Reply::json(200, "[]")],
    );
    assert_eq!(block_on(core.agent_config("a1")).unwrap().version, 2);
    block_on(core.update_agent_config("a1", Some("\"v2\""), &json!({"model": "m"}))).unwrap();
    let writes = core.transport().writes();
    let patch = &writes[0];
    assert_eq!(
        (patch.method.as_str(), header(patch, "If-Match")),
        ("PATCH", Some("\"v2\""))
    );
    assert!(matches!(
        block_on(core.update_agent_config("a1", None, &json!({"model": "m"}))),
        Err(SessionError::DeliveryUncertain { .. })
    ));
}

#[test]
fn unsaved_agent_uploads_multipart_and_launches_on_host() {
    let core = connected(RouteTransport::local());
    core.transport()
        .ok(
            "/v1/hosts",
            r#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#,
        )
        .enqueue(
            "POST",
            "/v1/sessions",
            vec![
                Reply::json(201, r#"{"session_id":"conv_new","agent_id":"ag_new"}"#),
                Reply::json(
                    200,
                    r#"{"id":"conv_2","status":"idle","created_at":1,"permission_level":4}"#,
                ),
            ],
        )
        .enqueue(
            "POST",
            "/v1/hosts/host_a/runners",
            vec![
                Reply::json(201, r#"{"runner_id":"run_1"}"#),
                Reply::json(500, "{}"),
            ],
        );

    let created = block_on(core.create_session_with_agent(
        &draft(),
        &host_selection(" /work/app "),
        "",
        "B0und",
    ))
    .unwrap();
    assert_eq!(
        (created.receipt.session_id.as_str(), &created.launch),
        (
            "conv_new",
            &RunnerLaunch::Launched {
                runner_id: "run_1".into()
            }
        )
    );
    let writes = core.transport().writes();
    assert_eq!(
        header(&writes[0], "Content-Type"),
        Some("multipart/form-data; boundary=B0und")
    );
    let body = String::from_utf8_lossy(writes[0].body.as_deref().unwrap()).into_owned();
    assert!(body.contains(
        "name=\"metadata\"\r\nContent-Type: application/json\r\n\r\n{\"workspace\":\"/work/app\"}"
    ));
    assert!(body.contains("name=\"bundle\"; filename=\"reviewer.tar.gz\""));
    assert_eq!(
        body_json(&writes[1]),
        json!({"session_id": "conv_new", "workspace": "/work/app", "git": {"branch_name": "feat", "base_branch": "main"}})
    );

    let mut selection = host_selection("/w");
    selection.project_id = Some("p1".into());
    assert!(matches!(
        block_on(core.create_session_with_agent(&draft(), &selection, " Title ", "B"))
            .unwrap()
            .launch,
        RunnerLaunch::Failed(_)
    ));
    let body =
        String::from_utf8_lossy(core.transport().writes()[2].body.as_deref().unwrap()).into_owned();
    assert!(body.contains(r#""project_id":"p1""#) && body.contains(r#""title":"Title""#));
}

#[test]
fn unsaved_agent_validates_draft_host_workspace_branch_and_project() {
    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/hosts",
        r#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"offline"}]}"#,
    );
    let unnamed = AgentDraft {
        name: String::new(),
        ..draft()
    };
    assert!(matches!(
        block_on(core.create_session_with_agent(&unnamed, &host_selection("/w"), "", "B")),
        Err(SessionError::InvalidInput { .. })
    ));
    assert!(matches!(
        block_on(core.create_session_with_agent(&draft(), &host_selection("/w"), "", "B")),
        Err(SessionError::Creation(_))
    ));

    core.transport().ok(
        "/v1/hosts",
        r#"{"hosts":[{"host_id":"host_a","name":"Mac","status":"online"}]}"#,
    );
    let mut bad_branch = host_selection("/w");
    bad_branch.git = Some(CreationGit {
        branch_name: "..".into(),
        base_branch: None,
        existing_worktree: false,
    });
    let mut bad_project = host_selection("/w");
    bad_project.project_id = Some("../p".into());
    assert!(matches!(
        block_on(core.create_session_with_agent(&draft(), &host_selection("relative"), "", "B")),
        Err(SessionError::Creation(_))
    ));
    assert!(matches!(
        block_on(core.create_session_with_agent(&draft(), &bad_branch, "", "B")),
        Err(SessionError::Creation(_))
    ));
    assert!(matches!(
        block_on(core.create_session_with_agent(&draft(), &bad_project, "", "B")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    assert_eq!(core.transport().writes(), []);
}
