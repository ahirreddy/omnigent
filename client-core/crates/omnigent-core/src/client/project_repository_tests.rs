//! Repository and folder projects: clone ordering, config shape and failure messaging.

use futures::executor::block_on;
use serde_json::json;

use super::super::SessionError;
use super::super::test_support::{Reply, RouteTransport, connected, path_of};
use super::{
    FolderProject, ProjectTarget, RepositoryProject, default_clone_destination,
    is_single_path_component, project_repository_problem,
};

fn request(target: ProjectTarget) -> RepositoryProject {
    RepositoryProject {
        name: " Garden ".into(),
        icon: Some("🌱".into()),
        target,
        url: "https://github.com/org/app".into(),
        branch: "main".into(),
        destination: "~/app".into(),
    }
}

fn reason(error: SessionError) -> String {
    match error {
        SessionError::InvalidInput { reason } => reason,
        other => panic!("unexpected {other:?}"),
    }
}

#[test]
fn repository_project_clones_for_host_and_saves_directly_for_sandbox() {
    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/hosts/host_1/repositories/clone",
        r#"{"object":"repository","path":"/Users/me/app"}"#,
    );
    core.transport().ok(
        "/v1/projects",
        r#"{"id":"p9","object":"project","name":"Garden","created_at":1,"updated_at":1}"#,
    );
    let project = block_on(
        core.create_repository_project(&request(ProjectTarget::Host {
            host_id: "host_1".into(),
        })),
    )
    .unwrap();
    assert_eq!(project.name, "Garden");
    assert_eq!(
        core.transport()
            .writes()
            .iter()
            .map(path_of)
            .collect::<Vec<_>>(),
        ["/v1/hosts/host_1/repositories/clone", "/v1/projects"]
    );
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"url": "https://github.com/org/app", "branch": "main", "path": "~/app"}),
            json!({"name": "Garden", "config": {
                "icon": "🌱", "host_id": "host_1", "workspace": "/Users/me/app",
                "repository": {"url": "https://github.com/org/app", "branch": "main"}}}),
        ]
    );

    let sandbox_core = connected(RouteTransport::local());
    sandbox_core.transport().ok(
        "/v1/projects",
        r#"{"id":"p9","object":"project","name":"Garden"}"#,
    );
    let mut sandbox = request(ProjectTarget::Sandbox {
        provider: Some("modal".into()),
    });
    sandbox.branch = String::new();
    sandbox.icon = None;
    block_on(sandbox_core.create_repository_project(&sandbox)).unwrap();
    assert_eq!(
        sandbox_core.transport().write_bodies(),
        [
            json!({"name": "Garden", "config": {"host_id": "__sandbox__", "sandbox_provider": "modal",
            "repository": {"url": "https://github.com/org/app"}}})
        ]
    );
}

#[test]
fn repository_project_failures_stop_early_or_name_checkout() {
    let core = connected(RouteTransport::local());
    let mut bad = request(ProjectTarget::Host {
        host_id: "host_1".into(),
    });
    bad.url = "not a url".into();
    assert!(reason(block_on(core.create_repository_project(&bad)).unwrap_err()).contains("URL"));
    assert_eq!(core.transport().writes(), []);

    core.transport().enqueue(
        "POST",
        "/v1/hosts/host_1/repositories/clone",
        vec![
            Reply::json(
                409,
                r#"{"detail":"host clone failed: /Users/me/app already exists"}"#,
            ),
            Reply::json(200, r#"{"object":"repository","path":"/Users/me/app"}"#),
        ],
    );
    core.transport().respond(
        Some("POST"),
        "/v1/projects",
        None,
        Reply::json(409, r#"{"detail":"exists"}"#),
    );
    let host = request(ProjectTarget::Host {
        host_id: "host_1".into(),
    });
    assert!(
        reason(block_on(core.create_repository_project(&host)).unwrap_err())
            .starts_with("That destination already exists.")
    );
    assert!(
        core.transport()
            .writes()
            .iter()
            .all(|req| path_of(req) != "/v1/projects")
    );
    assert!(
        reason(block_on(core.create_repository_project(&host)).unwrap_err())
            .contains("/Users/me/app")
    );
}

#[test]
fn folder_projects_directory_creation_and_validation() {
    let core = connected(RouteTransport::local());
    core.transport().ok(
        "/v1/projects",
        r#"{"id":"p9","object":"project","name":"Garden"}"#,
    );
    core.transport().enqueue(
        "POST",
        "/v1/hosts/host_1/directories",
        vec![
            Reply::json(200, r#"{"object":"directory","path":"/Users/me/Garden"}"#),
            Reply::json(409, r#"{"detail":"directory already exists"}"#),
        ],
    );
    let mut folder = FolderProject {
        name: " Garden ".into(),
        icon: Some("🌱".into()),
        host_id: Some("host_1".into()),
        workspace: Some("/Users/me/garden".into()),
    };
    block_on(core.create_folder_project(&folder)).unwrap();
    folder.host_id = None;
    folder.workspace = None;
    folder.icon = None;
    block_on(core.create_folder_project(&folder)).unwrap();
    assert_eq!(
        block_on(core.create_project_folder("host_1", " Garden ")).unwrap(),
        "/Users/me/Garden"
    );
    assert_eq!(
        core.transport().write_bodies(),
        [
            json!({"name": "Garden", "config": {"icon": "🌱", "host_id": "host_1", "workspace": "/Users/me/garden"}}),
            json!({"name": "Garden"}),
            json!({"path": "~/Garden"}),
        ]
    );
    assert!(
        reason(block_on(core.create_project_folder("host_1", "a/b")).unwrap_err())
            .contains("slashes")
    );
    assert!(
        reason(block_on(core.create_project_folder("host_1", "Garden")).unwrap_err())
            .contains("already exists")
    );
    assert!(project_repository_problem("git@github.com:org/app.git", "").is_none());
    assert!(
        project_repository_problem("", "main").is_some()
            && project_repository_problem("https://github.com/org/app", "bad branch").is_some()
    );
    assert_eq!(
        default_clone_destination("https://github.com/org/app.git").as_deref(),
        Some("~/app")
    );
    assert!(is_single_path_component("Garden 2") && !is_single_path_component(".."));
}
