//! Project settings: stored defaults, selective config merges, icons/mute, and sort mode.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::super::SessionError::{DeliveryUncertain, MalformedResponse};
use super::super::test_support::{RouteTransport, connected, core_ok, json_str, run};
use super::ProjectSortMode::{Alphabetical, Manual};
use super::{ProjectSettings, SANDBOX_HOST_CHOICE};
use crate::client::projects::ProjectSummary;

fn project(id: Option<&str>, name: &str) -> ProjectSummary {
    ProjectSummary {
        id: id.map(str::to_owned),
        name: name.into(),
        icon: None,
        muted: false,
    }
}
fn stored(api: &RouteTransport, config: &str) {
    let get = format!(r#"{{"id":"p1","name":"Alpha","config":{config}}}"#);
    api.on_ok("GET", "/v1/projects/p1", get).on_ok(
        "PATCH",
        "/v1/projects/p1",
        r#"{"id":"p1","name":"Alpha","config":{}}"#,
    );
}

#[test]
fn reads_merges_icons_mute_and_sort_mode() {
    let (alpha, legacy) = (project(Some("p1"), "Alpha"), project(None, "Legacy"));
    let core = connected(RouteTransport::local());
    let cfg = r#"{"host_id":"h1","workspace":"/repo","use_worktree":true,"base_branch":"main","agent_id":"a1","model":"opus","effort":3}"#;
    stored(core.transport(), cfg);
    let g = run(core.project_settings(&alpha)).unwrap();
    assert!(
        g.host_id.as_deref() == Some("h1") && g.use_worktree == Some(true) && g.effort.is_none()
    );
    assert_eq!(
        run(core.project_settings(&legacy)),
        Ok(ProjectSettings::default())
    );
    let bad = core_ok(
        "/v1/projects/p1",
        r#"{"id":"p1","config":{"use_worktree":"yes"}}"#,
    );
    assert!(matches!(
        run(bad.project_settings(&alpha)),
        Err(MalformedResponse { .. })
    ));

    let core = connected(RouteTransport::local());
    stored(
        core.transport(),
        r#"{"icon":"🔥","future_key":1,"model":"old","base_branch":"dev"}"#,
    );
    let s = ProjectSettings {
        host_id: Some("h1".into()),
        workspace: Some(" /repo ".into()),
        use_worktree: Some(false),
        base_branch: Some("main".into()),
        agent_id: Some("a1".into()),
        model: None,
        effort: Some("high".into()),
    };
    run(core.save_project_settings(&alpha, &s, false)).unwrap();
    let w = r#"{"config":{"icon":"🔥","future_key":1,"host_id":"h1","workspace":"/repo","agent_id":"a1","effort":"high"}}"#;
    assert_eq!(core.transport().write_bodies(), [json_str(w)]);
    let sb = ProjectSettings {
        host_id: Some(SANDBOX_HOST_CHOICE.into()),
        workspace: Some("/repo".into()),
        use_worktree: Some(true),
        ..ProjectSettings::default()
    };
    let sb_w = format!(r#"{{"host_id":"{SANDBOX_HOST_CHOICE}","use_worktree":true}}"#);
    assert_eq!(
        sb.merged_into(&serde_json::Map::new(), false),
        json_str(&sb_w)
    );

    let core = connected(RouteTransport::local());
    let api = core.transport();
    api.on_ok("GET", "/v1/sessions", r#"{"data":[],"has_more":false}"#)
        .on(
            "POST",
            "/v1/projects",
            201,
            r#"{"id":"p1","name":"Legacy"}"#,
        )
        .on_ok(
            "PATCH",
            "/v1/projects/p1",
            r#"{"id":"p1","name":"Legacy","config":{"icon":"⭐"}}"#,
        );
    let saved = run(core.set_project_icon(&legacy, Some("⭐"))).unwrap();
    assert!(saved.id.as_deref() == Some("p1") && saved.icon.as_deref() == Some("⭐"));
    let core = connected(RouteTransport::local());
    stored(core.transport(), r#"{"muted":false,"icon":"A"}"#);
    run(core.set_project_muted(&alpha, true)).unwrap();
    assert_eq!(
        core.transport().last_body(),
        json_str(r#"{"config":{"icon":"A","muted":true}}"#)
    );
    let api = core.transport();
    api.queue_ok(
        "GET",
        "/v1/projects/order",
        [r#"{"sort_mode":"manual"}"#, r#"{"sort_mode":"newest"}"#],
    )
    .on_ok(
        "PUT",
        "/v1/projects/order",
        r#"{"sort_mode":"alphabetical"}"#,
    );
    assert!(
        run(core.project_sort_mode()) == Ok(Manual)
            && run(core.project_sort_mode()) == Ok(Alphabetical)
    );
    run(core.sort_projects_alphabetically()).unwrap();
    assert_eq!(api.last_body(), json_str(r#"{"ordered_project_ids":null}"#));
    api.on_ok("PATCH", "/v1/projects/p1", r#"{"id":5}"#);
    assert!(matches!(
        run(core.set_project_icon(&alpha, Some("x"))),
        Err(DeliveryUncertain { .. })
    ));
}
