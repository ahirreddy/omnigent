//! Automations: decoding, ordering, draft diffs, CRUD, run history, sharing, cloning, and `/v1/info` pages.

use serde_json::{Value, json};

use super::super::SessionError as E;
use super::super::test_support::{
    RouteTransport, body_json, connected, core_ok, fixture_json, json_str, path_of, query_value,
    run,
};
use super::{
    Automation, AutomationDraft, AutomationFilter as F, AutomationRunStatus as RunSt,
    AutomationSort as S, AutomationState as St, AutomationWorkflowChange as Wf,
    RunPullRequestStatus as PrSt, ServerPages, arrange_automations, automation_clone_failure,
    automation_clone_message, automation_from, automation_share_disabled_reason,
    describe_run_failure, draft_body, format_cost_usd, format_run_duration, parse_cost_limit,
    run_from, run_pull_requests_summary,
};
use crate::session_families::SiblingDestinations;

const TASK: &str = r#"{"id":"t1","name":"Standup","prompt":"Summarize","rrule":"FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYHOUR=8;BYMINUTE=0","agent_id":"a1","timezone":"America/New_York","session_mode":"continue","state":"active","last_run_at":1793800000,"last_run_status":"succeeded","last_run_conversation_id":"c9","next_run_at":"2026-11-05T08:00:00+00:00","updated_at":1793700000.5}"#;
const TASKS: &str = "/v1/scheduled-tasks";

fn err<T>(r: Result<T, E>) -> E {
    r.err().unwrap()
}

fn auto(id: &str, name: &str, state: St, next: Option<i64>) -> Automation {
    let raw = format!(r#"{{"id":"{id}","name":"{name}","rrule":"","state":"active"}}"#);
    let mut item = automation_from(&json_str(&raw)).unwrap();
    item.state = state;
    item.next_run_at = next;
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
fn lists_decodes_triggers_and_validates_task_fields() {
    let prompt = "This automation watches Jira and starts one Omnigent session for each newly created ticket that matches.";
    let trig = format!(
        r#"{{"id":"trigger","name":"Triage","state":"active","session_mode":"continue","prompt":"{prompt}","rrule":null,"mcp_services":["jira"],"max_cost_usd":2.5,"source_session_id":"copy1","viewer_role":"viewer","owner_display_name":"","owner_user_id":"ana@example.com"}}"#
    );
    let t2 = r#"{"id":"t2","name":"Odd","rrule":"x","state":"archived","shareable":false}"#;
    let list = format!(r#"{{"scheduled_tasks":[{TASK},{trig},{t2}]}}"#);
    let t = RouteTransport::local();
    t.on("POST", TASKS, 201, trig).ok(TASKS, list);
    let core = connected(t);
    let mut req = draft();
    req.prompt = prompt.into();
    req.host_id = Some("host".into());
    let c = run(core.create_automation(&req)).unwrap();
    assert!(c.is_trigger && c.shared_with_me && c.owner_name == "ana@example.com");
    assert_eq!(c.schedule_text, "");
    assert!(c.max_cost_usd.as_deref() == Some("2.5") && c.mcp_services == ["jira"]);
    assert!(
        draft_body(&draft(), Some(&c))
            .unwrap()
            .get("rrule")
            .is_none()
    );
    let rows = run(core.automations()).unwrap();
    let r0 = &rows[0];
    assert!(r0.schedule_text == "Weekdays at 8:00 AM" && r0.next_run_at == Some(1_793_865_600));
    assert!(r0.updated_at == 1_793_700_000 && r0.continues_session && r0.shareable);
    assert!(matches!(&rows[2].state, St::Unknown { value } if value == "archived"));
    assert!(!rows[2].shareable);
    core.transport().ok(TASKS, r#"{"tasks":[]}"#);
    assert!(matches!(
        err(run(core.automations())),
        E::MalformedResponse { .. }
    ));
    let mut bad = json_str(TASK);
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
    let bad_mcp = r#"{"id":"t","name":"J","rrule":"x","state":"active","mcp_services":[3]}"#;
    assert!(automation_from(&json_str(bad_mcp)).is_err());
}

#[test]
fn arranges_by_next_run_or_name_and_filters_by_state_and_query() {
    let all = [
        auto("p2", "zeta", St::Paused, None),
        auto("a3", "No next", St::Active, None),
        auto("a2", "Later", St::Active, Some(200)),
        auto("p1", "Alpha", St::Paused, None),
        auto("a1", "Soon", St::Active, Some(100)),
    ];
    let chk = |f, s, q, want| {
        let got = arrange_automations(&all, f, s, q);
        let ids: Vec<_> = got.iter().map(|a| a.id.as_str()).collect();
        assert_eq!(ids.join(","), want);
    };
    chk(F::All, S::NextRun, "", "a1,a2,a3,p1,p2");
    chk(F::Paused, S::NextRun, "", "p1,p2");
    chk(F::Active, S::NextRun, " LATER ", "a2");
    chk(F::All, S::Name, "", "p1,a2,a3,a1,p2");
    chk(F::Active, S::Name, "", "a2,a3,a1");
}

#[test]
fn crud_run_now_delete_idempotency_and_default_timezone() {
    let p = |s: &str| format!("{TASKS}/{s}");
    let r1 = r#"{"triggered":true,"id":"t1","run_id":"r9"}"#;
    let r2 = r#"{"triggered":true,"id":"t1"}"#;
    let tz1 = r#"{"timezone":"America/Chicago"}"#;
    let tz2 = r#"{"detail":"not supported"}"#;
    let (nf, busy) = (r#"{"detail":"Not found"}"#, r#"{"detail":"busy"}"#);
    let t = RouteTransport::local();
    t.on("POST", TASKS, 201, TASK);
    t.on_ok("PATCH", &p("t1"), TASK);
    t.queue("POST", &p("t1/run"), [(202, r1), (202, r2)]);
    t.on_ok("DELETE", &p("t1"), r#"{"deleted":true}"#);
    t.on("DELETE", &p("gone"), 404, nf);
    t.on("DELETE", &p("stuck"), 409, busy);
    t.queue("PUT", &p("default-timezone"), [(200, tz1), (501, tz2)]);
    let c = connected(t);
    let mut create = draft();
    create.name = "  Standup ".into();
    create.prompt = "Summarize".into();
    create.rrule = "FREQ=DAILY;BYHOUR=9;BYMINUTE=0".into();
    create.agent_id = "a1".into();
    create.continues_session = Some(true);
    create.host_id = Some("h1".into());
    let saved = run(c.create_automation(&create)).unwrap();
    run(c.update_automation(&saved, &create)).unwrap();
    run(c.set_automation_paused("t1", true)).unwrap();
    let run_now = || run(c.start_automation_run("t1")).unwrap();
    assert!(run_now().as_deref() == Some("r9") && run_now().is_none());
    run(c.delete_automation("t1")).unwrap();
    run(c.delete_source_automation("gone")).unwrap();
    assert!(matches!(
        err(run(c.delete_source_automation("stuck"))),
        E::Rejected { status: 409, .. }
    ));
    let tz = |z: &str| run(c.report_automation_timezone(z));
    tz(" America/Chicago ").unwrap();
    assert!(tz("America/Chicago").is_err());
    assert!(matches!(err(tz("  ")), E::Rejected { status: 400, .. }));
    assert!(matches!(
        err(run(c.delete_automation("../x"))),
        E::InvalidIdentifier { .. }
    ));
    let w = c.transport().writes();
    assert_eq!(body_json(&w[0])["session_mode"], "continue");
    assert!(body_json(&w[1]).get("prompt").is_none());
    assert_eq!(body_json(&w[2]), json!({"state": "paused"}));
    assert_eq!(body_json(&w[8]), json!({"timezone": "America/Chicago"}));
}

#[test]
fn draft_body_encodes_targets_overrides_workflows_and_validation() {
    let mut pinned = draft();
    pinned.host_id = Some("h1".into());
    pinned.workspace = Some(" /src/app ".into());
    pinned.base_branch = Some("HEAD".into());
    pinned.project_id = Some("p1".into());
    pinned.sends_overrides = true;
    pinned.model_override = Some("opus".into());
    pinned.permission_mode = Some("acceptEdits".into());
    pinned.max_cost_usd = "3".into();
    pinned.mcp_services = Some(vec!["github".into()]);
    let b = draft_body(&pinned, None).unwrap();
    assert!(b["host_id"] == "h1" && b["workspace"] == "/src/app" && b["base_branch"] == "HEAD");
    assert!(b["model_override"] == "opus" && b["max_cost_usd"] == 3.0);
    assert_eq!(b["mcp_services"], json!(["github"]));
    pinned.runs_in_sandbox = true;
    pinned.sends_overrides = false;
    let sbx = draft_body(&pinned, None).unwrap();
    assert_eq!(sbx["execution_target"], "managed_sandbox");
    assert!(
        sbx.get("host_id").is_none()
            && sbx.get("workspace").is_none()
            && sbx.get("model_override").is_none()
    );
    let wf = "0123456789abcdef0123456789abcdef";
    let mut rec = json_str(TASK);
    rec["workflow_id"] = json!(wf);
    rec["workflow_details"] = json!("prior details");
    let stored = automation_from(&rec).unwrap();
    let mut sel = draft();
    sel.runs_in_sandbox = true;
    sel.prompt = String::new();
    sel.workflow = Some(Wf::Run {
        id: wf.into(),
        details: " fresh ".into(),
    });
    let c = draft_body(&sel, None).unwrap();
    assert!(c["workflow_id"] == wf && c["workflow_details"] == "fresh");
    assert!(c.get("prompt").is_none());
    sel.workflow = Some(Wf::Run {
        id: wf.into(),
        details: "prior details".into(),
    });
    let same = draft_body(&sel, Some(&stored)).unwrap();
    assert!(same.get("workflow_id").is_none());
    sel.workflow = Some(Wf::Clear);
    sel.prompt = "new instructions".into();
    let cl = draft_body(&sel, Some(&stored)).unwrap();
    assert!(cl["workflow_id"] == Value::Null && cl["prompt"] == "new instructions");
    let chk_err = |ws: Option<&str>, want: &str| {
        let mut bad = draft();
        bad.workspace = ws.map(str::to_owned);
        assert!(
            matches!(err(draft_body(&bad, None)), E::Rejected { message, .. } if message == want)
        );
    };
    chk_err(None, "Pick the host this automation runs on.");
    chk_err(Some("/src"), "Pick a host before pinning a workspace.");
    assert!(parse_cost_limit(" ") == Ok(None) && parse_cost_limit("2.50") == Ok(Some(2.5)));
    assert!(
        ["0", "-1", "abc", "NaN"]
            .iter()
            .all(|s| parse_cost_limit(s).is_err())
    );
}

#[test]
fn draft_edits_send_only_changed_fields_and_clear_with_null() {
    let mut saved = auto("t1", "Triage", St::Active, None);
    saved.agent_id = "claude".into();
    saved.prompt = "  Look \n".into();
    saved.continues_session = true;
    saved.session_id = Some("c1".into());
    saved.project_id = Some("p1".into());
    saved.model_override = Some("opus".into());
    saved.base_branch = Some("HEAD".into());
    saved.max_cost_usd = Some("3".into());
    saved.mcp_services = vec!["github".into(), "jira".into()];
    let mut same = draft();
    same.prompt = "  Look \n".into();
    same.continues_session = Some(true);
    same.max_cost_usd = "3".into();
    same.mcp_services = Some(vec!["jira".into(), "github".into()]);
    let unchanged = draft_body(&same, Some(&saved)).unwrap();
    let omit = [
        "agent_id",
        "session_mode",
        "prompt",
        "max_cost_usd",
        "mcp_services",
    ];
    assert!(omit.iter().all(|k| unchanged.get(k).is_none()));
    let mut ch = draft();
    ch.continues_session = Some(false);
    ch.sends_overrides = true;
    ch.start_new_session = true;
    ch.runs_in_sandbox = true;
    ch.mcp_services = Some(Vec::new());
    let ed = draft_body(&ch, Some(&saved)).unwrap();
    assert!(ed["execution_target"] == "managed_sandbox" && ed["session_mode"] == "new");
    assert_eq!(ed["mcp_services"], json!([]));
    let nulls = ["project_id", "model_override", "session_id", "max_cost_usd"];
    assert!(nulls.iter().all(|k| ed[k] == Value::Null));
    saved.runs_in_sandbox = true;
    let mut back_d = draft();
    back_d.agent_id = "polly".into();
    back_d.project_id = Some("p1".into());
    let back = draft_body(&back_d, Some(&saved)).unwrap();
    assert!(back["agent_id"] == "polly" && back["execution_target"] == "connected_host");
    assert!(back.get("project_id").is_none());
}

#[test]
fn run_history_status_durations_costs_and_failure_descriptions() {
    let body = r#"{"runs":[{"id":"r3","scheduled_task_id":"t1","status":"running","scheduled_at":100,"fired_at":101,"conversation_id":"c3","conversation_updated_at":150,"conversation_status":"running","viewer_last_seen":120,"viewer_unread":false},{"id":"r2","scheduled_task_id":"t1","status":"succeeded","scheduled_at":50,"fired_at":50,"finished_at":152,"conversation_id":"c2","conversation_updated_at":160,"conversation_status":"idle","viewer_last_seen":120,"viewer_unread":false},{"id":"r1","scheduled_task_id":"t1","status":"failed","scheduled_at":10,"error_code":"no_online_host","error_detail":"Offline","session_cost_usd":1.234,"conversation_id":"c1","conversation_pending_approvals":2},{"id":"r0","scheduled_task_id":"t1","status":"skipped","scheduled_at":5,"error_code":"brand_new","session_cost_usd":0.004}]}"#;
    let c = core_ok("/v1/scheduled-tasks/t1/runs", body);
    let r = run(c.automation_runs("t1")).unwrap();
    assert!(r[0].status.in_flight_label() == Some("Running") && !r[0].unread);
    assert!(r[1].unread && r[1].duration.as_deref() == Some("1m 42s"));
    assert!(r[2].failure_stage.as_deref() == Some("Host") && r[2].needs_approval);
    assert_eq!(r[2].session_cost.as_deref(), Some("Session cost $1.23"));
    assert_eq!(r[2].error_detail.as_deref(), Some("Offline"));
    assert!(r[3].session_cost.as_deref() == Some("Session cost <$0.01") && !r[3].needs_approval);
    assert_eq!(r[3].failure_reason.as_deref(), Some("Run skipped."));
    assert!(matches!(
        err(run(c.automation_runs("../x"))),
        E::InvalidIdentifier { .. }
    ));
    let ok_raw = r#"{"id":"r","status":"succeeded","conversation_id":"c","conversation_status":"running","error_detail":"old"}"#;
    let ok = run_from(&json_str(ok_raw)).unwrap();
    assert!(ok.error_detail.is_none() && ok.session_running);
    assert_eq!(format_run_duration(10, 10).as_deref(), Some("1s"));
    assert_eq!(format_run_duration(0, 7500).as_deref(), Some("2h 5m"));
    assert_eq!(format_run_duration(10, 5), None);
    assert!(format_cost_usd(0.0) == "$0.00" && format_cost_usd(12.5) == "$12.50");
    assert_eq!(
        RunSt::from_wire("scheduled").in_flight_label(),
        Some("Queued")
    );
    let unk = RunSt::from_wire("unknown_x");
    assert!(matches!(unk, RunSt::Unknown { value } if value == "unknown_x"));
    let fail = |code| describe_run_failure(Some(code), &RunSt::Failed).0;
    assert_eq!(fail("reauthorization_required"), Some("Owner"));
    assert_eq!(fail("permission_mode_unsupported"), Some("Permissions"));
}

#[test]
fn shared_automations_run_pull_requests_and_grants() {
    let prs_json = r#"{"runs":[{"run_id":"r1","pull_requests":[{"url":"https://git.example.com/acme/app/pull/7","provider":"github","repository":"acme/app","number":7,"title":"Fix","relationship":"created","state":"MERGED"},{"url":"https://git.example.com/acme/app/pull/8","provider":"gitlab","provider_display":{"number_prefix":"!"},"repository":"acme/app","number":8,"relationship":"worked_on","state":"OPEN","is_draft":true}]}]}"#;
    let perms = r#"{"permissions":[{"user_id":"owner@example.com","level":4,"display_name":"Owner"},{"user_id":"ana@example.com","level":1,"display_name":"Ana"},{"user_id":"eng-team","level":1,"display_name":""}]}"#;
    let shared_body = format!(r#"{{"scheduled_tasks":[{TASK}],"next_cursor":"c2"}}"#);
    let bob = r#"{"user_id":"bob@example.com","level":1}"#;
    let p = |s: &str| format!("{TASKS}/{s}");
    let t = RouteTransport::local();
    t.ok(&p("shared"), shared_body);
    t.ok(&p("t1/run-pull-requests"), prs_json);
    t.ok(&p("t1/permissions"), perms);
    t.on_ok("PUT", &p("t1/permissions"), bob);
    t.on("DELETE", &p("t1/permissions/bob@example.com"), 204, "");
    let c = connected(t);
    let page = run(c.shared_automations(Some("c1"))).unwrap();
    assert_eq!(page.next_cursor.as_deref(), Some("c2"));
    assert!(page.automations.iter().all(|a| a.shared_with_me));
    let taken = c.transport().taken();
    let req = taken.iter().find(|r| path_of(r) == p("shared")).unwrap();
    assert_eq!(query_value(req, "limit").as_deref(), Some("50"));
    assert_eq!(query_value(req, "after").as_deref(), Some("c1"));
    let runs = run(c.automation_run_pull_requests("t1")).unwrap();
    assert_eq!(runs.len(), 1);
    let prs = &runs[0].pull_requests;
    let got: Vec<_> = prs.iter().map(|p| (p.number.as_str(), p.status)).collect();
    assert_eq!(got, [("#7", PrSt::Merged), ("!8", PrSt::Draft)]);
    assert_eq!(run_pull_requests_summary(prs), "PRs: 1 draft, 1 merged");
    assert_eq!(run_pull_requests_summary(&prs[..1]), "PR #7 merged");
    let grants = run(c.automation_grants("t1")).unwrap();
    let pairs: Vec<_> = grants
        .iter()
        .map(|g| format!("{}:{}", g.user_id, g.display_name))
        .collect();
    assert_eq!(pairs.join(","), "ana@example.com:Ana,eng-team:eng-team");
    run(c.grant_automation_access("t1", " bob@example.com ")).unwrap();
    run(c.revoke_automation_access("t1", "bob@example.com")).unwrap();
    assert!(matches!(
        err(run(c.grant_automation_access("t1", "a/b"))),
        E::InvalidIdentifier { .. }
    ));
}

#[test]
fn cloning_and_share_disabled_reasons_reflect_state_and_errors() {
    let copy = r#"{"id":"t2","name":"Standup (copy)","prompt":"p","rrule":"FREQ=DAILY;BYHOUR=9;BYMINUTE=0","agent_id":"a1","timezone":"UTC","state":"paused","next_run_at":null,"updated_at":1}"#;
    let t = RouteTransport::local();
    let path = format!("{TASKS}/t1/clone");
    let denied = r#"{"detail":"Only the owner"}"#;
    t.queue("POST", &path, [(201, copy), (403, denied)]);
    let c = connected(t);
    let mut orig = auto("t1", "Standup", St::Paused, None);
    orig.host_id = Some("h1".into());
    let cloned = run(c.clone_automation(&orig)).unwrap();
    let paused_msg = "Automation cloned. The copy is paused like the original.";
    assert_eq!(automation_clone_message(&cloned), paused_msg);
    let active = auto("c", "c", St::Active, Some(10));
    let active_msg = "Automation cloned. Pause or delete the original so they don't both run.";
    assert_eq!(automation_clone_message(&active), active_msg);
    let refused = err(run(c.clone_automation(&orig)));
    let fail = automation_clone_failure(&refused);
    assert!(fail.starts_with("Couldn\u{2019}t clone the automation: "));
    let down = E::Rejected {
        status: 503,
        message: "down".into(),
    };
    let generic = "Couldn\u{2019}t clone the automation";
    assert_eq!(automation_clone_failure(&down), generic);
    let r1 = automation_share_disabled_reason(false, false, true);
    let r2 = automation_share_disabled_reason(true, false, true);
    assert!(r1.is_some_and(|s| s.contains("Clone it")));
    assert!(r2.is_some_and(|s| s.contains("disabled")));
}

#[test]
fn server_pages_reads_features_sharing_policies_and_validates_types() {
    let info = r#"{"automations_enabled":true,"features":{"usage_page":true,"gadgets":true}}"#;
    let core = core_ok("/v1/info", info);
    let pages = run(core.server_pages()).unwrap();
    assert!(pages.automations && pages.usage && pages.gadgets && !pages.canvas);
    core.transport().ok("/v1/info", r#"{"features":7}"#);
    let bad = err(run(core.server_pages()));
    assert!(matches!(bad, E::MalformedResponse { detail } if detail.starts_with("/v1/info: ")));
    let rec_v = &fixture_json("sessions/recorded-v1-info.json")["response"];
    let rec = ServerPages::from_value(rec_v).unwrap();
    assert!(rec.inbox_items && rec.automation_inbox && rec.project_repository_creation);
    assert!(!rec.advisor);
    let full_raw = r#"{"single_user":false,"sharing_mode":"on","public_sharing_max_level":"edit","automations_enabled":true,"scheduled_task_session_modes":true,"scheduled_task_projects":true,"scheduled_task_workflow_id":true,"managed_sandboxes_enabled":true,"archive_worktree_cleanup":true,"session_mute":true,"project_mute":true,"session_nest_moves":true,"workflows":true,"workflow_sharing":true,"inbox_items_available":true,"proactive_agent_available":true,"sibling_sessions":true,"sibling_session_destinations":"current_host_or_new_sandbox","scheduled_task_subhour":true,"scheduled_task_subhour_new_sandbox":true,"scheduled_task_trigger_headers":true,"automation_trigger_poll_minutes":15,"session_message_max_chars":32000,"scheduled_task_mcp_services":true,"enabled_connections":["github","mcp"],"scheduled_task_source_sessions":true,"scheduled_task_sharing":true,"scheduled_task_shared_with_me":true,"scheduled_task_run_pull_requests":true,"scheduled_task_harness_settings":true,"scheduled_task_approval_skipping_modes":true,"session_create_permission_modes":true,"scheduled_task_clone":true,"scheduled_task_default_timezone":true,"features":{"usage_page":true,"canvas":true,"automations_v2":true,"session_orchestration":true,"floating_composer":true,"splittable_terminal_view_ui":true,"grid_sessions_display_ui":true,"project_kanban":true,"workflows":true,"gadgets":true}}"#;
    let full = ServerPages::from_value(&json_str(full_raw)).unwrap();
    assert!(
        full.automations_v2 && full.automation_triggers && full.workflows && full.workflow_sharing
    );
    assert!(
        full.advisor
            && full.floating_composer
            && full.splittable_terminal_view
            && full.session_grids
    );
    assert!(full.project_kanban && full.public_edit && full.session_mute && full.project_mute);
    assert!(full.session_nest_moves && full.automation_subhour && full.automation_mcp_services);
    assert!(
        full.automation_sharing
            && full.automation_clone
            && full.automation_trigger_poll_minutes == 15
    );
    assert_eq!(full.session_message_max_chars, 32_000);
    let dest = SiblingDestinations::CurrentHostOrNewSandbox;
    assert_eq!(full.sibling_destinations, dest);
    let single_raw = r#"{"single_user":true,"sharing_mode":"off","workflows":true,"workflow_sharing":true,"scheduled_task_mcp_services":true,"enabled_connections":[],"features":{"workflows":true,"gadgets":true},"gadget_shared_list":true,"gadget_shared_listing":false}"#;
    let single = ServerPages::from_value(&json_str(single_raw)).unwrap();
    assert!(
        !single.sharing
            && !single.sharing_disabled
            && !single.workflow_sharing
            && !single.automation_mcp_services
    );
    assert!(single.gadget_shared_list && single.gadget_shared_from_opened);
    let rest_raw = r#"{"sharing_mode":"restricted_read_only","public_sharing_enabled":false}"#;
    let restricted = ServerPages::from_value(&json_str(rest_raw)).unwrap();
    assert!(
        restricted.sharing_read_only && restricted.sharing_restricted && !restricted.public_sharing
    );
    let b1 = r#"{"sharing_mode":1}"#;
    let b2 = r#"{"features":{"usage_page":"yes"}}"#;
    let b3 = r#"{"public_sharing_enabled":"no"}"#;
    assert!(
        [b1, b2, b3]
            .iter()
            .all(|b| ServerPages::from_value(&json_str(b)).is_err())
    );
}
