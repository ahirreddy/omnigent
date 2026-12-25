//! Omni Advisor: settings, switches, admin prompt, Run now and summaries.

use super::{AdvisorRunStarted, AdvisorRuns, AdvisorScope, parse_run_users};
use crate::client::test_support::prelude::*;

#[test]
fn advisor_settings_prompt_and_runs() {
    let reply = r#"{"workspace_enabled":true,"user_enabled":false,"enabled":false,"can_manage_workspace":true,"agent_id":"a"}"#;
    let t = RouteTransport::local();
    t.queue_ok("GET", "/v1/proactive-agent/settings", [
        r#"{"workspace_enabled":false,"user_enabled":true,"enabled":false,"can_manage_workspace":false,"agent_id":"agent-advisor"}"#,
        "{}",
    ]).ok("/v1/proactive-agent/settings/me", reply)
      .ok("/v1/proactive-agent/prompt", r#"{"prompt":"Be brief.","default_prompt":"Built in.","overridden":true}"#)
      .queue("PUT", "/v1/proactive-agent/settings/workspace", [(200, reply), (403, "{}")]);
    let core = connected(t);
    let (s, s2) = (
        run(core.advisor_settings()).unwrap(),
        run(core.advisor_settings()).unwrap(),
    );
    let me = run(core.set_advisor_enabled(AdvisorScope::Me, false)).unwrap();
    run(core.set_advisor_enabled(AdvisorScope::Workspace, true)).unwrap();
    let forb = run(core.set_advisor_enabled(AdvisorScope::Workspace, false));
    let p = run(core.advisor_prompt()).unwrap();
    for prompt in [Some("Be brief."), Some("  \n")] {
        run(core.save_advisor_prompt(prompt)).unwrap();
    }
    let users = parse_run_users(" a@e.com,b@e.com\n a@e.com ,, ");
    let c = core_ok(
        "/v1/proactive-agent/runs",
        r#"{"started":[{"user_id":"a@e.com","task_id":"t1","run_id":"r1"}],"skipped":[{"user_id":"b@e.com","reason":"turned_off"}],"truncated":false}"#,
    );
    let runs = run(c.run_advisor(&users)).unwrap();
    let capped = AdvisorRuns {
        started: vec![
            AdvisorRunStarted {
                user_id: "a".into(),
                task_id: "t".into(),
                run_id: None
            };
            2
        ],
        skipped: Vec::new(),
        truncated: true,
    };
    asserts! { !s.shows_on() && s.posted("agent-advisor") && !s.posted("other"); s2.shows_on(); !me.user_enabled; p.prompt == "Be brief." && p.overridden; }
    eqs! {
        (forb, users) => (Err(SessionError::Forbidden), vec!["a@e.com".into(), "b@e.com".into()]);
        Value::Array(core.transport().write_bodies()) => json!([{"enabled":false},{"enabled":true},{"enabled":false},{"prompt":"Be brief."},{"prompt":null}]);
        (runs.summary().as_str(), capped.summary().as_str()) => ("Started 1 run. Skipped: b@e.com (turned off).", "Started 2 runs, the most one request starts.");
        c.transport().last_body() => json!({"users": ["a@e.com", "b@e.com"]});
    }
}
