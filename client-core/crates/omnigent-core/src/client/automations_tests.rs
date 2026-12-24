//! Automations: decoding, ordering, draft diffs, CRUD, run history, sharing, cloning, and `/v1/info` pages.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::super::SessionError;
use super::super::test_support::{
    Reply, RouteTransport, body_json, connected, fixture_json, path_of, query_value,
};
use super::{
    Automation, AutomationDraft, AutomationFilter, AutomationGrant, AutomationRunStatus,
    AutomationSort, AutomationState, AutomationWorkflowChange, RunPullRequestStatus, ServerPages,
    arrange_automations, automation_clone_failure, automation_clone_message, automation_from,
    automation_share_disabled_reason, describe_run_failure, draft_body, format_cost_usd,
    format_run_duration, parse_cost_limit, run_from, run_pull_requests_summary,
};
use crate::session_families::SiblingDestinations;

const TASK: &str = r#"{"id":"t1","name":"Standup","prompt":"Summarize","rrule":"FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=0","agent_id":"a1","timezone":"America/New_York","session_mode":"continue","state":"active","last_run_at":1793800000,"last_run_status":"succeeded","last_run_conversation_id":"c9","next_run_at":"2026-11-05T08:00:00+00:00","updated_at":1793700000.5}"#;

fn automation(id: &str, name: &str, state: AutomationState, next: Option<i64>) -> Automation {
    Automation {
        id: id.into(),
        name: name.into(),
        prompt: String::new(),
        workflow_id: None,
        workflow_details: None,
        rrule: String::new(),
        schedule_text: String::new(),
        agent_id: String::new(),
        timezone: "UTC".into(),
        continues_session: false,
        state,
        next_run_at: next,
        last_run_at: None,
        last_run_status: None,
        last_run_session_id: None,
        updated_at: 0,
        model_override: None,
        reasoning_effort: None,
        permission_mode: None,
        session_id: None,
        host_id: None,
        workspace: None,
        base_branch: None,
        runs_in_sandbox: false,
        project_id: None,
        is_trigger: false,
        mcp_services: Vec::new(),
        max_cost_usd: None,
        source_session_id: None,
        shared_with_me: false,
        owner_name: "another user".into(),
        shareable: true,
    }
}

fn draft() -> AutomationDraft {
    AutomationDraft {
        name: "Triage".into(),
        prompt: "Look".into(),
        rrule: "FREQ=HOURLY;BYMINUTE=0".into(),
        agent_id: "claude".into(),
        timezone: "UTC".into(),
        ..AutomationDraft::default()
    }
}

#[test]
fn lists_decodes_triggers_and_validates_task_fields() {
    let prompt = "This automation watches Jira and starts one Omnigent session for each newly created ticket that matches.";
    let trigger = json!({
        "id": "trigger", "name": "Triage", "state": "active", "session_mode": "continue",
        "prompt": prompt, "rrule": null, "mcp_services": ["jira"], "max_cost_usd": 2.5,
        "source_session_id": "copy1", "viewer_role": "viewer", "owner_display_name": "",
        "owner_user_id": "ana@example.com"
    });
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        "/v1/scheduled-tasks",
        None,
        Reply::json(201, trigger.to_string()),
    );
    transport.ok(
        "/v1/scheduled-tasks",
        json!({"scheduled_tasks": [
            serde_json::from_str::<Value>(TASK).unwrap(),
            trigger,
            {"id": "t2", "name": "Odd", "rrule": "x", "state": "archived", "shareable": false}
        ]})
        .to_string(),
    );
    let core = connected(transport);
    let created = block_on(core.create_automation(&AutomationDraft {
        prompt: prompt.into(),
        host_id: Some("host".into()),
        ..draft()
    }))
    .unwrap();
    assert!(created.is_trigger && created.schedule_text.is_empty() && created.shared_with_me);
    assert_eq!(created.owner_name, "ana@example.com");
    assert_eq!(created.max_cost_usd.as_deref(), Some("2.5"));
    assert_eq!(created.mcp_services, ["jira"]);
    assert!(
        draft_body(&draft(), Some(&created))
            .unwrap()
            .get("rrule")
            .is_none()
    );

    let rows = block_on(core.automations()).unwrap();
    assert_eq!(rows[0].schedule_text, "Weekdays at 8:00 AM");
    assert_eq!(
        (rows[0].next_run_at, rows[0].updated_at),
        (Some(1_793_865_600), 1_793_700_000)
    );
    assert!(rows[0].continues_session && rows[0].shareable);
    assert_eq!(
        rows[2].state,
        AutomationState::Unknown {
            value: "archived".into()
        }
    );
    assert!(!rows[2].shareable);

    // Malformed payloads and non-numeric/out-of-range timestamps fail explicitly.
    core.transport()
        .ok("/v1/scheduled-tasks", r#"{"tasks":[]}"#);
    assert!(matches!(
        block_on(core.automations()),
        Err(SessionError::MalformedResponse { .. })
    ));
    let mut bad: Value = serde_json::from_str(TASK).unwrap();
    bad["updated_at"] = json!(true);
    assert_eq!(
        automation_from(&bad).unwrap_err(),
        "`updated_at` is not a number"
    );
    bad["updated_at"] = json!(1e30);
    assert_eq!(
        automation_from(&bad).unwrap_err(),
        "`updated_at` is not a whole-second time"
    );
    assert!(
        automation_from(
            &json!({"id":"t","name":"J","rrule":"x","state":"active","mcp_services":[3]})
        )
        .is_err()
    );
}

#[test]
fn arranges_by_next_run_or_name_and_filters_by_state_and_query() {
    let all = [
        automation("p2", "zeta", AutomationState::Paused, None),
        automation("a3", "No next", AutomationState::Active, None),
        automation("a2", "Later", AutomationState::Active, Some(200)),
        automation("p1", "Alpha", AutomationState::Paused, None),
        automation("a1", "Soon", AutomationState::Active, Some(100)),
    ];
    let ids = |filter, sort, q| {
        arrange_automations(&all, filter, sort, q)
            .into_iter()
            .map(|a| a.id)
            .collect::<Vec<_>>()
    };
    assert_eq!(
        ids(AutomationFilter::All, AutomationSort::NextRun, ""),
        ["a1", "a2", "a3", "p1", "p2"]
    );
    assert_eq!(
        ids(AutomationFilter::Paused, AutomationSort::NextRun, ""),
        ["p1", "p2"]
    );
    assert_eq!(
        ids(AutomationFilter::Active, AutomationSort::NextRun, " LATER "),
        ["a2"]
    );
    assert_eq!(
        ids(AutomationFilter::All, AutomationSort::Name, ""),
        ["p1", "a2", "a3", "a1", "p2"]
    );
    assert_eq!(
        ids(AutomationFilter::Active, AutomationSort::Name, ""),
        ["a2", "a3", "a1"]
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn crud_run_now_delete_idempotency_and_default_timezone() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("POST"),
        "/v1/scheduled-tasks",
        None,
        Reply::json(201, TASK),
    );
    transport.respond(
        Some("PATCH"),
        "/v1/scheduled-tasks/t1",
        None,
        Reply::json(200, TASK),
    );
    transport.enqueue(
        "POST",
        "/v1/scheduled-tasks/t1/run",
        vec![
            Reply::json(202, r#"{"triggered":true,"id":"t1","run_id":"r9"}"#),
            Reply::json(202, r#"{"triggered":true,"id":"t1"}"#),
        ],
    );
    transport.respond(
        Some("DELETE"),
        "/v1/scheduled-tasks/t1",
        None,
        Reply::json(200, r#"{"deleted":true}"#),
    );
    transport.respond(
        Some("DELETE"),
        "/v1/scheduled-tasks/gone",
        None,
        Reply::json(404, r#"{"detail":"Not found"}"#),
    );
    transport.respond(
        Some("DELETE"),
        "/v1/scheduled-tasks/stuck",
        None,
        Reply::json(409, r#"{"detail":"busy"}"#),
    );
    transport.enqueue(
        "PUT",
        "/v1/scheduled-tasks/default-timezone",
        vec![
            Reply::json(200, r#"{"timezone":"America/Chicago"}"#),
            Reply::json(501, r#"{"detail":"not supported"}"#),
        ],
    );
    let core = connected(transport);
    let create = AutomationDraft {
        name: "  Standup ".into(),
        prompt: "Summarize".into(),
        rrule: "FREQ=DAILY;BYHOUR=9;BYMINUTE=0".into(),
        agent_id: "a1".into(),
        timezone: "UTC".into(),
        continues_session: Some(true),
        host_id: Some("h1".into()),
        ..AutomationDraft::default()
    };
    let saved = block_on(core.create_automation(&create)).unwrap();
    block_on(core.update_automation(&saved, &create)).unwrap();
    block_on(core.set_automation_paused("t1", true)).unwrap();
    assert_eq!(
        block_on(core.start_automation_run("t1"))
            .unwrap()
            .as_deref(),
        Some("r9")
    );
    assert_eq!(block_on(core.start_automation_run("t1")).unwrap(), None);
    block_on(core.delete_automation("t1")).unwrap();
    block_on(core.delete_source_automation("gone")).unwrap();
    assert!(matches!(
        block_on(core.delete_source_automation("stuck")),
        Err(SessionError::Rejected { status: 409, .. })
    ));
    block_on(core.report_automation_timezone(" America/Chicago ")).unwrap();
    assert!(block_on(core.report_automation_timezone("America/Chicago")).is_err());
    assert!(matches!(
        block_on(core.report_automation_timezone("  ")),
        Err(SessionError::Rejected { status: 400, .. })
    ));
    assert!(matches!(
        block_on(core.delete_automation("../x")),
        Err(SessionError::InvalidIdentifier { .. })
    ));

    let writes = core.transport().writes();
    assert_eq!(body_json(&writes[0])["session_mode"], "continue");
    assert!(body_json(&writes[1]).get("prompt").is_none());
    assert_eq!(body_json(&writes[2]), json!({"state": "paused"}));
    assert_eq!(
        body_json(&writes[8]),
        json!({"timezone": "America/Chicago"})
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn draft_body_encodes_targets_overrides_workflows_and_validation() {
    let pinned = AutomationDraft {
        host_id: Some("h1".into()),
        workspace: Some(" /src/app ".into()),
        base_branch: Some("HEAD".into()),
        project_id: Some("p1".into()),
        sends_overrides: true,
        model_override: Some("opus".into()),
        permission_mode: Some("acceptEdits".into()),
        max_cost_usd: "3".into(),
        mcp_services: Some(vec!["github".into()]),
        ..draft()
    };
    let body = draft_body(&pinned, None).unwrap();
    assert_eq!(
        (
            &body["host_id"],
            &body["workspace"],
            &body["base_branch"],
            &body["model_override"]
        ),
        (
            &json!("h1"),
            &json!("/src/app"),
            &json!("HEAD"),
            &json!("opus")
        )
    );
    assert_eq!(
        (&body["max_cost_usd"], &body["mcp_services"]),
        (&json!(3.0), &json!(["github"]))
    );

    // Sandbox drops host/workspace; base_branch requires workspace; disabled overrides are omitted.
    let sbx = draft_body(
        &AutomationDraft {
            runs_in_sandbox: true,
            sends_overrides: false,
            ..pinned
        },
        None,
    )
    .unwrap();
    assert_eq!(sbx["execution_target"], "managed_sandbox");
    assert!(
        sbx.get("host_id").is_none()
            && sbx.get("workspace").is_none()
            && sbx.get("model_override").is_none()
    );

    // Structured workflow create, keep unchanged, clear to null, and legacy prompt.
    let workflow = "0123456789abcdef0123456789abcdef";
    let mut record: Value = serde_json::from_str(TASK).unwrap();
    record["workflow_id"] = json!(workflow);
    record["workflow_details"] = json!("prior details");
    let stored = automation_from(&record).unwrap();
    let mut sel = AutomationDraft {
        runs_in_sandbox: true,
        prompt: String::new(),
        workflow: Some(AutomationWorkflowChange::Run {
            id: workflow.into(),
            details: " fresh ".into(),
        }),
        ..draft()
    };
    let created = draft_body(&sel, None).unwrap();
    assert_eq!(
        (&created["workflow_id"], &created["workflow_details"]),
        (&json!(workflow), &json!("fresh"))
    );
    assert!(created.get("prompt").is_none());
    sel.workflow = Some(AutomationWorkflowChange::Run {
        id: workflow.into(),
        details: "prior details".into(),
    });
    assert!(
        draft_body(&sel, Some(&stored))
            .unwrap()
            .get("workflow_id")
            .is_none()
    );
    sel.workflow = Some(AutomationWorkflowChange::Clear);
    sel.prompt = "new instructions".into();
    let cleared = draft_body(&sel, Some(&stored)).unwrap();
    assert_eq!(
        (&cleared["workflow_id"], &cleared["prompt"]),
        (&Value::Null, &json!("new instructions"))
    );

    // Validation errors: missing host, workspace without host, bad cost limits.
    for (bad, expected) in [
        (draft(), "Pick the host this automation runs on."),
        (
            AutomationDraft {
                workspace: Some("/src".into()),
                ..draft()
            },
            "Pick a host before pinning a workspace.",
        ),
    ] {
        assert!(
            matches!(draft_body(&bad, None), Err(SessionError::Rejected { message, .. }) if message == expected)
        );
    }
    assert_eq!(
        (parse_cost_limit(" "), parse_cost_limit("2.50")),
        (Ok(None), Ok(Some(2.5)))
    );
    for bad in ["0", "-1", "abc", "NaN"] {
        assert!(parse_cost_limit(bad).is_err(), "{bad}");
    }
}

#[test]
fn draft_edits_send_only_changed_fields_and_clear_with_null() {
    let mut saved = automation("t1", "Triage", AutomationState::Active, None);
    saved.agent_id = "claude".into();
    saved.prompt = "  Look \n".into();
    saved.continues_session = true;
    saved.session_id = Some("c1".into());
    saved.project_id = Some("p1".into());
    saved.model_override = Some("opus".into());
    saved.base_branch = Some("HEAD".into());
    saved.max_cost_usd = Some("3".into());
    saved.mcp_services = vec!["github".into(), "jira".into()];

    let unchanged = draft_body(
        &AutomationDraft {
            prompt: "  Look \n".into(),
            continues_session: Some(true),
            max_cost_usd: "3".into(),
            mcp_services: Some(vec!["jira".into(), "github".into()]),
            ..draft()
        },
        Some(&saved),
    )
    .unwrap();
    for key in [
        "agent_id",
        "session_mode",
        "prompt",
        "max_cost_usd",
        "mcp_services",
    ] {
        assert!(unchanged.get(key).is_none(), "{key}");
    }

    let edit = draft_body(
        &AutomationDraft {
            continues_session: Some(false),
            sends_overrides: true,
            start_new_session: true,
            runs_in_sandbox: true,
            max_cost_usd: String::new(),
            mcp_services: Some(Vec::new()),
            ..draft()
        },
        Some(&saved),
    )
    .unwrap();
    assert_eq!(edit["execution_target"], "managed_sandbox");
    assert_eq!(edit["session_mode"], "new");
    assert_eq!(
        (
            &edit["project_id"],
            &edit["model_override"],
            &edit["session_id"]
        ),
        (&Value::Null, &Value::Null, &Value::Null)
    );
    assert_eq!(
        (&edit["max_cost_usd"], &edit["mcp_services"]),
        (&Value::Null, &json!([]))
    );

    // Moving from sandbox back to host with a new agent emits execution_target and agent_id.
    saved.runs_in_sandbox = true;
    let back = draft_body(
        &AutomationDraft {
            agent_id: "polly".into(),
            project_id: Some("p1".into()),
            ..draft()
        },
        Some(&saved),
    )
    .unwrap();
    assert_eq!(
        (&back["agent_id"], &back["execution_target"]),
        (&json!("polly"), &json!("connected_host"))
    );
    assert!(back.get("project_id").is_none());
}

#[test]
fn run_history_status_durations_costs_and_failure_descriptions() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/scheduled-tasks/t1/runs",
        r#"{"runs":[
          {"id":"r3","scheduled_task_id":"t1","status":"running","scheduled_at":100,"fired_at":101,"conversation_id":"c3","conversation_updated_at":150,"conversation_status":"running","viewer_last_seen":120,"viewer_unread":false},
          {"id":"r2","scheduled_task_id":"t1","status":"succeeded","scheduled_at":50,"fired_at":50,"finished_at":152,"conversation_id":"c2","conversation_updated_at":160,"conversation_status":"idle","viewer_last_seen":120,"viewer_unread":false},
          {"id":"r1","scheduled_task_id":"t1","status":"failed","scheduled_at":10,"error_code":"no_online_host","error_detail":"Offline","session_cost_usd":1.234,"conversation_id":"c1","conversation_pending_approvals":2},
          {"id":"r0","scheduled_task_id":"t1","status":"skipped","scheduled_at":5,"error_code":"brand_new","session_cost_usd":0.004}
        ]}"#,
    );
    let core = connected(transport);
    let runs = block_on(core.automation_runs("t1")).unwrap();
    assert_eq!(
        (runs[0].status.in_flight_label(), runs[0].unread),
        (Some("Running"), false)
    );
    assert_eq!(
        (runs[1].unread, runs[1].duration.as_deref()),
        (true, Some("1m 42s"))
    );
    assert_eq!(runs[2].failure_stage.as_deref(), Some("Host"));
    assert_eq!(runs[2].session_cost.as_deref(), Some("Session cost $1.23"));
    assert!(runs[2].needs_approval && runs[2].error_detail.as_deref() == Some("Offline"));
    assert_eq!(runs[3].session_cost.as_deref(), Some("Session cost <$0.01"));
    assert!(!runs[3].needs_approval && runs[3].failure_reason.as_deref() == Some("Run skipped."));
    assert!(matches!(
        block_on(core.automation_runs("../x")),
        Err(SessionError::InvalidIdentifier { .. })
    ));

    // Succeeded run ignores stale error_detail; duration/cost/status/failure-code formatting.
    let ok = run_from(&json!({"id":"r","status":"succeeded","conversation_id":"c","conversation_status":"running","error_detail":"old"})).unwrap();
    assert!(ok.error_detail.is_none() && ok.session_running);
    assert_eq!(
        (
            format_run_duration(10, 10).as_deref(),
            format_run_duration(0, 7500).as_deref(),
            format_run_duration(10, 5)
        ),
        (Some("1s"), Some("2h 5m"), None)
    );
    assert_eq!(format_cost_usd(0.0), "$0.00");
    assert_eq!(format_cost_usd(12.5), "$12.50");
    assert_eq!(
        AutomationRunStatus::from_wire("scheduled").in_flight_label(),
        Some("Queued")
    );
    assert_eq!(
        AutomationRunStatus::from_wire("unknown_x"),
        AutomationRunStatus::Unknown {
            value: "unknown_x".into()
        }
    );
    assert_eq!(
        describe_run_failure(
            Some("reauthorization_required"),
            &AutomationRunStatus::Failed
        )
        .0,
        Some("Owner")
    );
    assert_eq!(
        describe_run_failure(
            Some("permission_mode_unsupported"),
            &AutomationRunStatus::Failed
        )
        .0,
        Some("Permissions")
    );
}

#[test]
#[allow(clippy::too_many_lines, reason = "consolidated scenario test")]
fn shared_automations_run_pull_requests_and_grants() {
    let transport = RouteTransport::local();
    transport.ok(
        "/v1/scheduled-tasks/shared",
        format!(r#"{{"scheduled_tasks":[{TASK}],"next_cursor":"c2"}}"#),
    );
    transport.ok(
        "/v1/scheduled-tasks/t1/run-pull-requests",
        r#"{"runs":[{"run_id":"r1","pull_requests":[
            {"url":"https://git.example.com/acme/app/pull/7","provider":"github","repository":"acme/app","number":7,"title":"Fix","relationship":"created","state":"MERGED"},
            {"url":"https://git.example.com/acme/app/pull/8","provider":"gitlab","provider_display":{"number_prefix":"!"},"repository":"acme/app","number":8,"relationship":"worked_on","state":"OPEN","is_draft":true}]}]}"#,
    );
    transport.ok("/v1/scheduled-tasks/t1/permissions", r#"{"permissions":[{"user_id":"owner@example.com","level":4,"display_name":"Owner"},{"user_id":"ana@example.com","level":1,"display_name":"Ana"},{"user_id":"eng-team","level":1,"display_name":""}]}"#);
    transport.respond(
        Some("PUT"),
        "/v1/scheduled-tasks/t1/permissions",
        None,
        Reply::json(200, r#"{"user_id":"bob@example.com","level":1}"#),
    );
    transport.respond(
        Some("DELETE"),
        "/v1/scheduled-tasks/t1/permissions/bob@example.com",
        None,
        Reply::json(204, ""),
    );
    let core = connected(transport);

    let page = block_on(core.shared_automations(Some("c1"))).unwrap();
    assert_eq!(page.next_cursor.as_deref(), Some("c2"));
    assert!(page.automations.iter().all(|a| a.shared_with_me));
    let shared_req = core
        .transport()
        .taken()
        .into_iter()
        .find(|r| path_of(r) == "/v1/scheduled-tasks/shared")
        .unwrap();
    assert_eq!(
        (
            query_value(&shared_req, "limit").as_deref(),
            query_value(&shared_req, "after").as_deref()
        ),
        (Some("50"), Some("c1"))
    );

    let runs = block_on(core.automation_run_pull_requests("t1")).unwrap();
    assert_eq!(runs.len(), 1);
    let run = &runs[0];
    assert_eq!(
        run.pull_requests
            .iter()
            .map(|p| (p.number.as_str(), p.status))
            .collect::<Vec<_>>(),
        [
            ("#7", RunPullRequestStatus::Merged),
            ("!8", RunPullRequestStatus::Draft)
        ]
    );
    assert_eq!(
        run_pull_requests_summary(&run.pull_requests),
        "PRs: 1 draft, 1 merged"
    );
    assert_eq!(
        run_pull_requests_summary(&run.pull_requests[..1]),
        "PR #7 merged"
    );

    assert_eq!(
        block_on(core.automation_grants("t1")).unwrap(),
        [
            AutomationGrant {
                user_id: "ana@example.com".into(),
                display_name: "Ana".into()
            },
            AutomationGrant {
                user_id: "eng-team".into(),
                display_name: "eng-team".into()
            },
        ]
    );
    block_on(core.grant_automation_access("t1", " bob@example.com ")).unwrap();
    block_on(core.revoke_automation_access("t1", "bob@example.com")).unwrap();
    assert!(matches!(
        block_on(core.grant_automation_access("t1", "a/b")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}

#[test]
fn cloning_and_share_disabled_reasons_reflect_state_and_errors() {
    let transport = RouteTransport::local();
    let copy = r#"{"id":"t2","name":"Standup (copy)","prompt":"p","rrule":"FREQ=DAILY;BYHOUR=9;BYMINUTE=0","agent_id":"a1","timezone":"UTC","state":"paused","next_run_at":null,"updated_at":1}"#;
    transport.enqueue(
        "POST",
        "/v1/scheduled-tasks/t1/clone",
        vec![
            Reply::json(201, copy),
            Reply::json(403, r#"{"detail":"Only the owner"}"#),
        ],
    );
    let core = connected(transport);
    let mut original = automation("t1", "Standup", AutomationState::Paused, None);
    original.host_id = Some("h1".into());
    let cloned = block_on(core.clone_automation(&original)).unwrap();
    assert_eq!(
        automation_clone_message(&cloned),
        "Automation cloned. The copy is paused like the original."
    );
    assert_eq!(
        automation_clone_message(&automation("c", "c", AutomationState::Active, Some(10))),
        "Automation cloned. Pause or delete the original so they don't both run."
    );
    let refused = block_on(core.clone_automation(&original)).unwrap_err();
    assert!(
        automation_clone_failure(&refused).starts_with("Couldn\u{2019}t clone the automation: ")
    );
    assert_eq!(
        automation_clone_failure(&SessionError::Rejected {
            status: 503,
            message: "down".into()
        }),
        "Couldn\u{2019}t clone the automation"
    );
    assert!(
        automation_share_disabled_reason(false, false, true)
            .is_some_and(|s| s.contains("Clone it"))
    );
    assert!(
        automation_share_disabled_reason(true, false, true).is_some_and(|s| s.contains("disabled"))
    );
}

#[test]
fn server_pages_reads_features_sharing_policies_and_validates_types() {
    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/info",
        r#"{"automations_enabled":true,"features":{"usage_page":true,"gadgets":true}}"#,
    );
    let pages = block_on(core.server_pages()).unwrap();
    assert!(pages.automations && pages.usage && pages.gadgets && !pages.canvas);
    core.transport().ok("/v1/info", r#"{"features":7}"#);
    assert!(
        matches!(block_on(core.server_pages()), Err(SessionError::MalformedResponse { detail }) if detail.starts_with("/v1/info: "))
    );

    let recorded =
        ServerPages::from_value(&fixture_json("sessions/recorded-v1-info.json")["response"])
            .unwrap();
    assert!(
        recorded.inbox_items
            && recorded.automation_inbox
            && recorded.project_repository_creation
            && !recorded.advisor
    );

    let full_json: Value = serde_json::from_str(
        r#"{
        "single_user": false, "sharing_mode": "on", "public_sharing_max_level": "edit",
        "automations_enabled": true, "scheduled_task_session_modes": true, "scheduled_task_projects": true,
        "scheduled_task_workflow_id": true, "managed_sandboxes_enabled": true, "archive_worktree_cleanup": true,
        "session_mute": true, "project_mute": true, "session_nest_moves": true,
        "workflows": true, "workflow_sharing": true, "inbox_items_available": true, "proactive_agent_available": true,
        "sibling_sessions": true, "sibling_session_destinations": "current_host_or_new_sandbox",
        "scheduled_task_subhour": true, "scheduled_task_subhour_new_sandbox": true, "scheduled_task_trigger_headers": true,
        "automation_trigger_poll_minutes": 15, "session_message_max_chars": 32000,
        "scheduled_task_mcp_services": true, "enabled_connections": ["github", "mcp"],
        "scheduled_task_source_sessions": true, "scheduled_task_sharing": true, "scheduled_task_shared_with_me": true,
        "scheduled_task_run_pull_requests": true, "scheduled_task_harness_settings": true,
        "scheduled_task_approval_skipping_modes": true, "session_create_permission_modes": true,
        "scheduled_task_clone": true, "scheduled_task_default_timezone": true,
        "features": {
            "usage_page": true, "canvas": true, "automations_v2": true, "session_orchestration": true,
            "floating_composer": true, "splittable_terminal_view_ui": true, "grid_sessions_display_ui": true,
            "project_kanban": true, "workflows": true, "gadgets": true
        }
    }"#,
    )
    .unwrap();
    let full = ServerPages::from_value(&full_json).unwrap();
    assert!(
        full.automations_v2
            && full.automation_triggers
            && full.workflows
            && full.workflow_sharing
            && full.advisor
    );
    assert!(
        full.floating_composer
            && full.splittable_terminal_view
            && full.session_grids
            && full.project_kanban
    );
    assert!(full.public_edit && full.session_mute && full.project_mute && full.session_nest_moves);
    assert!(
        full.automation_subhour
            && full.automation_mcp_services
            && full.automation_sharing
            && full.automation_clone
    );
    assert_eq!(
        (
            full.automation_trigger_poll_minutes,
            full.session_message_max_chars
        ),
        (15, 32_000)
    );
    assert_eq!(
        full.sibling_destinations,
        SiblingDestinations::CurrentHostOrNewSandbox
    );
}

#[test]
fn server_pages_enforces_sharing_gating_and_type_validation() {
    // Gating rules: single_user hides sharing; sharing_mode=off/read_only/restricted; gadget opened links; bad types error.
    let single = ServerPages::from_value(&json!({"single_user": true, "sharing_mode": "off", "workflows": true, "workflow_sharing": true, "scheduled_task_mcp_services": true, "enabled_connections": [], "features": {"workflows": true, "gadgets": true}, "gadget_shared_list": true, "gadget_shared_listing": false})).unwrap();
    assert!(
        !single.sharing
            && !single.sharing_disabled
            && !single.workflow_sharing
            && !single.automation_mcp_services
    );
    assert!(single.gadget_shared_list && single.gadget_shared_from_opened);
    let restricted = ServerPages::from_value(
        &json!({"sharing_mode": "restricted_read_only", "public_sharing_enabled": false}),
    )
    .unwrap();
    assert!(
        restricted.sharing_read_only && restricted.sharing_restricted && !restricted.public_sharing
    );
    for bad in [
        json!({"sharing_mode": 1}),
        json!({"features": {"usage_page": "yes"}}),
        json!({"public_sharing_enabled": "no"}),
    ] {
        assert!(ServerPages::from_value(&bad).is_err(), "{bad}");
    }
}
