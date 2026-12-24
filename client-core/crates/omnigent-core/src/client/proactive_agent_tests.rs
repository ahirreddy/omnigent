//! Omni Advisor: settings, switches, admin prompt, Run now and summaries.

use serde_json::Value;

use super::super::SessionError;
use super::super::test_support::{RouteTransport, connected, core_ok, json_str, run};
use super::{AdvisorRunSkipped, AdvisorRunStarted, AdvisorRuns, AdvisorScope, parse_run_users};

#[test]
fn advisor_settings_switches_and_prompt() {
    let reply = r#"{"workspace_enabled":true,"user_enabled":false,"enabled":false,"can_manage_workspace":true,"agent_id":"a"}"#;
    let transport = RouteTransport::local();
    let get_s = [
        r#"{"workspace_enabled":false,"user_enabled":true,"enabled":false,"can_manage_workspace":false,"agent_id":"agent-advisor"}"#,
        "{}",
    ];
    let err403 = r#"{"error":{"code":"forbidden","message":"Admin required"}}"#;
    let prompt_b = r#"{"prompt":"Be brief.","default_prompt":"Built in.","overridden":true}"#;
    transport.queue_ok("GET", "/v1/proactive-agent/settings", get_s);
    transport
        .ok("/v1/proactive-agent/settings/me", reply)
        .ok("/v1/proactive-agent/prompt", prompt_b);
    transport.queue(
        "PUT",
        "/v1/proactive-agent/settings/workspace",
        [(200, reply), (403, err403)],
    );
    let core = connected(transport);
    let settings = run(core.advisor_settings()).unwrap();
    assert!(!settings.shows_on() && settings.posted("agent-advisor") && !settings.posted("other"));
    let defaults = run(core.advisor_settings()).unwrap();
    assert!(defaults.enabled && defaults.shows_on() && defaults.can_manage_workspace);
    let set = |scope, on| run(core.set_advisor_enabled(scope, on));
    assert!(!set(AdvisorScope::Me, false).unwrap().user_enabled);
    set(AdvisorScope::Workspace, true).unwrap();
    assert_eq!(
        set(AdvisorScope::Workspace, false),
        Err(SessionError::Forbidden)
    );
    let prompt_state = run(core.advisor_prompt()).unwrap();
    assert!(
        prompt_state.prompt == "Be brief."
            && prompt_state.default_prompt == "Built in."
            && prompt_state.overridden
    );
    for prompt in [Some("Be brief."), Some("  \n"), None] {
        run(core.save_advisor_prompt(prompt)).unwrap();
    }
    let want = r#"[{"enabled":false},{"enabled":true},{"enabled":false},{"prompt":"Be brief."},{"prompt":null},{"prompt":null}]"#;
    assert_eq!(
        Value::Array(core.transport().write_bodies()),
        json_str(want)
    );
}

#[test]
fn advisor_run_parses_users_posts_and_formats_summaries() {
    let parsed = parse_run_users(" a@e.com,b@e.com\n a@e.com ,, ");
    assert!(parsed == ["a@e.com", "b@e.com"] && parse_run_users("*") == ["*"]);
    let body = r#"{"started":[{"user_id":"a@e.com","task_id":"t1","run_id":"r1"}],"skipped":[{"user_id":"b@e.com","reason":"turned_off"},{"user_id":"c@e.com","reason":"brand_new"}],"truncated":false}"#;
    let c = core_ok("/v1/proactive-agent/runs", body);
    let users = parse_run_users("a@e.com b@e.com, c@e.com");
    let runs = run(c.run_advisor(&users)).unwrap();
    let r0 = &runs.started[0];
    assert!(runs.started.len() == 1 && r0.user_id == "a@e.com" && r0.task_id == "t1");
    assert_eq!(r0.run_id.as_deref(), Some("r1"));
    let want_sum = "Started 1 run. Skipped: b@e.com (turned off), c@e.com (brand_new).";
    assert_eq!(runs.summary(), want_sum);
    let want_b = json_str(r#"{"users":["a@e.com","b@e.com","c@e.com"]}"#);
    assert_eq!(c.transport().last_body(), want_b);
    let skip = AdvisorRunSkipped {
        user_id: "a@e.com".into(),
        reason: "no_task".into(),
    };
    let none = AdvisorRuns {
        started: Vec::new(),
        skipped: vec![skip],
        truncated: false,
    };
    assert_eq!(
        none.summary(),
        "Started 0 runs. Skipped: a@e.com (no task yet)."
    );
    let one = AdvisorRunStarted {
        user_id: "a".into(),
        task_id: "t".into(),
        run_id: None,
    };
    let capped = AdvisorRuns {
        started: vec![one; 2],
        skipped: Vec::new(),
        truncated: true,
    };
    assert_eq!(
        capped.summary(),
        "Started 2 runs, the most one request starts."
    );
}
