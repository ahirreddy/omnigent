//! Skill discovery and composer command/mention/clear/message sends.

use futures::executor::block_on;
use serde_json::json;

use super::events::SendPayload;
use super::test_support::{
    Reply, RouteTransport, body_json, cache_row, connected, header, lines_after_connect, live,
    query_value, record,
};
use super::{ClientEvent, SessionError};

#[test]
fn skill_catalogs_query_session_or_host_and_surface_errors() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        "/v1/skills",
        vec![
            Reply::json(
                200,
                r#"{"skills":[{"name":"review","description":"Review diff"}],"warnings":["x"]}"#,
            ),
            Reply::json(
                200,
                r#"{"skills":[{"name":"triage","description":"Triage"}]}"#,
            ),
            Reply::json(409, r#"{"detail":"session host is not ready"}"#),
            Reply::json(200, r#"{"warnings":[]}"#),
        ],
    );
    let core = connected(transport);
    let session = block_on(core.session_skills("conv_a")).unwrap();
    assert_eq!(session.skills[0].name, "review");
    assert_eq!(session.warnings, ["x"]);
    assert_eq!(
        query_value(core.transport().taken().last().unwrap(), "session_id").as_deref(),
        Some("conv_a")
    );

    let host = block_on(core.host_skills("host_a", "claude-native", "/work/repo", Some("agent_1")))
        .unwrap();
    assert_eq!(host.skills[0].name, "triage");
    let req = core.transport().taken().pop().unwrap();
    assert_eq!(
        (
            query_value(&req, "host_id").as_deref(),
            query_value(&req, "harness").as_deref(),
            query_value(&req, "path").as_deref(),
            query_value(&req, "agent_id").as_deref()
        ),
        (
            Some("host_a"),
            Some("claude-native"),
            Some("/work/repo"),
            Some("agent_1")
        )
    );
    assert_eq!(
        block_on(core.session_skills("conv_a")),
        Err(SessionError::HttpStatus { status: 409 })
    );
    assert!(
        matches!(block_on(core.host_skills("host_a", "claude", "/work", None)), Err(SessionError::MalformedResponse { detail }) if detail.starts_with("/v1/skills: "))
    );
    assert!(matches!(
        block_on(core.session_skills("../x")),
        Err(SessionError::InvalidIdentifier { .. })
    ));
}

#[test]
fn commands_and_mentions_post_events_and_clear_draft() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        "/v1/sessions/conv_a/events",
        vec![
            Reply::json(200, r#"{"queued":true,"item_id":"item_9"}"#),
            Reply::json(200, r#"{"queued":false}"#),
            Reply::json(200, r#"{"queued":true}"#),
            Reply::json(200, r#"{"queued":true}"#),
        ],
    );
    let core = live(transport);
    let recorder = record(&core);
    let skill = SendPayload::Skill {
        name: "review".into(),
        arguments: "the diff".into(),
    };
    let sent = block_on(core.send_command("conv_a", "/review the diff", skill)).unwrap();
    assert_eq!(
        (sent.submission.item_id.as_deref(), sent.draft.as_str()),
        (Some("item_9"), "")
    );
    assert!(
        !block_on(core.send_command("conv_a", "/compact", SendPayload::Compact))
            .unwrap()
            .submission
            .queued
    );
    // Skill expects a turn immediately; compact does not.
    let expected: Vec<_> = recorder
        .take()
        .into_iter()
        .filter(|e| matches!(e, ClientEvent::TurnExpected { .. }))
        .collect();
    assert_eq!(
        expected,
        [ClientEvent::TurnExpected {
            session_id: "conv_a".into(),
            expectation: 1
        }]
    );

    core.update_composer("conv_a", "explain it").unwrap();
    let paths = ["src/lib.rs".to_owned()];
    assert_eq!(
        block_on(core.send_message_mentioning(
            "conv_a",
            "explain it",
            Some("claude-native"),
            &paths
        ))
        .unwrap()
        .draft,
        ""
    );
    block_on(core.send_message_mentioning("conv_a", "", None, &paths)).unwrap();
    assert!(matches!(
        block_on(core.send_message_mentioning("conv_a", " ", None, &[])),
        Err(SessionError::EmptyMessage)
    ));

    let writes = core.transport().writes();
    assert_eq!(
        body_json(&writes[0]),
        json!({"type": "slash_command", "data": {"kind": "skill", "name": "review", "arguments": "the diff"}})
    );
    assert_eq!(
        body_json(&writes[1]),
        json!({"type": "compact", "data": {}})
    );
    assert_eq!(
        (
            header(&writes[0], "x-omnigent-hold-when-host-offline"),
            header(&writes[1], "x-omnigent-hold-when-host-offline")
        ),
        (None, None)
    );
    assert_eq!(
        body_json(&writes[2])["data"]["content"][0]["text"],
        "[Attached: src/lib.rs]\n\nexplain it"
    );
}

#[test]
fn slash_options_and_clear_context_contracts() {
    let core = connected(RouteTransport::local());
    assert!(!block_on(core.slash_options()).unwrap().server_clears);
    core.transport().ok("/v1/info", r#"{"single_user":true,"accounts_enabled":false,"session_event_types":["message","clear"]}"#);
    assert!(block_on(core.slash_options()).unwrap().server_clears);

    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        "/v1/sessions/conv_a/events",
        vec![
            Reply::json(200, r#"{"queued":false}"#),
            Reply::json(200, r#"{"queued":false,"session_id":"conv_b"}"#),
            Reply::json(200, r#"{"queued":false,"session_id":"conv_a"}"#),
        ],
    );
    let core = live(transport);
    assert_eq!(block_on(core.clear_context("conv_a")), Ok(None));
    assert_eq!(
        core.transport().write_bodies()[0],
        json!({"type": "clear", "data": {}})
    );
    assert_eq!(
        block_on(core.clear_context("conv_a")),
        Ok(Some("conv_b".into()))
    );
    assert_eq!(block_on(core.clear_context("conv_a")), Ok(None));
}

#[test]
fn clear_context_enforces_read_only_and_maps_refusals() {
    let core = live(RouteTransport::local());
    cache_row(
        &core,
        r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":1}"#,
    );
    assert_eq!(
        block_on(core.clear_context("conv_a")),
        Err(SessionError::ReadOnly)
    );
    assert_eq!(lines_after_connect(&core), Vec::<String>::new());

    for (status, expected) in [
        (403, SessionError::ReadOnly),
        (
            404,
            SessionError::SessionNotFound {
                session_id: "conv_a".into(),
            },
        ),
    ] {
        let transport = RouteTransport::local();
        transport.respond(
            Some("POST"),
            "/v1/sessions/conv_a/events",
            None,
            Reply::json(status, "{}"),
        );
        let core = live(transport);
        cache_row(
            &core,
            r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":2}"#,
        );
        assert_eq!(block_on(core.clear_context("conv_a")), Err(expected));
    }
}

#[test]
fn message_headers_handle_offline_hold_and_background_titles() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "POST",
        "/v1/sessions/conv_a/events",
        vec![
            Reply::json(
                503,
                r#"{"error":{"code":"host_offline","message":"The host is offline."}}"#,
            ),
            Reply::json(503, r#"{"error":{"code":"host_offline","message":"x"}}"#),
            Reply::json(
                503,
                r#"{"error":{"code":"runner_unavailable","message":"x"}}"#,
            ),
            Reply::json(200, r#"{"queued":true}"#),
            Reply::json(200, r#"{"queued":true}"#),
        ],
    );
    let core = live(transport);
    assert_eq!(
        block_on(core.send_message("conv_a", "hello")).unwrap_err(),
        SessionError::HostOffline {
            message: "The host is offline.".to_owned()
        }
    );
    assert!(!core.is_send_blocked("conv_a").unwrap());
    assert_eq!(
        header(
            core.transport().writes().last().unwrap(),
            "x-omnigent-hold-when-host-offline"
        ),
        Some("on")
    );
    assert!(
        matches!(block_on(core.send_reply("conv_a", "hello")).unwrap_err(), SessionError::HostOffline { message } if message.contains("reply"))
    );
    assert!(matches!(
        block_on(core.send_message("conv_a", "hello")),
        Err(SessionError::DeliveryUncertain { .. })
    ));

    block_on(core.send_message("conv_a", "first")).unwrap();
    core.set_background_session_titles(false);
    block_on(core.send_message("conv_a", "second")).unwrap();
    let writes = core.transport().writes();
    assert_eq!(
        (
            header(&writes[3], "X-Omnigent-Background-Session-Titles"),
            header(&writes[4], "X-Omnigent-Background-Session-Titles")
        ),
        (None, Some("off"))
    );
}
