//! Project settings: stored defaults, selective config merges, icons/mute, and sort mode.

use futures::executor::block_on;
use serde_json::{Value, json};

use super::super::SessionError;
use super::super::test_support::{Reply, RouteTransport, connected};
use super::{ProjectSettings, ProjectSortMode, SANDBOX_HOST_CHOICE};
use crate::client::projects::ProjectSummary;

fn project(id: Option<&str>, name: &str) -> ProjectSummary {
    ProjectSummary {
        id: id.map(str::to_owned),
        name: name.to_owned(),
        icon: None,
        muted: false,
    }
}

fn stored(transport: &RouteTransport, config: &Value) {
    transport.respond(
        Some("GET"),
        "/v1/projects/p1",
        None,
        Reply::json(
            200,
            json!({"id": "p1", "name": "Alpha", "config": config}).to_string(),
        ),
    );
    transport.respond(
        Some("PATCH"),
        "/v1/projects/p1",
        None,
        Reply::json(200, r#"{"id":"p1","name":"Alpha","config":{}}"#),
    );
}

#[test]
fn reads_stored_defaults_handles_legacy_and_rejects_malformed() {
    let transport = RouteTransport::local();
    stored(
        &transport,
        &json!({"host_id": "h1", "workspace": "/repo", "use_worktree": true,
        "base_branch": "main", "agent_id": "a1", "model": "opus", "effort": 3, "icon": "🔥"}),
    );
    assert_eq!(
        block_on(connected(transport).project_settings(&project(Some("p1"), "Alpha"))).unwrap(),
        ProjectSettings {
            host_id: Some("h1".into()),
            workspace: Some("/repo".into()),
            use_worktree: Some(true),
            base_branch: Some("main".into()),
            agent_id: Some("a1".into()),
            model: Some("opus".into()),
            effort: None,
        }
    );
    assert_eq!(
        block_on(connected(RouteTransport::local()).project_settings(&project(None, "Legacy"))),
        Ok(ProjectSettings::default())
    );
    let bad = RouteTransport::local();
    bad.ok(
        "/v1/projects/p1",
        r#"{"id":"p1","config":{"use_worktree":"yes"}}"#,
    );
    assert!(
        matches!(block_on(connected(bad).project_settings(&project(Some("p1"), "Alpha"))), Err(SessionError::MalformedResponse { detail }) if detail.contains("/v1/projects/p1"))
    );
}

#[test]
fn saving_merges_only_form_keys_and_handles_host_overrides() {
    let transport = RouteTransport::local();
    stored(
        &transport,
        &json!({"icon": "🔥", "future_key": 1, "model": "old", "base_branch": "dev"}),
    );
    let core = connected(transport);
    let settings = ProjectSettings {
        host_id: Some("h1".into()),
        workspace: Some(" /repo ".into()),
        use_worktree: Some(false),
        base_branch: Some("main".into()),
        agent_id: Some("a1".into()),
        model: None,
        effort: Some("high".into()),
    };
    block_on(core.save_project_settings(&project(Some("p1"), "Alpha"), &settings, false)).unwrap();
    // Matching global worktree default is omitted and base_branch is dropped without a worktree.
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"config": {"icon": "🔥", "future_key": 1, "host_id": "h1", "workspace": "/repo", "agent_id": "a1", "effort": "high"}})
        ]
    );
    let config = serde_json::Map::new();
    let sandbox = ProjectSettings {
        host_id: Some(SANDBOX_HOST_CHOICE.into()),
        workspace: Some("/repo".into()),
        use_worktree: Some(true),
        base_branch: Some(" ".into()),
        ..ProjectSettings::default()
    };
    assert_eq!(
        sandbox.merged_into(&config, false),
        json!({"host_id": SANDBOX_HOST_CHOICE, "use_worktree": true})
    );
    let no_host = ProjectSettings {
        workspace: Some("/repo".into()),
        use_worktree: Some(false),
        ..ProjectSettings::default()
    };
    assert_eq!(
        no_host.merged_into(&config, true),
        json!({"use_worktree": false})
    );
}

#[test]
fn icon_and_mute_preserve_other_keys_and_promote_legacy_projects() {
    let transport = RouteTransport::local();
    transport.respond(
        Some("GET"),
        "/v1/sessions",
        None,
        Reply::json(200, r#"{"data":[],"has_more":false}"#),
    );
    transport.respond(
        Some("POST"),
        "/v1/projects",
        None,
        Reply::json(201, r#"{"id":"p1","name":"Legacy"}"#),
    );
    transport.respond(
        Some("PATCH"),
        "/v1/projects/p1",
        None,
        Reply::json(200, r#"{"id":"p1","name":"Legacy","config":{"icon":"⭐"}}"#),
    );
    let core = connected(transport);
    let saved = block_on(core.set_project_icon(&project(None, "Legacy"), Some("⭐"))).unwrap();
    assert_eq!(
        (saved.id.as_deref(), saved.icon.as_deref()),
        (Some("p1"), Some("⭐"))
    );
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"name": "Legacy"}), json!({"config": {"icon": "⭐"}})]
    );

    let transport = RouteTransport::local();
    stored(&transport, &json!({"icon": "🔥", "agent_id": "a1"}));
    let core = connected(transport);
    block_on(core.set_project_icon(&project(Some("p1"), "Alpha"), None)).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"config": {"agent_id": "a1"}})]
    );

    for muted in [true, false] {
        let transport = RouteTransport::local();
        stored(
            &transport,
            &json!({"muted": !muted, "icon": "A", "other": 123}),
        );
        let core = connected(transport);
        block_on(core.set_project_muted(&project(Some("p1"), "Alpha"), muted)).unwrap();
        let mut expected = json!({"icon": "A", "other": 123});
        if muted {
            expected["muted"] = json!(true);
        }
        assert_eq!(
            core.transport().write_bodies(),
            [json!({"config": expected})]
        );
    }
}

#[test]
fn sort_mode_reads_resets_and_guards_uncertain_acks() {
    let transport = RouteTransport::local();
    transport.enqueue(
        "GET",
        "/v1/projects/order",
        vec![
            Reply::json(
                200,
                r#"{"sort_mode":"manual","ordered_project_ids":["p1"]}"#,
            ),
            Reply::json(200, r#"{"sort_mode":"newest"}"#),
        ],
    );
    transport.respond(
        Some("PUT"),
        "/v1/projects/order",
        None,
        Reply::json(
            200,
            r#"{"sort_mode":"alphabetical","ordered_project_ids":null}"#,
        ),
    );
    let core = connected(transport);
    assert_eq!(
        block_on(core.project_sort_mode()),
        Ok(ProjectSortMode::Manual)
    );
    assert_eq!(
        block_on(core.project_sort_mode()),
        Ok(ProjectSortMode::Alphabetical)
    );
    block_on(core.sort_projects_alphabetically()).unwrap();
    assert_eq!(
        core.transport().write_bodies(),
        [json!({"ordered_project_ids": null})]
    );
    assert_eq!(
        block_on(connected(RouteTransport::local()).project_sort_mode()),
        Ok(ProjectSortMode::Alphabetical)
    );

    // Unreadable PATCH ack and idless promotion both fail as DeliveryUncertain.
    let bad_patch = RouteTransport::local();
    stored(&bad_patch, &json!({}));
    bad_patch.enqueue(
        "PATCH",
        "/v1/projects/p1",
        vec![Reply::json(200, r#"{"id":5}"#)],
    );
    assert!(matches!(
        block_on(connected(bad_patch).set_project_icon(&project(Some("p1"), "Alpha"), Some("x"))),
        Err(SessionError::DeliveryUncertain { .. })
    ));

    let idless = RouteTransport::local();
    idless.respond(
        Some("GET"),
        "/v1/sessions",
        None,
        Reply::json(200, r#"{"data":[],"has_more":false}"#),
    );
    idless.respond(
        Some("POST"),
        "/v1/projects",
        None,
        Reply::json(201, r#"{"name":"Legacy"}"#),
    );
    assert!(
        matches!(block_on(connected(idless).set_project_icon(&project(None, "Legacy"), Some("x"))), Err(SessionError::DeliveryUncertain { detail }) if detail.contains("no id"))
    );
}
