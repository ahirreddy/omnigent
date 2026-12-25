//! Project settings: stored defaults, selective config merges, icons/mute, and sort mode.

use super::super::test_support::prelude::*;
use super::ProjectSortMode::{Alphabetical, Manual};
use super::{ProjectSettings, SANDBOX_HOST_CHOICE};
use crate::client::projects::ProjectSummary;
use SessionError::{DeliveryUncertain, MalformedResponse};
fn project(id: Option<&str>, name: &str) -> ProjectSummary {
    ProjectSummary {
        id: id.map(str::to_owned),
        name: name.into(),
        icon: None,
        muted: false,
    }
}
fn stored(config: &str) -> ClientCore<RouteTransport> {
    let c = core_local();
    c.transport()
        .on_ok(
            "GET",
            "/v1/projects/p1",
            format!(r#"{{"id":"p1","name":"Alpha","config":{config}}}"#),
        )
        .on_ok(
            "PATCH",
            "/v1/projects/p1",
            r#"{"id":"p1","name":"Alpha","config":{}}"#,
        );
    c
}

#[test]
fn reads_merges_icons_mute_and_sort_mode() {
    let (alpha, legacy) = (project(Some("p1"), "Alpha"), project(None, "Legacy"));
    let c1 = stored(
        r#"{"host_id":"h1","workspace":"/repo","use_worktree":true,"base_branch":"main","agent_id":"a1","model":"opus","effort":3}"#,
    );
    let g = run(c1.project_settings(&alpha)).unwrap();
    let leg = run(c1.project_settings(&legacy));
    let e_bad = run(core_ok(
        "/v1/projects/p1",
        r#"{"id":"p1","config":{"use_worktree":"yes"}}"#,
    )
    .project_settings(&alpha));
    let c2 = stored(r#"{"icon":"🔥","future_key":1,"model":"old","base_branch":"dev"}"#);
    let s = ProjectSettings {
        host_id: Some("h1".into()),
        workspace: Some(" /repo ".into()),
        use_worktree: Some(false),
        base_branch: Some("main".into()),
        agent_id: Some("a1".into()),
        model: None,
        effort: Some("high".into()),
    };
    run(c2.save_project_settings(&alpha, &s, false)).unwrap();
    let sb = ProjectSettings {
        host_id: Some(SANDBOX_HOST_CHOICE.into()),
        workspace: Some("/repo".into()),
        use_worktree: Some(true),
        ..ProjectSettings::default()
    };
    let c3 = core_local();
    c3.transport()
        .on_ok("GET", "/v1/sessions", r#"{"data":[],"has_more":false}"#)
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
    let saved = run(c3.set_project_icon(&legacy, Some("⭐"))).unwrap();
    let c4 = stored(r#"{"muted":false,"icon":"A"}"#);
    run(c4.set_project_muted(&alpha, true)).unwrap();
    let mute_body = c4.transport().last_body();
    c4.transport()
        .queue_ok(
            "GET",
            "/v1/projects/order",
            [r#"{"sort_mode":"manual"}"#, r#"{"sort_mode":"newest"}"#],
        )
        .on_ok(
            "PUT",
            "/v1/projects/order",
            r#"{"sort_mode":"alphabetical"}"#,
        );
    let (m1, m2) = (run(c4.project_sort_mode()), run(c4.project_sort_mode()));
    run(c4.sort_projects_alphabetically()).unwrap();
    let sort_body = c4.transport().last_body();
    c4.transport()
        .on_ok("PATCH", "/v1/projects/p1", r#"{"id":5}"#);
    let e_unc = run(c4.set_project_icon(&alpha, Some("x")));
    asserts! {
        g.host_id.as_deref() == Some("h1") && g.use_worktree == Some(true) && g.effort.is_none();
        saved.id.as_deref() == Some("p1") && saved.icon.as_deref() == Some("⭐");
    }
    chk! { e_bad => Err(MalformedResponse { .. }); e_unc => Err(DeliveryUncertain { .. }); }
    eqs! {
        (leg, c2.transport().write_bodies(), sb.merged_into(&serde_json::Map::new(), false)) => (Ok(ProjectSettings::default()), vec![json!({"config": {"icon": "🔥", "future_key": 1, "host_id": "h1", "workspace": "/repo", "agent_id": "a1", "effort": "high"}})], json!({"host_id": SANDBOX_HOST_CHOICE, "use_worktree": true}));
        (mute_body, m1, m2, sort_body) => (json!({"config": {"icon": "A", "muted": true}}), Ok(Manual), Ok(Alphabetical), json!({"ordered_project_ids": null}));
    }
}
