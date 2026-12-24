//! Omni Advisor: settings, switches, admin prompt, Run now and summaries.

use futures::executor::block_on;
use serde_json::json;

use super::super::SessionError;
use super::super::test_support::{Reply, RouteTransport, connected};
use super::{
    AdvisorPrompt, AdvisorRunSkipped, AdvisorRunStarted, AdvisorRuns, AdvisorScope, parse_run_users,
};

const SETTINGS: &str = "/v1/proactive-agent/settings";

#[test]
fn advisor_settings_switches_and_prompt() {
    let core = connected(RouteTransport::local());
    core.transport().enqueue(
        "GET",
        SETTINGS,
        vec![
            Reply::json(200, r#"{"workspace_enabled":false,"user_enabled":true,"enabled":false,"can_manage_workspace":false,"agent_id":"agent-advisor"}"#),
            Reply::json(200, "{}"),
        ],
    );
    let settings = block_on(core.advisor_settings()).unwrap();
    assert!(!settings.shows_on() && settings.posted("agent-advisor") && !settings.posted("other"));
    let defaults = block_on(core.advisor_settings()).unwrap();
    assert!(defaults.enabled && defaults.shows_on() && defaults.can_manage_workspace);

    let reply = r#"{"workspace_enabled":true,"user_enabled":false,"enabled":false,"can_manage_workspace":true,"agent_id":"a"}"#;
    core.transport()
        .ok("/v1/proactive-agent/settings/me", reply);
    core.transport().enqueue(
        "PUT",
        "/v1/proactive-agent/settings/workspace",
        vec![
            Reply::json(200, reply),
            Reply::json(
                403,
                r#"{"error":{"code":"forbidden","message":"Admin required"}}"#,
            ),
        ],
    );
    core.transport().ok(
        "/v1/proactive-agent/prompt",
        r#"{"prompt":"Be brief.","default_prompt":"Built in.","overridden":true}"#,
    );
    assert!(
        !block_on(core.set_advisor_enabled(AdvisorScope::Me, false))
            .unwrap()
            .user_enabled
    );
    block_on(core.set_advisor_enabled(AdvisorScope::Workspace, true)).unwrap();
    assert_eq!(
        block_on(core.set_advisor_enabled(AdvisorScope::Workspace, false)),
        Err(SessionError::Forbidden)
    );

    assert_eq!(
        block_on(core.advisor_prompt()).unwrap(),
        AdvisorPrompt {
            prompt: "Be brief.".into(),
            default_prompt: "Built in.".into(),
            overridden: true
        }
    );
    block_on(core.save_advisor_prompt(Some("Be brief."))).unwrap();
    block_on(core.save_advisor_prompt(Some("  \n"))).unwrap();
    block_on(core.save_advisor_prompt(None)).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"enabled": false}),
            json!({"enabled": true}),
            json!({"enabled": false}),
            json!({"prompt": "Be brief."}),
            json!({"prompt": null}),
            json!({"prompt": null}),
        ]
    );
}

#[test]
fn advisor_run_parses_users_posts_and_formats_summaries() {
    assert_eq!(
        parse_run_users(" a@e.com,b@e.com\n a@e.com ,, "),
        ["a@e.com", "b@e.com"]
    );
    assert_eq!(parse_run_users("*"), ["*"]);

    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/proactive-agent/runs",
        r#"{"started":[{"user_id":"a@e.com","task_id":"t1","run_id":"r1"}],
            "skipped":[{"user_id":"b@e.com","reason":"turned_off"},{"user_id":"c@e.com","reason":"brand_new"}],
            "truncated":false}"#,
    );
    let runs = block_on(core.run_advisor(&parse_run_users("a@e.com b@e.com, c@e.com"))).unwrap();
    assert_eq!(
        runs.started,
        [AdvisorRunStarted {
            user_id: "a@e.com".into(),
            task_id: "t1".into(),
            run_id: Some("r1".into())
        }]
    );
    assert_eq!(
        runs.summary(),
        "Started 1 run. Skipped: b@e.com (turned off), c@e.com (brand_new)."
    );
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"users": ["a@e.com", "b@e.com", "c@e.com"]})]
    );

    let none = AdvisorRuns {
        started: Vec::new(),
        skipped: vec![AdvisorRunSkipped {
            user_id: "a@e.com".into(),
            reason: "no_task".into(),
        }],
        truncated: false,
    };
    assert_eq!(
        none.summary(),
        "Started 0 runs. Skipped: a@e.com (no task yet)."
    );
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
    assert_eq!(
        capped.summary(),
        "Started 2 runs, the most one request starts."
    );
}
