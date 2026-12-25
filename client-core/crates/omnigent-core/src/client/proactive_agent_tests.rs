//! Omni Advisor: settings, switches, admin prompt, Run now and summaries.

use serde_json::Value;

use super::super::SessionError;
use super::super::test_support::{RouteTransport, connected, core_ok, json_str, run};
use super::{AdvisorRunStarted, AdvisorRuns, AdvisorScope, parse_run_users};

#[test]
fn advisor_settings_prompt_and_runs() {
    let reply = r#"{"workspace_enabled":true,"user_enabled":false,"enabled":false,"can_manage_workspace":true,"agent_id":"a"}"#;
    let transport = RouteTransport::local();
    transport.queue_ok("GET", "/v1/proactive-agent/settings", [
        r#"{"workspace_enabled":false,"user_enabled":true,"enabled":false,"can_manage_workspace":false,"agent_id":"agent-advisor"}"#,
        "{}",
    ]);
    transport.ok("/v1/proactive-agent/settings/me", reply).ok(
        "/v1/proactive-agent/prompt",
        r#"{"prompt":"Be brief.","default_prompt":"Built in.","overridden":true}"#,
    );
    transport.queue(
        "PUT",
        "/v1/proactive-agent/settings/workspace",
        [(200, reply), (403, "{}")],
    );
    let core = connected(transport);
    let s = run(core.advisor_settings()).unwrap();
    assert!(!s.shows_on() && s.posted("agent-advisor") && !s.posted("other"));
    assert!(run(core.advisor_settings()).unwrap().shows_on());
    assert!(
        !run(core.set_advisor_enabled(AdvisorScope::Me, false))
            .unwrap()
            .user_enabled
    );
    run(core.set_advisor_enabled(AdvisorScope::Workspace, true)).unwrap();
    assert_eq!(
        run(core.set_advisor_enabled(AdvisorScope::Workspace, false)),
        Err(SessionError::Forbidden)
    );
    let p = run(core.advisor_prompt()).unwrap();
    assert!(p.prompt == "Be brief." && p.overridden);
    for prompt in [Some("Be brief."), Some("  \n")] {
        run(core.save_advisor_prompt(prompt)).unwrap();
    }
    let want = r#"[{"enabled":false},{"enabled":true},{"enabled":false},{"prompt":"Be brief."},{"prompt":null}]"#;
    assert_eq!(
        Value::Array(core.transport().write_bodies()),
        json_str(want)
    );

    let users = parse_run_users(" a@e.com,b@e.com\n a@e.com ,, ");
    assert_eq!(users, ["a@e.com", "b@e.com"]);
    let body = r#"{"started":[{"user_id":"a@e.com","task_id":"t1","run_id":"r1"}],"skipped":[{"user_id":"b@e.com","reason":"turned_off"}],"truncated":false}"#;
    let c = core_ok("/v1/proactive-agent/runs", body);
    let runs = run(c.run_advisor(&users)).unwrap();
    assert_eq!(
        runs.summary(),
        "Started 1 run. Skipped: b@e.com (turned off)."
    );
    assert_eq!(
        c.transport().last_body(),
        json_str(r#"{"users":["a@e.com","b@e.com"]}"#)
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
