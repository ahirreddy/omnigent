//! Project settings: stored defaults, selective config merges, icons/mute, and sort mode.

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
    let ack = r#"{"id":"p1","name":"Alpha","config":{}}"#;
    api.on_ok("GET", "/v1/projects/p1", get)
        .on_ok("PATCH", "/v1/projects/p1", ack);
}

#[test]
fn reads_stored_defaults_merges_keys_and_handles_overrides() {
    let alpha = project(Some("p1"), "Alpha");
    let core = connected(RouteTransport::local());
    let cfg = r#"{"host_id":"h1","workspace":"/repo","use_worktree":true,"base_branch":"main","agent_id":"a1","model":"opus","effort":3,"icon":"🔥"}"#;
    stored(core.transport(), cfg);
    let g = run(core.project_settings(&alpha)).unwrap();
    assert!(g.host_id.as_deref() == Some("h1") && g.workspace.as_deref() == Some("/repo"));
    assert!(g.use_worktree == Some(true) && g.base_branch.as_deref() == Some("main"));
    assert!(g.agent_id.as_deref() == Some("a1") && g.model.as_deref() == Some("opus"));
    assert_eq!(g.effort, None);
    let leg = project(None, "Legacy");
    let def = run(core.project_settings(&leg));
    assert_eq!(def, Ok(ProjectSettings::default()));
    let bad_j = r#"{"id":"p1","config":{"use_worktree":"yes"}}"#;
    let err = run(core_ok("/v1/projects/p1", bad_j).project_settings(&alpha));
    assert!(matches!(err, Err(MalformedResponse { detail }) if detail.contains("/v1/projects/p1")));
    // Matching global worktree default is omitted and base_branch is dropped without a worktree.
    let core = connected(RouteTransport::local());
    let prev = r#"{"icon":"🔥","future_key":1,"model":"old","base_branch":"dev"}"#;
    stored(core.transport(), prev);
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
    let w_raw = r#"{"config":{"icon":"🔥","future_key":1,"host_id":"h1","workspace":"/repo","agent_id":"a1","effort":"high"}}"#;
    assert_eq!(core.transport().write_bodies(), [json_str(w_raw)]);
    let empty = serde_json::Map::new();
    let sb = ProjectSettings {
        host_id: Some(SANDBOX_HOST_CHOICE.into()),
        workspace: Some("/repo".into()),
        use_worktree: Some(true),
        base_branch: Some(" ".into()),
        ..ProjectSettings::default()
    };
    let sb_raw = format!(r#"{{"host_id":"{SANDBOX_HOST_CHOICE}","use_worktree":true}}"#);
    assert_eq!(sb.merged_into(&empty, false), json_str(&sb_raw));
    let no_host = ProjectSettings {
        workspace: Some("/repo".into()),
        use_worktree: Some(false),
        ..ProjectSettings::default()
    };
    let nh_want = json_str(r#"{"use_worktree":false}"#);
    assert_eq!(no_host.merged_into(&empty, true), nh_want);
}

#[test]
fn icon_mute_sort_mode_and_uncertain_ack_guards() {
    let (alpha, legacy) = (project(Some("p1"), "Alpha"), project(None, "Legacy"));
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let empty_sess = r#"{"data":[],"has_more":false}"#;
    let p_ok = r#"{"id":"p1","name":"Legacy"}"#;
    let p_ic = r#"{"id":"p1","name":"Legacy","config":{"icon":"⭐"}}"#;
    api.on_ok("GET", "/v1/sessions", empty_sess);
    api.on("POST", "/v1/projects", 201, p_ok)
        .on_ok("PATCH", "/v1/projects/p1", p_ic);
    let saved = run(core.set_project_icon(&legacy, Some("⭐"))).unwrap();
    assert!(saved.id.as_deref() == Some("p1") && saved.icon.as_deref() == Some("⭐"));
    let w1 = json_str(r#"{"name":"Legacy"}"#);
    let w2 = json_str(r#"{"config":{"icon":"⭐"}}"#);
    assert_eq!(api.write_bodies(), [w1, w2]);
    let core = connected(RouteTransport::local());
    stored(core.transport(), r#"{"icon":"🔥","agent_id":"a1"}"#);
    run(core.set_project_icon(&alpha, None)).unwrap();
    let want = json_str(r#"{"config":{"agent_id":"a1"}}"#);
    assert_eq!(core.transport().write_bodies(), [want]);
    let b1 = r#"{"muted":false,"icon":"A","other":123}"#;
    let b2 = r#"{"muted":true,"icon":"A","other":123}"#;
    let w1 = r#"{"config":{"icon":"A","other":123,"muted":true}}"#;
    let w2 = r#"{"config":{"icon":"A","other":123}}"#;
    for (muted, before, want) in [(true, b1, w1), (false, b2, w2)] {
        let core = connected(RouteTransport::local());
        stored(core.transport(), before);
        run(core.set_project_muted(&alpha, muted)).unwrap();
        assert_eq!(core.transport().write_bodies(), [json_str(want)]);
    }
    let core = connected(RouteTransport::local());
    let api = core.transport();
    let o1 = r#"{"sort_mode":"manual","ordered_project_ids":["p1"]}"#;
    let o2 = r#"{"sort_mode":"newest"}"#;
    let o3 = r#"{"sort_mode":"alphabetical","ordered_project_ids":null}"#;
    api.queue_ok("GET", "/v1/projects/order", [o1, o2])
        .on_ok("PUT", "/v1/projects/order", o3);
    let mode = || run(core.project_sort_mode());
    assert!(mode() == Ok(Manual) && mode() == Ok(Alphabetical) && mode() == Ok(Alphabetical));
    run(core.sort_projects_alphabetically()).unwrap();
    let reset = json_str(r#"{"ordered_project_ids":null}"#);
    assert_eq!(api.write_bodies(), [reset]);
    let bad = connected(RouteTransport::local());
    stored(bad.transport(), "{}");
    bad.transport()
        .on_ok("PATCH", "/v1/projects/p1", r#"{"id":5}"#);
    let res = run(bad.set_project_icon(&alpha, Some("x")));
    assert!(matches!(res, Err(DeliveryUncertain { .. })));
    let idless = connected(RouteTransport::local());
    idless.transport().on_ok("GET", "/v1/sessions", empty_sess);
    idless
        .transport()
        .on("POST", "/v1/projects", 201, r#"{"name":"Legacy"}"#);
    let res = run(idless.set_project_icon(&legacy, Some("x")));
    assert!(matches!(res, Err(DeliveryUncertain { detail }) if detail.contains("no id")));
}
