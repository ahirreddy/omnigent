//! Projects, project settings/repositories, and pull request panel/detail tests.

use super::project_repository::{
    FolderProject, ProjectTarget, RepositoryProject, default_clone_destination,
    is_single_path_component, project_repository_problem,
};
use super::project_settings::ProjectSortMode::{Alphabetical, Manual};
use super::project_settings::{ProjectSettings, SANDBOX_HOST_CHOICE};
use super::projects::{ProjectSummary, project_members};
use super::pull_request_detail::{
    HOST_OFFLINE, PULL_REQUEST_LIST_POLL_MS, PullRequestAvailability as Av,
    PullRequestCondition as C, PullRequestDetail, PullRequestInfo, host_offline_retry_delay_ms,
    linked_poll_ms,
};
use super::pull_requests::{PanelFeatures, PullRequestStatus as S};
use super::sessions::{DEFAULT_PAGE_LIMIT, ListedSessions, SessionChange, SessionSummary};
use super::test_support::prelude::*;
use crate::http::HttpHeader;
use SessionError as E;

fn project(id: Option<&str>, name: &str) -> ProjectSummary {
    ProjectSummary {
        id: id.map(str::to_owned),
        name: name.into(),
        icon: None,
        muted: false,
    }
}

#[test]
fn list_membership_move_and_create() {
    const SESS: &str = "/v1/sessions";
    const PROJ: &str = "/v1/projects";
    let raw = r#"[{"id":"p1","name":"Alpha","icon":"🔥","muted":true},{"id":null,"name":"Legacy","muted":true}]"#;
    let p = run(core_ok("/v1/sessions/projects", raw).projects()).unwrap();
    let alpha = ProjectSummary { icon: Some("🔥".into()), muted: true, ..project(Some("p1"), "Alpha") };
    let sum = |id, t| SessionSummary::new(id, t, "");
    let fam = omnigent_protocol::sessions::SessionFamily {
        id: "root".into(), representative_id: Some("root".into()), representative_title: None, pinned: false, pinned_at: None,
    };
    let rows = [
        SessionSummary { family: Some(fam), ..sum("child", "Child") },
        SessionSummary { project_id: Some("p1".into()), ..sum("root", "Root") },
        SessionSummary { project_label: Some("Alpha".into()), owner: Some("me".into()), ..sum("b", "B") },
        SessionSummary { project_id: Some("p1".into()), owner: Some("other".into()), ..sum("c", "C") },
    ];
    let ps = [project(Some("p1"), "Alpha"), project(None, "Other")];
    let c = core_ok(
        SESS,
        r#"{"data":[{"id":"a","status":"idle","created_at":7,"owner":"me","project_id":"p1","labels":{"omni_project":"Old"}}],"has_more":false}"#,
    );
    c.transport()
        .ok("/v1/sessions/conv_a", r#"{"id":"conv_a","status":"idle","created_at":1,"permission_level":4}"#)
        .queue("POST", PROJ, [(201, r#"{"id":"p9","name":"New","config":{"icon":"⭐"}}"#), (201, "[]")]);
    let s = run(c.listed_page(None, DEFAULT_PAGE_LIMIT, ListedSessions::WithArchived)).unwrap().sessions;
    run(c.edit_session("conv_a", SessionChange::Project(Some("p1".into())))).unwrap();
    run(c.edit_session("conv_a", SessionChange::Project(None))).unwrap();
    let blank = run(c.create_project("  "));
    let created = run(c.create_project(" New ")).unwrap();
    let unc = run(c.create_project("Alpha"));
    asserts! {
        s[0].project_id.as_deref() == Some("p1") && s[0].project_label.as_deref() == Some("Old");
        created.id.as_deref() == Some("p9") && created.icon.as_deref() == Some("⭐");
    }
    chk! { unc => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        (p, run(core_local().projects()), blank) => (vec![alpha, project(None, "Legacy")], Ok(Vec::new()), Err(E::InvalidTitle));
        project_members(&ps, &rows, Some("me")) => [vec!["child", "root", "b"], vec![]];
        Value::Array(c.transport().write_bodies()) => json!([{"project_id": "p1", "labels": {"omni_project": ""}}, {"project_id": "", "labels": {"omni_project": ""}}, {"name": "New"}]);
    }
}

#[test]
fn rename_working_pages_delete_and_save_order() {
    const SESS: &str = "/v1/sessions";
    const PROJ: &str = "/v1/projects";
    const ONE: &str = r#"{"data":[{"id":"m1","status":"idle","created_at":1}],"has_more":false}"#;
    const M1: &str = r#"{"id":"m1","status":"idle","created_at":1}"#;
    let c = core_local();
    c.transport()
        .on_ok("GET", SESS, ONE)
        .on("POST", PROJ, 201, r#"{"id":"p2","name":"Renamed"}"#)
        .on_ok("PATCH", "/v1/sessions/m1", M1);
    let ren = run(c.rename_project(&project(None, "Legacy"), "Renamed")).unwrap();
    let pg = |last| format!(r#"{{"data":[{M1}],"has_more":true,"last_id":"{last}"}}"#);
    let cyc = core_queue_ok("GET", SESS, [pg("a"), pg("b"), pg("a")]);
    cyc.transport().on("POST", PROJ, 201, r#"{"id":"p2","name":"New"}"#);
    let cyc_err = run(cyc.rename_project(&project(None, "Old"), "New"));
    let c2 = core_queue_ok(
        "GET", SESS,
        [
            r#"{"data":[{"id":"run","status":"running","created_at":1},{"id":"ask","status":"idle","created_at":2,"pending_elicitations_count":1},{"id":"bg","status":"failed","created_at":3,"background_work_running":true}],"has_more":true,"last_id":"bg"}"#,
            r#"{"data":[{"id":"idle","status":"idle","created_at":4,"archived":true}],"has_more":false}"#,
            r#"{"data":[{"id":"m1","status":"idle","created_at":1},{"id":"m2","status":"idle","created_at":1,"archived":true}],"has_more":true,"last_id":"m2"}"#,
        ],
    );
    let alpha = project(Some("p1"), "Alpha");
    let working = run(c2.project_working_sessions(&alpha));
    let rec = record(&c2);
    let page = run(c2.project_session_page("Alpha", None, 10)).unwrap();
    let proj_q = query_value(&c2.transport().taken().pop().unwrap(), "project");
    let c3 = core_local();
    c3.transport()
        .on_ok("GET", SESS, ONE)
        .on_ok("PATCH", "/v1/sessions/m1", M1)
        .on_ok("DELETE", "/v1/projects/p1", "{}")
        .on("POST", PROJ, 201, r#"{"id":"p2","name":"Legacy"}"#)
        .on_ok("PUT", "/v1/projects/order", r#"{"sort_mode":"manual","ordered_project_ids":["p2","p1"]}"#);
    run(c3.delete_project(&alpha)).unwrap();
    let saved = run(c3.save_project_order(&[project(None, "Legacy"), alpha.clone()])).unwrap();
    asserts! {
        page.sessions.len() == 1 && page.next_cursor.as_deref() == Some("m2") && rec.take().len() == 1;
        lines_after_connect(&c3).iter().any(|l| l == "DELETE /v1/projects/p1");
    }
    eqs! {
        (ren.id.as_deref(), Value::Array(c.transport().write_bodies()), cyc_err) => (Some("p2"), json!([{"name": "Renamed"}, {"project_id": "p2", "labels": {"omni_project": ""}}]), Err(E::InvalidPagination));
        (working, proj_q.as_deref(), saved) => (Ok(3), Some("Alpha"), vec![project(Some("p2"), "Legacy"), alpha]);
    }
}

#[test]
fn reads_merges_icons_mute_and_sort_mode() {
    let stored = |config: &str| {
        let c = core_local();
        c.transport()
            .on_ok("GET", "/v1/projects/p1", format!(r#"{{"id":"p1","name":"Alpha","config":{config}}}"#))
            .on_ok("PATCH", "/v1/projects/p1", r#"{"id":"p1","name":"Alpha","config":{}}"#);
        c
    };
    let (alpha, legacy) = (project(Some("p1"), "Alpha"), project(None, "Legacy"));
    let c1 = stored(r#"{"host_id":"h1","workspace":"/repo","use_worktree":true,"base_branch":"main","agent_id":"a1","model":"opus","effort":3}"#);
    let g = run(c1.project_settings(&alpha)).unwrap();
    let leg = run(c1.project_settings(&legacy));
    let e_bad = run(core_ok("/v1/projects/p1", r#"{"id":"p1","config":{"use_worktree":"yes"}}"#).project_settings(&alpha));
    let c2 = stored(r#"{"icon":"🔥","future_key":1,"model":"old","base_branch":"dev"}"#);
    let s = ProjectSettings {
        host_id: Some("h1".into()), workspace: Some(" /repo ".into()), use_worktree: Some(false),
        base_branch: Some("main".into()), agent_id: Some("a1".into()), model: None, effort: Some("high".into()),
    };
    run(c2.save_project_settings(&alpha, &s, false)).unwrap();
    let sb = ProjectSettings {
        host_id: Some(SANDBOX_HOST_CHOICE.into()), workspace: Some("/repo".into()), use_worktree: Some(true), ..ProjectSettings::default()
    };
    let c3 = core_local();
    c3.transport()
        .on_ok("GET", "/v1/sessions", r#"{"data":[],"has_more":false}"#)
        .on("POST", "/v1/projects", 201, r#"{"id":"p1","name":"Legacy"}"#)
        .on_ok("PATCH", "/v1/projects/p1", r#"{"id":"p1","name":"Legacy","config":{"icon":"⭐"}}"#);
    let saved = run(c3.set_project_icon(&legacy, Some("⭐"))).unwrap();
    let c4 = stored(r#"{"muted":false,"icon":"A"}"#);
    run(c4.set_project_muted(&alpha, true)).unwrap();
    let mute_body = c4.transport().last_body();
    c4.transport()
        .queue_ok("GET", "/v1/projects/order", [r#"{"sort_mode":"manual"}"#, r#"{"sort_mode":"newest"}"#])
        .on_ok("PUT", "/v1/projects/order", r#"{"sort_mode":"alphabetical"}"#);
    let (m1, m2) = (run(c4.project_sort_mode()), run(c4.project_sort_mode()));
    run(c4.sort_projects_alphabetically()).unwrap();
    let sort_body = c4.transport().last_body();
    c4.transport().on_ok("PATCH", "/v1/projects/p1", r#"{"id":5}"#);
    let e_unc = run(c4.set_project_icon(&alpha, Some("x")));
    asserts! {
        g.host_id.as_deref() == Some("h1") && g.use_worktree == Some(true) && g.effort.is_none();
        saved.id.as_deref() == Some("p1") && saved.icon.as_deref() == Some("⭐");
    }
    chk! { e_bad => Err(E::MalformedResponse { .. }); e_unc => Err(E::DeliveryUncertain { .. }); }
    eqs! {
        (leg, c2.transport().write_bodies(), sb.merged_into(&serde_json::Map::new(), false)) => (Ok(ProjectSettings::default()), vec![json!({"config": {"icon": "🔥", "future_key": 1, "host_id": "h1", "workspace": "/repo", "agent_id": "a1", "effort": "high"}})], json!({"host_id": SANDBOX_HOST_CHOICE, "use_worktree": true}));
        (mute_body, m1, m2, sort_body) => (json!({"config": {"icon": "A", "muted": true}}), Ok(Manual), Ok(Alphabetical), json!({"ordered_project_ids": null}));
    }
}

#[test]
fn repository_and_folder_projects_clone_and_validate() {
    const CLONE: &str = "/v1/hosts/host_1/repositories/clone";
    const PROJ: &str = "/v1/projects";
    const DIRS: &str = "/v1/hosts/host_1/directories";
    let repo = |target: ProjectTarget| RepositoryProject {
        name: " Garden ".into(), icon: Some("🌱".into()), target,
        url: "https://github.com/org/app".into(), branch: "main".into(), destination: "~/app".into(),
    };
    let reason = |err: SessionError| {
        let E::InvalidInput { reason } = err else { panic!("{err:?}") };
        reason
    };
    let c = core_ok(CLONE, r#"{"object":"repository","path":"/Users/me/app"}"#);
    c.transport().ok(PROJ, r#"{"id":"p9","object":"project","name":"Garden"}"#);
    let host = repo(ProjectTarget::Host { host_id: "host_1".into() });
    let created = run(c.create_repository_project(&host)).unwrap();
    let sb_c = core_ok(PROJ, r#"{"id":"p9","object":"project","name":"Garden"}"#);
    let mut sb = repo(ProjectTarget::Sandbox { provider: Some("modal".into()) });
    (sb.branch, sb.icon) = (String::new(), None);
    run(sb_c.create_repository_project(&sb)).unwrap();
    let fail = core_queue(
        "POST", CLONE,
        [
            (409, r#"{"detail":"host clone failed: /Users/me/app already exists"}"#),
            (200, r#"{"object":"repository","path":"/Users/me/app"}"#),
        ],
    );
    fail.transport().on("POST", PROJ, 409, r#"{"detail":"exists"}"#);
    let go = |r| reason(run(fail.create_repository_project(r)).unwrap_err());
    let (e1, e2) = (go(&host), go(&host));
    let fc = core_ok(PROJ, r#"{"id":"p9","object":"project","name":"Garden"}"#);
    fc.transport().queue(
        "POST", DIRS,
        [(200, r#"{"object":"directory","path":"/Users/me/Garden"}"#), (409, r#"{"detail":"directory already exists"}"#)],
    );
    let folder = FolderProject {
        name: " Garden ".into(), icon: Some("🌱".into()), host_id: Some("host_1".into()), workspace: Some("/Users/me/garden".into()),
    };
    run(fc.create_folder_project(&folder)).unwrap();
    let dir_ok = run(fc.create_project_folder("host_1", " Garden ")).unwrap();
    let (dir_slash, dir_dup) = (
        reason(run(fc.create_project_folder("host_1", "a/b")).unwrap_err()),
        reason(run(fc.create_project_folder("host_1", "Garden")).unwrap_err()),
    );
    asserts! {
        e1.starts_with("That destination already exists.") && e2.contains("/Users/me/app");
        dir_slash.contains("slashes") && dir_dup.contains("exists");
        project_repository_problem("git@github.com:org/app.git", "").is_none() && project_repository_problem("https://github.com/org/app", "bad branch").is_some();
        is_single_path_component("Garden 2") && !is_single_path_component("..");
    }
    eqs! {
        (created.name.as_str(), c.transport().write_paths(), dir_ok.as_str(), default_clone_destination("https://github.com/org/app.git").as_deref()) => ("Garden", vec![CLONE.into(), PROJ.into()], "/Users/me/Garden", Some("~/app"));
        Value::Array(c.transport().write_bodies()) => json!([{"url": "https://github.com/org/app", "branch": "main", "path": "~/app"}, {"name": "Garden", "config": {"icon": "🌱", "host_id": "host_1", "workspace": "/Users/me/app", "repository": {"url": "https://github.com/org/app", "branch": "main"}}}]);
        sb_c.transport().last_body() => json!({"name": "Garden", "config": {"host_id": "__sandbox__", "sandbox_provider": "modal", "repository": {"url": "https://github.com/org/app"}}});
    }
}

#[test]
fn panel_features_and_session_pull_requests_contracts() {
    const PATH: &str = "/v1/sessions/conv_a/pull-requests";
    let url = "https://github.com/o/r/pull/1";
    let c = core_queue_ok(
        "GET", "/v1/info",
        [
            r#"{"session_pull_requests":true,"comment_anchor_metadata":true,"features":{"workspace_content_search":true,"agent_browser_devtools":true}}"#,
            r#"{"single_user":true}"#,
            r#"{"session_journal":true,"features":{"workflows":true}}"#,
            r#"{"session_journal":true,"features":{"workflows":false}}"#,
        ],
    );
    let (f1, f2, f3, f4) = (
        run(c.panel_features()).unwrap(),
        run(c.panel_features()),
        run(c.panel_features()).unwrap().session_journal,
        run(c.panel_features()).unwrap().session_journal,
    );
    let api = c.transport();
    api.queue_ok("GET", PATH, [
        r#"{"object":"list","data":[{"url":"https://github.com/o/r/pull/1","host":"github.com","repository":"o/r","number":1,"title":"Fix login","relationship":"created","provider":"github","provider_display":{"display_name":"GitHub"},"state":"OPEN","is_draft":true,"state_checked_at":1700000000.5,"first_seen_at":1,"last_seen_at":2}],"last_id":"https://github.com/o/r/pull/1","has_more":true,"synced":false}"#,
        r#"{"object":"list","data":[{"url":"https://github.com/o/r/pull/2","host":"github.com","repository":"o/r","number":2,"title":" ","relationship":"inferred","state":"MERGED"},{"url":"https://gitlab.example.com/o/r/-/merge_requests/3","host":"gitlab.example.com","repository":"o/r","number":3,"relationship":"attached","state":null,"provider":"gitlab","provider_display":{"display_name":"GitLab","number_prefix":"!"}}],"last_id":"https://github.com/o/r/pull/3","has_more":false,"synced":true}"#,
    ]).ok(PATH, r#"{"data":[],"has_more":true,"last_id":null}"#);
    let list = run(c.session_pull_requests("conv_a")).unwrap();
    let [a, b, d] = list.pull_requests.as_slice() else { panic!("three PRs") };
    let reqs = api.taken();
    let reads: Vec<_> = reqs.iter().filter(|r| r.url.contains(PATH)).collect();
    asserts! {
        f1.content_search && f1.pull_requests && !f1.host_pull_requests && f1.comment_anchors && !f1.session_journal && f1.agent_browser_devtools;
        f3 && !f4 && list.synced;
    }
    eqs! {
        (f2, a.number, a.status, a.state_checked_at, a.title.as_deref(), a.number_prefix.as_str()) => (Ok(PanelFeatures::default()), 1, S::Draft, Some(1_700_000_000.5), Some("Fix login"), "#");
        (b.title.as_deref(), b.status, d.status, d.number_prefix.as_str(), S::of(Some("CLOSED"), true)) => (None, S::Merged, S::Unknown, "!", S::Closed);
        (query_value(reads[0], "limit").as_deref(), query_value(reads[1], "after").as_deref(), run(c.session_pull_requests("conv_a"))) => (Some("100"), Some(url), Err(E::InvalidPagination));
    }
}

#[test]
fn host_gated_pull_request_info_routes_through_workspace_service() {
    const PREFIX: &str = "/v1/sessions/conv_a/workspace/omnigent.api.workspace.v1alpha1.WorkspaceService/";
    const LEGACY: &str = "/v1/sessions/conv_a/resources/github";
    const ENABLED: &str = r#"{"features":{"pull_requests_v2":true,"workspace_sidebar_v2":true,"workspace_api_server_access":true}}"#;
    const READS: &str = "GetPullRequest ListPullRequestFiles GetPullRequestDiff ListPullRequestCommits ListReviewThreads ListReviewThreadComments";
    let caps = json!({"capabilities": READS.split_whitespace().collect::<Vec<_>>()}).to_string();
    let c = core_ok("/v1/info", ENABLED);
    run(c.panel_features()).unwrap();
    c.transport()
        .on_ok("POST", &format!("{PREFIX}GetCapabilities"), caps)
        .queue_ok("POST", &format!("{PREFIX}GetPullRequest"), [r#"{"payload":{"available":false}}"#]);
    let info_ok = run(c.pull_request_info("conv_a", Some("https://example.org/o/r/pull/7"))).is_ok();
    let calls = c.transport().taken();
    let hdr = HttpHeader::new("Connect-Protocol-Version", "1");
    asserts! {
        info_ok;
        calls.iter().filter(|r| r.url.contains(PREFIX)).all(|r| r.headers.contains(&hdr));
        !calls.iter().any(|r| r.url.contains(LEGACY));
    }
}

const PR_INFO_PATH: &str = "/v1/sessions/conv_a/resources/github";
const PR_URL: &str = "https://github.com/o/r/pull/7";
const PR_READY: &str = r##"{"available":true,"branch":"fix","repo":{"name_with_owner":"o/r"},"selected_pr_url":"https://github.com/o/r/pull/7","provider":"github","provider_display":{"display_name":"GitHub","number_prefix":"#"},"auth":{"authenticated":true},"warnings":["slow"],"prs":[{"url":"https://github.com/o/r/pull/7","host":"github.com","repository":"o/r","number":7,"title":"Fix","relationship":"created","state":"OPEN"}],"pr":{"number":7,"title":"Fix","state":"OPEN","url":"https://github.com/o/r/pull/7","is_draft":false,"checks":{"passing":2,"failing":0,"pending":0,"total":2},"merge_state_status":"CLEAN"}}"##;

#[test]
fn info_conditions_availability_and_polling_helpers() {
    let info = |body: &str| PullRequestInfo::from_value(&json_str(body)).unwrap();
    let detail = info(PR_READY);
    let pr = detail.pull_request.unwrap();
    let mut payload = json_str(PR_READY);
    (payload["workspace_repo"], payload["prs"][0]["provider"], payload["prs"][0]["provider_display"]) = (
        json!({"host": "example.com"}),
        "other".into(),
        json!({"id": "github", "number_prefix": "#"}),
    );
    let mapped = PullRequestInfo::from_value(&payload).unwrap();
    let (zero, failing, pending) = (r#"{"failing":0,"pending":0}"#, r#"{"failing":1}"#, r#"{"pending":1}"#);
    for_cases! { (st, draft, c, mg, want) in {
        ("MERGED", false, zero, "null", C::Merged); ("OPEN", false, zero, r#""DIRTY""#, C::Conflict);
        ("OPEN", true, failing, "null", C::ChecksFailing); ("OPEN", true, pending, "null", C::Draft);
        ("OPEN", false, pending, r#""CLEAN""#, C::ChecksRunning); ("OPEN", false, zero, r#""BLOCKED""#, C::Open);
    } {
        let raw = format!(r#"{{"number":1,"title":"t","url":"u","state":"{st}","is_draft":{draft},"checks":{c},"merge_state_status":{mg}}}"#);
        assert_eq!(PullRequestDetail::from_value(&json_str(&raw)).unwrap().condition, want);
    }}
    let retry = host_offline_retry_delay_ms;
    asserts! {
        detail.linked[0].hash_references; detail.workspace_host.is_none(); !mapped.linked[0].hash_references;
        C::Conflict.priority() < C::Ready.priority(); C::Ready.priority() < C::Closed.priority();
        linked_poll_ms(&[S::Merged]).is_none();
        linked_poll_ms(&[S::Closed, S::Draft]) == Some(PULL_REQUEST_LIST_POLL_MS);
    }
    chk! {
        info(r#"{"available":true,"auth":{"authenticated":false,"cli":{"name":"gh","available":false}}}"#).availability => Av::NoCli { cli } if cli == "gh";
        info(r#"{"available":true,"auth":{"authenticated":false,"hint":"Run gh auth login"}}"#).availability => Av::RepositoryUnresolved { hint } if hint.as_deref() == Some("Run gh auth login");
    }
    eqs! {
        (detail.availability, pr.condition, pr.number, pr.title.as_str(), pr.url.as_str()) => (Av::Ready, C::Ready, 7, "Fix", PR_URL);
        (mapped.workspace_host.as_deref(), C::of_stored(S::Draft)) => (Some("example.com"), C::Draft);
        (info(r#"{"available":false,"reason":"not_a_git_repo"}"#).availability, info(r#"{"available":true,"repo":{"name_with_owner":"o/r"},"branch":"b"}"#).availability) => (Av::NotAGitRepository, Av::NoPullRequest);
        ((0..6).map(retry).collect::<Vec<_>>(), retry(12), retry(13)) => (vec![Some(1_000), Some(2_000), Some(4_000), Some(8_000), Some(15_000), Some(15_000)], Some(15_000), None);
    }
}

#[test]
fn info_reads_and_disconnect_contracts() {
    let core = core_queue(
        "GET", PR_INFO_PATH,
        [
            (200, PR_READY),
            (404, r#"{"error":{"message":"Resource 'github' not found"}}"#),
            (404, r#"{"detail":"Session has no filesystem; GitHub API unavailable."}"#),
            (503, r#"{"error":{"code":"runner_unavailable","message":"x"}}"#),
            (401, r#"{"detail":"expired"}"#),
        ],
    );
    let read = || run(core.pull_request_info("conv_a", Some(PR_URL)));
    for want in [Av::Ready, Av::HostOutdated, Av::Unavailable] {
        assert_eq!(read().unwrap().availability, want);
    }
    let (r503, r401) = (read(), read());
    let first = core.transport().taken().into_iter().find(|r| r.url.contains(PR_INFO_PATH)).unwrap();
    let gated = RouteTransport::local();
    gated.ok(PR_INFO_PATH, PR_READY);
    let gate = gated.gate("GET", PR_INFO_PATH);
    let gated_core = connected(gated);
    let mut pending = std::pin::pin!(gated_core.pull_request_info("conv_a", None));
    assert!(still_pending(pending.as_mut()));
    gated_core.disconnect();
    gate.open();
    assert!(!core.is_connected());
    chk! { r503 => Err(E::HostOffline { message }) if message == HOST_OFFLINE; r401 => Err(E::Unauthorized { .. }); }
    eqs! { (query_value(&first, "pr_url").as_deref(), run(pending)) => (Some(PR_URL), Err(E::NotConnected)); }
}
