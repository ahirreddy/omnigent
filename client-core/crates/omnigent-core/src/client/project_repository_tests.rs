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
        panic!("unexpected {err:?}")
    };
    reason
}

#[test]
fn repository_project_clone_sandbox_and_failure_paths() {
    let t = RouteTransport::local();
    t.ok(CLONE, r#"{"object":"repository","path":"/Users/me/app"}"#);
    t.ok(
        PROJ,
        r#"{"id":"p9","object":"project","name":"Garden","created_at":1,"updated_at":1}"#,
    );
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
    let replies = [
        (
            409,
            r#"{"detail":"host clone failed: /Users/me/app already exists"}"#,
        ),
        (200, r#"{"object":"repository","path":"/Users/me/app"}"#),
    ];
    t.queue("POST", CLONE, replies)
        .on("POST", PROJ, 409, r#"{"detail":"exists"}"#);
    let fail = connected(t);
    let go = |r| reason(run(fail.create_repository_project(r)).unwrap_err());
    let bad = RepositoryProject {
        url: "not a url".into(),
        ..host.clone()
    };
    assert!(go(&bad).contains("URL"));
    assert_eq!(fail.transport().writes(), []);
    assert!(go(&host).starts_with("That destination already exists."));
    assert!(!fail.transport().write_paths().iter().any(|p| p == PROJ));
    assert!(go(&host).contains("/Users/me/app"));
}

#[test]
fn folder_projects_directory_creation_and_validation() {
    let t = RouteTransport::local();
    t.ok(PROJ, r#"{"id":"p9","object":"project","name":"Garden"}"#);
    let replies = [
        (200, r#"{"object":"directory","path":"/Users/me/Garden"}"#),
        (409, r#"{"detail":"directory already exists"}"#),
    ];
    t.queue("POST", DIRS, replies);
    let c = connected(t);
    let mut folder = FolderProject {
        name: " Garden ".into(),
        icon: Some("🌱".into()),
        host_id: Some("host_1".into()),
        workspace: Some("/Users/me/garden".into()),
    };
    run(c.create_folder_project(&folder)).unwrap();
    (folder.host_id, folder.workspace, folder.icon) = (None, None, None);
    run(c.create_folder_project(&folder)).unwrap();
    let mk = |n| run(c.create_project_folder("host_1", n));
    assert_eq!(mk(" Garden ").unwrap(), "/Users/me/Garden");
    let want = r#"[{"name":"Garden","config":{"icon":"🌱","host_id":"host_1","workspace":"/Users/me/garden"}},{"name":"Garden"},{"path":"~/Garden"}]"#;
    assert_eq!(Value::Array(c.transport().write_bodies()), json_str(want));
    assert!(reason(mk("a/b").unwrap_err()).contains("slashes"));
    assert!(reason(mk("Garden").unwrap_err()).contains("already exists"));
    assert!(project_repository_problem("git@github.com:org/app.git", "").is_none());
    assert!(project_repository_problem("", "main").is_some());
    assert!(project_repository_problem("https://github.com/org/app", "bad branch").is_some());
    assert_eq!(
        default_clone_destination("https://github.com/org/app.git").as_deref(),
        Some("~/app")
    );
    assert!(is_single_path_component("Garden 2") && !is_single_path_component(".."));
}
