//! Repository and folder projects: clone ordering, config shape and failure messaging.

use super::super::test_support::prelude::*;
use super::{
    FolderProject, ProjectTarget, RepositoryProject, default_clone_destination,
    is_single_path_component, project_repository_problem,
};
const CLONE: &str = "/v1/hosts/host_1/repositories/clone";
const PROJ: &str = "/v1/projects";
const DIRS: &str = "/v1/hosts/host_1/directories";
fn repo(target: ProjectTarget) -> RepositoryProject {
    RepositoryProject {
        name: " Garden ".into(),
        icon: Some("🌱".into()),
        target,
        url: "https://github.com/org/app".into(),
        branch: "main".into(),
        destination: "~/app".into(),
    }
}
fn reason(err: SessionError) -> String {
    let SessionError::InvalidInput { reason } = err else {
        panic!("{err:?}")
    };
    reason
}

#[test]
fn repository_and_folder_projects_clone_and_validate() {
    let c = core_ok(CLONE, r#"{"object":"repository","path":"/Users/me/app"}"#);
    c.transport()
        .ok(PROJ, r#"{"id":"p9","object":"project","name":"Garden"}"#);
    let host = repo(ProjectTarget::Host {
        host_id: "host_1".into(),
    });
    let created = run(c.create_repository_project(&host)).unwrap();
    let sb_c = core_ok(PROJ, r#"{"id":"p9","object":"project","name":"Garden"}"#);
    let mut sb = repo(ProjectTarget::Sandbox {
        provider: Some("modal".into()),
    });
    (sb.branch, sb.icon) = (String::new(), None);
    run(sb_c.create_repository_project(&sb)).unwrap();
    let fail = core_queue(
        "POST",
        CLONE,
        [
            (
                409,
                r#"{"detail":"host clone failed: /Users/me/app already exists"}"#,
            ),
            (200, r#"{"object":"repository","path":"/Users/me/app"}"#),
        ],
    );
    fail.transport()
        .on("POST", PROJ, 409, r#"{"detail":"exists"}"#);
    let go = |r| reason(run(fail.create_repository_project(r)).unwrap_err());
    let (e1, e2) = (go(&host), go(&host));
    let fc = core_ok(PROJ, r#"{"id":"p9","object":"project","name":"Garden"}"#);
    fc.transport().queue(
        "POST",
        DIRS,
        [
            (200, r#"{"object":"directory","path":"/Users/me/Garden"}"#),
            (409, r#"{"detail":"directory already exists"}"#),
        ],
    );
    let folder = FolderProject {
        name: " Garden ".into(),
        icon: Some("🌱".into()),
        host_id: Some("host_1".into()),
        workspace: Some("/Users/me/garden".into()),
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
