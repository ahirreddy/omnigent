//! Side chats, plan mode and the session goal (web `createSideChat`, `setCodexPlanMode`,
//! `codexGoalApi`).

use std::collections::BTreeMap;

use futures::executor::block_on;
use serde_json::{Value, json};

use super::*;
use crate::client::ClientEvent;
use crate::client::test_support::{
    Reply, RouteTransport, body_json, connected, header, lines_after_connect, live, path_of, record,
};

const SESSION: &str = "/v1/sessions/conv_a";
const PARENT_EVENTS: &str = "/v1/sessions/conv_a/events";

fn session(fields: &Value) -> String {
    let mut row = json!({"id": "conv_a", "status": "idle", "created_at": 1,
        "permission_level": 4, "harness": "claude-native"});
    if let (Some(row), Some(fields)) = (row.as_object_mut(), fields.as_object()) {
        row.extend(fields.clone());
    }
    row.to_string()
}

fn side_chat_transport(source: &Value) -> RouteTransport {
    let transport = RouteTransport::local();
    let side = r#"{"id":"conv_side","status":"idle","created_at":2,"permission_level":4,"runner_id":"run_1","labels":{"omnigent.side_chat":"1"}}"#;
    transport
        .respond(
            Some("GET"),
            SESSION,
            None,
            Reply::json(200, session(source)),
        )
        .respond(
            Some("POST"),
            "/v1/sessions/conv_a/fork",
            None,
            Reply::json(200, side),
        )
        .respond(
            Some("PATCH"),
            "/v1/sessions/conv_side",
            None,
            Reply::json(200, side),
        )
        .respond(
            Some("POST"),
            "/v1/sessions/conv_side/events",
            None,
            Reply::json(202, r#"{"queued":true,"item_id":"item_1"}"#),
        );
    transport
}

#[test]
fn side_chat_discovery_dedups_routes_and_handles_errors() {
    let transport = RouteTransport::local();
    let path = "/v1/sessions/conv_a/side_chats";
    transport.enqueue(
        "GET",
        path,
        vec![
            Reply::json(
                200,
                r#"{"data":[{"id":"side_2"},{"id":"side_2"},{"id":"side_3"}]}"#,
            ),
            Reply::json(404, "{}"),
            Reply::json(403, "{}"),
            Reply::json(200, r#"{"data":[{"id":"side_4"},{}]}"#),
        ],
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.list_side_chats("conv_a")).unwrap(),
        ["side_2", "side_3"]
    );
    assert_eq!(lock(&core.state).routing.parent("side_2"), Some("conv_a"));
    assert_eq!(
        block_on(core.list_side_chats("conv_a")).unwrap(),
        Vec::<String>::new()
    );
    assert_eq!(
        block_on(core.list_side_chats("conv_a")),
        Err(SessionError::Forbidden)
    );
    assert!(block_on(core.list_side_chats("conv_a")).is_err());
    assert!(!lock(&core.state).side_chats.contains("side_4"));
    assert!(
        core.transport()
            .taken()
            .iter()
            .filter(|r| path_of(r) == path)
            .all(|r| r.url.ends_with("?limit=20"))
    );
}

#[test]
fn side_chat_creation_forks_binds_runner_and_forwards_config() {
    let source = json!({"runner_id": "run_1", "runner_online": true, "host_id": "host_1"});
    let core = connected(side_chat_transport(&source));
    assert_eq!(
        block_on(core.create_side_chat("conv_a", "  \n", &SideChatConfig::default())),
        Err(SessionError::EmptyMessage)
    );
    assert_eq!(core.transport().writes(), []);

    let cfg = SideChatConfig {
        model_override: Some("gpt-5".into()),
        reasoning_effort: Some("high".into()),
    };
    let StartedSideChat::Created(created) =
        block_on(core.start_side_chat("conv_a", Some("claude-native"), "Why?", &cfg)).unwrap()
    else {
        panic!("expected server fork");
    };
    assert_eq!(created.session_id, "conv_side");
    let FirstMessage::Sent(sent) = created.first_message else {
        panic!("first message not sent")
    };
    assert_eq!(sent.submission.item_id.as_deref(), Some("item_1"));
    let writes = core.transport().writes();
    assert_eq!(
        writes.iter().map(path_of).collect::<Vec<_>>(),
        [
            "/v1/sessions/conv_a/fork",
            "/v1/sessions/conv_side",
            "/v1/sessions/conv_side/events"
        ]
    );
    assert_eq!(
        body_json(&writes[0]),
        json!({"title": "Side chat", "side_chat": true, "model_override": "gpt-5", "reasoning_effort": "high"})
    );
    assert_eq!(body_json(&writes[1]), json!({"runner_id": "run_1"}));
    assert_eq!(body_json(&writes[2])["data"]["content"][0]["text"], "Why?");
}

#[test]
fn side_chat_binding_row_gates_first_message_and_relaunch() {
    let row = |runner_id: &Value, online: bool| {
        Reply::json(
            200,
            json!({"id": "conv_side", "status": "idle", "created_at": 2,
            "permission_level": 4, "runner_id": runner_id, "runner_online": online})
            .to_string(),
        )
    };
    let transport = side_chat_transport(&json!({"runner_id": "run_1", "runner_online": true}));
    transport.respond(
        Some("POST"),
        "/v1/sessions/conv_a/fork",
        None,
        row(&Value::Null, false),
    );
    let core = connected(transport);
    core.transport().enqueue(
        "PATCH",
        "/v1/sessions/conv_side",
        vec![
            row(&json!("run_1"), true),
            row(&Value::Null, false),
            Reply::json(200, r#"{"id":7}"#),
        ],
    );
    let cfg = SideChatConfig::default();
    assert!(matches!(
        block_on(core.create_side_chat("conv_a", "Why?", &cfg))
            .unwrap()
            .first_message,
        FirstMessage::Sent(_)
    ));
    assert_eq!(
        lines_after_connect(&core),
        [
            "GET /v1/sessions/conv_a",
            "POST /v1/sessions/conv_a/fork",
            "PATCH /v1/sessions/conv_side",
            "POST /v1/sessions/conv_side/events"
        ]
    );
    let before = core.transport().writes().len();
    let unbound = block_on(core.create_side_chat("conv_a", "Why?", &cfg)).unwrap();
    assert!(matches!(
        unbound.first_message,
        FirstMessage::Failed(SessionError::ExecutionUnavailable { .. })
    ));
    assert_eq!(core.transport().writes().len(), before + 2);
    assert!(matches!(
        block_on(core.create_side_chat("conv_a", "Why?", &cfg)),
        Err(SessionError::DeliveryUncertain { detail }) if detail.contains("acknowledgement")
    ));

    // Runnerless source skips PATCH; stopped runner on resumable host triggers `retry_session`.
    let core = connected(side_chat_transport(&json!({"runner_online": true})));
    block_on(core.create_side_chat("conv_a", "Why?", &cfg)).unwrap();
    assert!(
        !core
            .transport()
            .writes()
            .iter()
            .any(|r| r.method == "PATCH")
    );

    let offline = json!({"runner_id": "run_1", "runner_online": false, "host_id": "host_1", "host_online": false, "host_resumable": true});
    let core = connected(side_chat_transport(&offline));
    core.transport().respond(
        Some("POST"),
        PARENT_EVENTS,
        None,
        Reply::json(200, r#"{"recovered":true}"#),
    );
    assert!(matches!(
        block_on(core.create_side_chat("conv_a", "Why?", &cfg)),
        Err(SessionError::ExecutionUnavailable { .. })
    ));
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"type": "retry_session", "data": {}})]
    );
}

#[test]
fn codex_side_chat_sends_to_parent_and_maps_refusals() {
    let cfg = SideChatConfig::default();
    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        PARENT_EVENTS,
        vec![
            Reply::json(200, "not json"),
            Reply::json(202, r#"{"queued":true}"#),
            Reply::json(
                400,
                r#"{"error":{"code":"invalid_input","message":"Host is too old."}}"#,
            ),
            Reply::json(200, r#"{"queued":false,"denied":true,"reason":"No."}"#),
        ],
    );
    let core = live(transport);
    core.update_composer("conv_a", "A draft").unwrap();
    assert!(matches!(
        block_on(core.send_message("conv_a", "Hi")),
        Err(SessionError::DeliveryUncertain { .. })
    ));
    assert_eq!(core.is_send_blocked("conv_a"), Ok(true));

    assert_eq!(
        block_on(core.start_side_chat("conv_a", Some("codex-native"), "Why?", &cfg)),
        Ok(StartedSideChat::AwaitingFork)
    );
    let writes = core.transport().writes();
    assert_eq!(
        body_json(&writes[1]),
        json!({"type": "message", "data": {"role": "user", "content": [{"type": "input_text", "text": "/side Why?"}]}})
    );
    assert_eq!(
        header(&writes[1], "x-omnigent-hold-when-host-offline"),
        Some("on")
    );
    assert_eq!(core.composer_text("conv_a").unwrap(), "A draft");

    assert!(matches!(
        block_on(core.start_side_chat("conv_a", Some("codex-native"), "Why?", &cfg)),
        Err(SessionError::Rejected { message, .. }) if message.contains("too old")
    ));
    assert_eq!(
        block_on(core.start_side_chat("conv_a", Some("codex-native"), "Why?", &cfg)),
        Err(SessionError::MessageDenied {
            reason: Some("No.".into())
        })
    );
    let non_live = connected(RouteTransport::local());
    assert_eq!(
        block_on(non_live.start_side_chat("conv_a", Some("codex-native"), "Why?", &cfg)),
        Err(SessionError::StreamNotReady)
    );
    assert_eq!(lines_after_connect(&non_live), Vec::<String>::new());
}

#[test]
fn side_chat_policies_labels_and_reply_quotes() {
    assert_eq!(
        side_chat_start(Some("codex-native"), Some("why?")),
        SideChatStart {
            draft: "> why?\n\n".into(),
            delivery: SideChatDelivery::SendToParent {
                prefix: SIDE_CHAT_COMMAND_PREFIX.into()
            }
        }
    );
    assert_eq!(
        side_chat_start(Some("claude-native"), None).delivery,
        SideChatDelivery::ForkThenSend
    );
    assert_eq!(reply_quote("", "one\r\ntwo\n"), "> one\n> two\n\n");
    assert_eq!(reply_quote("Look:", "x"), "Look:\n\n> x\n\n");
    assert_eq!(reply_quote("keep", "  \n "), "keep");

    assert!(message_forks_side_chat(
        Some("codex-native"),
        "  \n/side   why?\n"
    ));
    assert!(!message_forks_side_chat(
        Some("codex-native"),
        "/sidebar why?"
    ));
    assert!(!message_forks_side_chat(
        Some("claude-native"),
        "/side why?"
    ));

    assert!(offers_side_chat(Some("claude-native"), Some(true), Some(1)));
    assert!(!offers_side_chat(
        Some("claude-native"),
        Some(false),
        Some(4)
    ));
    assert!(offers_side_chat(Some("claude-native"), None, Some(4)));
    assert!(!offers_side_chat(Some("claude-native"), None, Some(3)));
    assert!(!offers_side_chat(None, Some(true), Some(4)));

    let labels = |pairs: &[(&str, &str)]| -> BTreeMap<String, String> {
        pairs
            .iter()
            .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
            .collect()
    };
    let forked = labels(&[
        (SIDE_CHAT_LABEL, "1"),
        ("omnigent.fork.source_id", "conv_b"),
    ]);
    assert_eq!(side_chat_source_id(&forked), Some("conv_b"));
    assert_eq!(
        side_chat_source_id(&labels(&[("omnigent.fork.source_id", "conv_b")])),
        None
    );
    assert_eq!(
        side_chat_inherited_before(Some(&forked), Some("claude-native"), 7),
        Some(7)
    );
    assert_eq!(
        side_chat_inherited_before(Some(&forked), Some("codex-native"), 7),
        None
    );

    let check = |pairs: &[(&str, &str)]| {
        let map: BTreeMap<&str, &str> = pairs.iter().copied().collect();
        is_side_chat(|k| map.get(k).copied())
    };
    assert!(check(&[
        ("omnigent.wrapper", "codex-native-ui-subagent"),
        ("omnigent.codex_native.agent_nickname", "Side chat")
    ]));
    assert!(!check(&[(
        "omnigent.codex_native.agent_nickname",
        "Euclid"
    )]));
}

#[test]
fn session_row_updates_skip_unreadable_rows_and_hide_side_chats() {
    let core = connected(RouteTransport::local());
    let row = |id: &str, status: &str, labels: Value| json!({"id": id, "agent_id": "agent", "status": status, "created_at": 1, "updated_at": 2, "title": id, "labels": labels});
    let recorder = record(&core);
    let err = core
        .apply_session_rows(vec![
            row("conv_first", "idle", Value::Null),
            row("conv_future", "from-the-future", Value::Null),
            row(
                "conv_side",
                "idle",
                json!({SIDE_CHAT_LABEL: "1", SIDE_CHAT_SOURCE_LABEL: "conv_a"}),
            ),
            row(
                "conv_fork",
                "running",
                json!({"omnigent.fork.source_id": "conv_a"}),
            ),
        ])
        .unwrap_err();
    assert!(
        matches!(&err, SessionError::MalformedResponse { detail } if detail.contains("unknown session status"))
    );
    core.apply_session_rows(vec![row("conv_side", "idle", Value::Null)])
        .unwrap();
    let listed: Vec<_> = recorder
        .take()
        .into_iter()
        .filter_map(|e| match e {
            ClientEvent::SessionsChanged { sessions } => Some(sessions),
            _ => None,
        })
        .flatten()
        .map(|s| s.id)
        .collect();
    assert_eq!(listed, ["conv_first", "conv_fork"]);
    assert!(core.apply_session_rows(vec![json!({"id": 7})]).is_err());
    assert_eq!(recorder.take(), []);
}

#[test]
fn plan_mode_and_quick_answer_dismissal() {
    assert_eq!(
        codex_plan_mode(Some("codex-native-ui"), Some("Plan")),
        Some(true)
    );
    assert_eq!(codex_plan_mode(Some("codex-native-ui"), None), Some(false));
    assert_eq!(
        codex_plan_mode(Some("claude-native-ui"), Some("plan")),
        None
    );

    let transport = RouteTransport::local();
    let labels = json!({"labels": {"omnigent.codex_native.collaboration_mode": "plan"}});
    transport
        .enqueue(
            "PATCH",
            SESSION,
            vec![
                Reply::json(200, session(&labels)),
                Reply::json(200, r#"{"id":5}"#),
            ],
        )
        .ok(PARENT_EVENTS, r#"{"queued":true}"#);
    let core = connected(transport);
    assert_eq!(block_on(core.set_plan_mode("conv_a", true)), Ok(true));
    assert!(
        matches!(block_on(core.set_plan_mode("conv_a", true)), Err(SessionError::DeliveryUncertain { detail }) if detail.contains("acknowledgement"))
    );
    assert_eq!(block_on(core.dismiss_quick_answer("conv_a")), Ok(()));
    assert!(matches!(
        block_on(core.dismiss_quick_answer("a/b")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
    let bodies = core.transport().write_bodies();
    assert_eq!(bodies[0], json!({"collaboration_mode": "plan"}));
    assert_eq!(
        bodies[2],
        json!({"type": "external_btw_dismiss", "data": {}})
    );
}

#[test]
fn goal_control_and_refresh_availability() {
    assert_eq!(
        goal_control(None, Some("codex-native"), None, None),
        Some(GoalControl::Managed)
    );
    assert_eq!(
        goal_control(
            Some("claude-code-native-ui"),
            Some("claude-native"),
            None,
            None
        ),
        Some(GoalControl::Command {
            backend: "Claude".into()
        })
    );
    assert_eq!(
        goal_control(None, Some("pi-native"), Some("polly"), None),
        None
    );
    assert_eq!(
        goal_control(
            Some("codex-native-ui-subagent"),
            Some("codex-native"),
            None,
            Some("p")
        ),
        None
    );
    assert_eq!(
        (goal_command(" ship it "), goal_command("  ")),
        (Some("/goal ship it".into()), None)
    );

    for (strict, body, confirmed) in [
        (true, r#"{"goal":null}"#, true),
        (false, r#"{"goal":null}"#, false),
        (true, r#"{"available":false,"goal":null}"#, false),
        (false, r#"{"available":true,"goal":null}"#, true),
        (true, "{}", false),
    ] {
        let transport = RouteTransport::local();
        transport.ok("/v1/sessions/conv_a/codex_goal", body);
        let core = connected(transport);
        assert_eq!(
            block_on(core.refresh_session_goal("conv_a", strict)).is_ok(),
            confirmed,
            "{strict} {body}"
        );
        assert_eq!(
            header(
                core.transport().taken().last().unwrap(),
                "X-Omnigent-Codex-Goal-Read"
            ),
            strict.then_some("strict")
        );
    }
}

#[test]
fn goal_lifecycle_and_malformed_replies() {
    let path = "/v1/sessions/conv_a/codex_goal";
    let goal = r#"{"goal":{"thread_id":"t","objective":"Ship it","status":"active","token_budget":40000,"tokens_used":1200,"time_used_seconds":180}}"#;
    let bad =
        r#"{"goal":{"thread_id":"t","objective":"x","status":"active","token_budget":"many"}}"#;
    let transport = RouteTransport::local();
    transport
        .enqueue(
            "GET",
            path,
            vec![
                Reply::json(200, goal),
                Reply::json(200, r#"{"goal":null}"#),
                Reply::json(200, bad),
            ],
        )
        .enqueue(
            "PUT",
            path,
            vec![Reply::json(200, goal), Reply::json(200, bad)],
        )
        .respond(
            Some("PATCH"),
            "/v1/sessions/conv_a/codex_goal/status",
            None,
            Reply::json(200, goal.replace("active", "paused")),
        )
        .enqueue(
            "DELETE",
            path,
            vec![
                Reply::json(200, r#"{"cleared":true}"#),
                Reply::json(200, "{}"),
            ],
        );
    let core = connected(transport);

    let read = block_on(core.session_goal("conv_a")).unwrap().unwrap();
    assert_eq!(
        read,
        SessionGoal {
            objective: "Ship it".into(),
            status: "active".into(),
            token_budget: Some(40_000),
            tokens_used: 1_200,
            time_used_seconds: 180
        }
    );
    assert!(read.can_pause() && !read.can_resume());
    assert_eq!(block_on(core.session_goal("conv_a")), Ok(None));
    assert!(
        matches!(block_on(core.session_goal("conv_a")), Err(SessionError::MalformedResponse { detail }) if detail.contains("codex_goal"))
    );

    assert_eq!(
        block_on(core.set_session_goal("conv_a", "  ", None, None)),
        Err(SessionError::EmptyMessage)
    );
    block_on(core.set_session_goal("conv_a", " Ship it ", None, Some(true))).unwrap();
    assert!(
        matches!(block_on(core.set_session_goal("conv_a", "x", None, None)), Err(SessionError::DeliveryUncertain { detail }) if detail.contains("acknowledgement"))
    );
    assert!(
        block_on(core.set_session_goal_active("conv_a", false))
            .unwrap()
            .unwrap()
            .can_resume()
    );
    assert_eq!(block_on(core.clear_session_goal("conv_a")), Ok(true));
    assert!(
        matches!(block_on(core.clear_session_goal("conv_a")), Err(SessionError::DeliveryUncertain { detail }) if detail.contains("`cleared`"))
    );
    let writes = core.transport().writes();
    assert_eq!(
        body_json(&writes[0]),
        json!({"objective": "Ship it", "token_budget": null, "status": "active"})
    );
    assert_eq!(body_json(&writes[2]), json!({"status": "paused"}));
    assert_eq!(writes[3].method, "DELETE");
}
