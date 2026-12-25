//! Automations: decoding, ordering, draft diffs, CRUD, run history, sharing, cloning, and `/v1/info` pages.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use serde_json::{Value, json};

use super::super::SessionError as E;
use super::super::test_support::{
    RouteTransport, body_json, connected, core_ok, fixture_json, json_str, path_of, query_value,
    run,
};
use super::{
    Automation, AutomationDraft, AutomationFilter as F, AutomationRunStatus as RunSt,
    AutomationSort as S, AutomationState as St, AutomationWorkflowChange as Wf,
    RunPullRequestStatus as PrSt, ServerPages, arrange_automations, automation_from, draft_body,
    parse_cost_limit, run_from, run_pull_requests_summary,
};
use crate::session_families::SiblingDestinations;

const TASK: &str = r#"{"id":"t1","name":"Standup","prompt":"Summarize","rrule":"FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=0","agent_id":"a1","timezone":"America/New_York","session_mode":"continue","state":"active","last_run_at":1793800000,"last_run_status":"succeeded","last_run_conversation_id":"c9","next_run_at":"2026-11-05T08:00:00+00:00","updated_at":1793700000.5}"#;
const TASKS: &str = "/v1/scheduled-tasks";

fn auto(id: &str, name: &str, state: St, next: Option<i64>) -> Automation {
    let raw = format!(r#"{{"id":"{id}","name":"{name}","rrule":"","state":"active"}}"#);
    let mut item = automation_from(&json_str(&raw)).unwrap();
    (item.state, item.next_run_at) = (state, next);
    item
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
fn decodes_lists_arranges_and_runs_crud() {
    let prompt = "This automation watches Jira and starts one Omnigent session for each newly created ticket that matches.";
    let trig = format!(
        r#"{{"id":"trigger","name":"Triage","state":"active","session_mode":"continue","prompt":"{prompt}","rrule":null,"mcp_services":["jira"],"max_cost_usd":2.5,"viewer_role":"viewer","owner_display_name":"","owner_user_id":"ana@example.com"}}"#
    );
    let t2 = r#"{"id":"t2","name":"Odd","rrule":"x","state":"archived","shareable":false}"#;
    let t = RouteTransport::local();
    t.on("POST", TASKS, 201, trig.clone());
    t.ok(
        TASKS,
        format!(r#"{{"scheduled_tasks":[{TASK},{trig},{t2}]}}"#),
    );
    let core = connected(t);
    let mut req = draft();
    (req.prompt, req.host_id) = (prompt.into(), Some("host".into()));
    let c = run(core.create_automation(&req)).unwrap();
    assert!(c.is_trigger && c.shared_with_me && c.owner_name == "ana@example.com");
    assert!(
        draft_body(&draft(), Some(&c))
            .unwrap()
            .get("rrule")
            .is_none()
    );

    let rows = run(core.automations()).unwrap();
    assert!(rows[0].next_run_at == Some(1_793_865_600) && rows[0].continues_session);
    assert!(matches!(&rows[2].state, St::Unknown { value } if value == "archived"));
    let mut bad = json_str(TASK);
    bad["updated_at"] = json!(1e30);
    assert!(automation_from(&bad).is_err());

    let all = [
        auto("p2", "zeta", St::Paused, None),
        auto("a2", "Later", St::Active, Some(200)),
        auto("a1", "Soon", St::Active, Some(100)),
    ];
    let ids = |f, s, q| {
        arrange_automations(&all, f, s, q)
            .into_iter()
            .map(|a| a.id)
            .collect::<Vec<_>>()
            .join(",")
    };
    assert_eq!(ids(F::All, S::NextRun, ""), "a1,a2,p2");
    assert_eq!(ids(F::Active, S::NextRun, " LATER "), "a2");
    assert_eq!(ids(F::All, S::Name, ""), "a2,a1,p2");

    let p = |s: &str| format!("{TASKS}/{s}");
    let t = RouteTransport::local();
    t.on("POST", TASKS, 201, TASK)
        .on_ok("PATCH", &p("t1"), TASK);
    t.queue(
        "POST",
        &p("t1/run"),
        [
            (202, r#"{"triggered":true,"id":"t1","run_id":"r9"}"#),
            (202, r#"{"triggered":true,"id":"t1"}"#),
        ],
    );
    t.on_ok("DELETE", &p("t1"), r#"{"deleted":true}"#)
        .on("DELETE", &p("gone"), 404, "{}");
    t.on("DELETE", &p("stuck"), 409, r#"{"detail":"busy"}"#)
        .on_ok(
            "PUT",
            &p("default-timezone"),
            r#"{"timezone":"America/Chicago"}"#,
        );
    let c = connected(t);
    let mut create = draft();
    (
        create.name,
        create.prompt,
        create.continues_session,
        create.host_id,
    ) = (
        " Standup ".into(),
        "Summarize".into(),
        Some(true),
        Some("h1".into()),
    );
    let saved = run(c.create_automation(&create)).unwrap();
    run(c.update_automation(&saved, &create)).unwrap();
    run(c.set_automation_paused("t1", true)).unwrap();
    assert_eq!(
        run(c.start_automation_run("t1")).unwrap().as_deref(),
        Some("r9")
    );
    assert_eq!(run(c.start_automation_run("t1")).unwrap(), None);
    run(c.delete_automation("t1")).unwrap();
    run(c.delete_source_automation("gone")).unwrap();
    assert!(matches!(
        run(c.delete_source_automation("stuck")),
        Err(E::Rejected { status: 409, .. })
    ));
    run(c.report_automation_timezone(" America/Chicago ")).unwrap();
    let w = c.transport().writes();
    assert!(
        body_json(&w[0])["session_mode"] == "continue" && body_json(&w[1]).get("prompt").is_none()
    );
    assert_eq!(body_json(&w[2]), json!({"state": "paused"}));
}

#[test]
fn draft_body_encodes_targets_workflows_and_sparse_edits() {
    let mut pinned = draft();
    (pinned.host_id, pinned.workspace, pinned.project_id) =
        (Some("h1".into()), Some(" /src ".into()), Some("p1".into()));
    (
        pinned.sends_overrides,
        pinned.model_override,
        pinned.max_cost_usd,
    ) = (true, Some("opus".into()), "3".into());
    pinned.mcp_services = Some(vec!["github".into()]);
    let b = draft_body(&pinned, None).unwrap();
    assert!(b["host_id"] == "h1" && b["workspace"] == "/src" && b["max_cost_usd"] == 3.0);

    let wf = "0123456789abcdef0123456789abcdef";
    let mut rec = json_str(TASK);
    (rec["workflow_id"], rec["workflow_details"]) = (json!(wf), json!("prior"));
    let stored = automation_from(&rec).unwrap();
    let mut sel = draft();
    sel.runs_in_sandbox = true;
    sel.prompt = String::new();
    sel.workflow = Some(Wf::Run {
        id: wf.into(),
        details: " fresh ".into(),
    });
    let c = draft_body(&sel, None).unwrap();
    assert!(
        c["execution_target"] == "managed_sandbox"
            && c["workflow_id"] == wf
            && c.get("prompt").is_none()
    );
    sel.workflow = Some(Wf::Clear);
    sel.prompt = "new".into();
    assert_eq!(
        draft_body(&sel, Some(&stored)).unwrap()["workflow_id"],
        Value::Null
    );
    assert!(draft_body(&draft(), None).is_err() && parse_cost_limit("2.50") == Ok(Some(2.5)));

    let mut saved = auto("t1", "Triage", St::Active, None);
    (saved.agent_id, saved.prompt, saved.continues_session) =
        ("claude".into(), "Look".into(), true);
    (saved.project_id, saved.model_override, saved.max_cost_usd) =
        (Some("p1".into()), Some("opus".into()), Some("3".into()));
    saved.mcp_services = vec!["github".into(), "jira".into()];
    let mut same = draft();
    same.continues_session = Some(true);
    same.max_cost_usd = "3".into();
    same.mcp_services = Some(vec!["jira".into(), "github".into()]);
    let unchanged = draft_body(&same, Some(&saved)).unwrap();
    for k in [
        "agent_id",
        "session_mode",
        "prompt",
        "max_cost_usd",
        "mcp_services",
    ] {
        assert!(unchanged.get(k).is_none());
    }
    let mut ch = draft();
    (ch.continues_session, ch.sends_overrides, ch.runs_in_sandbox) = (Some(false), true, true);
    ch.mcp_services = Some(Vec::new());
    let ed = draft_body(&ch, Some(&saved)).unwrap();
    assert!(ed["execution_target"] == "managed_sandbox" && ed["session_mode"] == "new");
    assert!(ed["project_id"] == Value::Null && ed["model_override"] == Value::Null);
}

#[test]
fn runs_sharing_grants_cloning_and_server_pages() {
    let body = r#"{"runs":[{"id":"r2","scheduled_task_id":"t1","status":"succeeded","scheduled_at":50,"fired_at":50,"finished_at":152,"conversation_id":"c2","conversation_updated_at":160,"conversation_status":"idle","viewer_last_seen":120,"viewer_unread":false},{"id":"r1","scheduled_task_id":"t1","status":"failed","scheduled_at":10,"error_code":"no_online_host","error_detail":"Offline","session_cost_usd":1.234,"conversation_id":"c1","conversation_pending_approvals":2}]}"#;
    let r = run(core_ok("/v1/scheduled-tasks/t1/runs", body).automation_runs("t1")).unwrap();
    assert!(r[0].unread && r[0].duration.as_deref() == Some("1m 42s"));
    assert!(r[1].failure_stage.as_deref() == Some("Host") && r[1].needs_approval);
    let ok_run = run_from(&json_str(r#"{"id":"r","status":"succeeded","conversation_id":"c","conversation_status":"running","error_detail":"old"}"#)).unwrap();
    assert!(
        ok_run.error_detail.is_none() && matches!(RunSt::from_wire("x"), RunSt::Unknown { .. })
    );

    let p = |s: &str| format!("{TASKS}/{s}");
    let t = RouteTransport::local();
    let prs_json = r#"{"runs":[{"run_id":"r1","pull_requests":[{"url":"https://git.example.com/acme/app/pull/7","provider":"github","repository":"acme/app","number":7,"title":"Fix","relationship":"created","state":"MERGED"},{"url":"https://git.example.com/acme/app/pull/8","provider":"gitlab","provider_display":{"number_prefix":"!"},"repository":"acme/app","number":8,"relationship":"worked_on","state":"OPEN","is_draft":true}]}]}"#;
    t.ok(
        &p("shared"),
        format!(r#"{{"scheduled_tasks":[{TASK}],"next_cursor":"c2"}}"#),
    );
    t.ok(&p("t1/run-pull-requests"), prs_json);
    t.ok(&p("t1/permissions"), r#"{"permissions":[{"user_id":"owner@example.com","level":4},{"user_id":"ana@example.com","level":1,"display_name":"Ana"}]}"#);
    t.on_ok(
        "PUT",
        &p("t1/permissions"),
        r#"{"user_id":"bob@example.com","level":1}"#,
    );
    t.on("DELETE", &p("t1/permissions/bob@example.com"), 204, "")
        .on("POST", &p("t1/clone"), 201, TASK);
    let c = connected(t);
    let page = run(c.shared_automations(Some("c1"))).unwrap();
    assert!(page.next_cursor.as_deref() == Some("c2") && page.automations[0].shared_with_me);
    let req = c
        .transport()
        .taken()
        .into_iter()
        .find(|r| path_of(r) == p("shared"))
        .unwrap();
    assert_eq!(query_value(&req, "after").as_deref(), Some("c1"));
    let prs = &run(c.automation_run_pull_requests("t1")).unwrap()[0].pull_requests;
    assert_eq!((prs[0].status, prs[1].status), (PrSt::Merged, PrSt::Draft));
    assert_eq!(run_pull_requests_summary(prs), "PRs: 1 draft, 1 merged");
    assert_eq!(run(c.automation_grants("t1")).unwrap().len(), 1);
    run(c.grant_automation_access("t1", " bob@example.com ")).unwrap();
    run(c.revoke_automation_access("t1", "bob@example.com")).unwrap();
    let mut orig = auto("t1", "Standup", St::Paused, None);
    orig.host_id = Some("h1".into());
    assert_eq!(run(c.clone_automation(&orig)).unwrap().id, "t1");

    let rec = ServerPages::from_value(&fixture_json("sessions/recorded-v1-info.json")["response"])
        .unwrap();
    assert!(rec.inbox_items && rec.automation_inbox && !rec.advisor);
    let full_raw = r#"{"single_user":false,"sharing_mode":"on","public_sharing_max_level":"edit","automations_enabled":true,"workflows":true,"workflow_sharing":true,"sibling_sessions":true,"sibling_session_destinations":"current_host_or_new_sandbox","automation_trigger_poll_minutes":15,"session_message_max_chars":32000,"scheduled_task_mcp_services":true,"enabled_connections":["mcp"],"features":{"usage_page":true,"automations_v2":true,"session_orchestration":true,"project_kanban":true,"workflows":true,"gadgets":true}}"#;
    let full = ServerPages::from_value(&json_str(full_raw)).unwrap();
    assert!(full.automations_v2 && full.workflow_sharing && full.advisor && full.public_edit);
    assert_eq!(
        full.sibling_destinations,
        SiblingDestinations::CurrentHostOrNewSandbox
    );
    let rest = ServerPages::from_value(&json_str(
        r#"{"sharing_mode":"restricted_read_only","public_sharing_enabled":false}"#,
    ))
    .unwrap();
    assert!(rest.sharing_read_only && rest.sharing_restricted && !rest.public_sharing);
    assert!(ServerPages::from_value(&json_str(r#"{"sharing_mode":1}"#)).is_err());
}
