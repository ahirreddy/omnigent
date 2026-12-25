//! Repository and folder projects: clone ordering, config shape and failure messaging.

use serde_json::Value;

use super::super::SessionError;
use super::super::test_support::{RouteTransport, connected, core_ok, json_str, run};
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
    let t = RouteTransport::local();
    t.ok(CLONE, r#"{"object":"repository","path":"/Users/me/app"}"#)
        .ok(PROJ, r#"{"id":"p9","object":"project","name":"Garden"}"#);
    let c = connected(t);
    let host = repo(ProjectTarget::Host {
        host_id: "host_1".into(),
    });
    assert_eq!(
        run(c.create_repository_project(&host)).unwrap().name,
        "Garden"
    );
    assert_eq!(c.transport().write_paths(), [CLONE, PROJ]);
    let want = r#"[{"url":"https://github.com/org/app","branch":"main","path":"~/app"},{"name":"Garden","config":{"icon":"🌱","host_id":"host_1","workspace":"/Users/me/app","repository":{"url":"https://github.com/org/app","branch":"main"}}}]"#;
    assert_eq!(Value::Array(c.transport().write_bodies()), json_str(want));

    let sb_c = core_ok(PROJ, r#"{"id":"p9","object":"project","name":"Garden"}"#);
    let mut sb = repo(ProjectTarget::Sandbox {
        provider: Some("modal".into()),
    });
    (sb.branch, sb.icon) = (String::new(), None);
    run(sb_c.create_repository_project(&sb)).unwrap();
    let want_sb = r#"{"name":"Garden","config":{"host_id":"__sandbox__","sandbox_provider":"modal","repository":{"url":"https://github.com/org/app"}}}"#;
    assert_eq!(sb_c.transport().last_body(), json_str(want_sb));

    let t = RouteTransport::local();
    t.queue(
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
    t.on("POST", PROJ, 409, r#"{"detail":"exists"}"#);
    let fail = connected(t);
    let go = |r| reason(run(fail.create_repository_project(r)).unwrap_err());
    assert!(go(&host).starts_with("That destination already exists."));
    assert!(go(&host).contains("/Users/me/app"));

    let t = RouteTransport::local();
    t.ok(PROJ, r#"{"id":"p9","object":"project","name":"Garden"}"#);
    t.queue(
        "POST",
        DIRS,
        [
            (200, r#"{"object":"directory","path":"/Users/me/Garden"}"#),
            (409, r#"{"detail":"directory already exists"}"#),
        ],
    );
    let c = connected(t);
    let folder = FolderProject {
        name: " Garden ".into(),
        icon: Some("🌱".into()),
        host_id: Some("host_1".into()),
        workspace: Some("/Users/me/garden".into()),
    };
    run(c.create_folder_project(&folder)).unwrap();
    assert_eq!(
        run(c.create_project_folder("host_1", " Garden ")).unwrap(),
        "/Users/me/Garden"
    );
    assert!(reason(run(c.create_project_folder("host_1", "a/b")).unwrap_err()).contains("slashes"));
    assert!(
        reason(run(c.create_project_folder("host_1", "Garden")).unwrap_err()).contains("exists")
    );
    assert!(project_repository_problem("git@github.com:org/app.git", "").is_none());
    assert!(project_repository_problem("https://github.com/org/app", "bad branch").is_some());
    assert_eq!(
        default_clone_destination("https://github.com/org/app.git").as_deref(),
        Some("~/app")
    );
    assert!(is_single_path_component("Garden 2") && !is_single_path_component(".."));
}
