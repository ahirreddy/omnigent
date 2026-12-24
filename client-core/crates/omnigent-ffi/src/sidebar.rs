//! The sidebar's ordering and environment line: drag a pin into a slot, save the project
//! order, and name where each session runs; and a project's settings and icon.

use omnigent_core::creation as core_creation;
pub use omnigent_core::project_repository::{
    FolderProject as FolderProjectRequest, ProjectTarget as ProjectRunTarget,
    RepositoryProject as RepositoryProjectRequest,
};
use omnigent_core::project_settings as core_settings;
pub use omnigent_core::project_settings::{ProjectSettings, ProjectSortMode};
use omnigent_core::session_environment as environment;
pub use omnigent_core::session_environment::SessionEnvironment;

use crate::client::ClientCore;
use crate::creation::CreationHost;
use crate::errors::CoreError;
use crate::macros::{map_vec, session_methods};
use crate::sessions::ProjectSummary;

/// One host's environment.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct HostEnvironment {
    /// The host id.
    pub host_id: String,
    /// Where a session on it runs.
    pub environment: SessionEnvironment,
}

/// The environment of a session on each of `hosts` of the server at `server_url`.
///
/// A session with no host runs on the local machine, and one on an unlisted host is remote. This
/// device's host is `this_machine_host_id` when known, else the only online machine of a local server.
#[must_use]
#[uniffi::export]
pub fn host_environments(
    hosts: Vec<CreationHost>,
    server_url: String,
    this_machine_host_id: Option<String>,
) -> Vec<HostEnvironment> {
    let hosts: Vec<core_creation::CreationHost> = map_vec(hosts);
    let this_machine = environment::this_machine_host_id(
        this_machine_host_id.as_deref(),
        environment::server_is_local(&server_url),
        &hosts,
    );
    hosts
        .iter()
        .map(|host| HostEnvironment {
            host_id: host.host_id.clone(),
            environment: environment::session_environment(
                Some(&host.host_id),
                &hosts,
                this_machine,
            ),
        })
        .collect()
}

/// The host choice that makes a project's sessions start in a managed sandbox.
#[must_use]
#[uniffi::export]
pub fn project_sandbox_host_choice() -> String {
    core_settings::SANDBOX_HOST_CHOICE.to_owned()
}

session_methods! {
    /// The stored new-session defaults of `project` (none for a label-only project).
    async fn project_settings(project: ProjectSummary) -> ProjectSettings
        => |s| s.project_settings(&project);
    /// Saves `settings` as `project`'s defaults, keeping other stored keys.
    async fn save_project_settings(
        project: ProjectSummary,
        settings: ProjectSettings,
        always_use_worktree: bool,
    ) -> ProjectSummary
        => |s| s.save_project_settings(&project, &settings, always_use_worktree);
    /// Sets or clears `project`'s emoji icon.
    async fn set_project_icon(project: ProjectSummary, icon: Option<String>) -> ProjectSummary
        => |s| s.set_project_icon(&project, icon.as_deref());
    /// How projects are sorted.
    async fn project_sort_mode() -> ProjectSortMode
        => |s| s.project_sort_mode();
    /// Drops the saved project order, so projects sort by name again.
    async fn sort_projects_alphabetically() -> ()
        => |s| s.sort_projects_alphabetically();
    /// Moves `session_id` into `target_id`'s slot of the Pinned section.
    async fn move_pin(session_id: String, target_id: String) -> ()
        => publish |this, s| s.move_pin(&session_id, &target_id, this.unix_ms());
    /// Moves `session_id` into the nest of `destination_id`, or out of its nest with `None`.
    async fn move_to_nest(session_id: String, destination_id: Option<String>) -> ()
        => publish unit |_this, s| s.move_to_nest(&session_id, destination_id.as_deref());
    /// Puts the pinned sessions named in `session_ids` into that order.
    async fn set_pin_order(session_ids: Vec<String>) -> ()
        => publish |this, s| s.set_pin_order(&session_ids, this.unix_ms());
    /// Saves `projects` as the caller's project order, promoting label-only ones.
    async fn save_project_order(projects: Vec<ProjectSummary>) -> Vec<ProjectSummary>
        => publish |_this, s| s.save_project_order(&projects);
    /// The server's hosts.
    async fn hosts() -> Vec<CreationHost>
        => vec |s| s.hosts();
    /// Makes a project from a repository: clones it onto a host first, then creates the project.
    async fn create_repository_project(request: RepositoryProjectRequest) -> ProjectSummary
        => publish |_this, s| s.create_repository_project(&request);
    /// Creates the folder `~/<name>` on `host_id` for a new project and returns its path.
    async fn create_project_folder(host_id: String, name: String) -> String
        => |s| s.create_project_folder(&host_id, &name);
    /// Makes a project whose sessions start on a host, in a working directory when given.
    async fn create_folder_project(request: FolderProjectRequest) -> ProjectSummary
        => publish |_this, s| s.create_folder_project(&request);
}

#[uniffi::export]
impl ClientCore {
    /// Saves the viewer's project mute without changing its other settings.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the promotion's, read and write errors.
    pub async fn set_project_muted(
        &self,
        project: ProjectSummary,
        muted: bool,
    ) -> Result<ProjectSummary, CoreError> {
        let project = self.sessions().set_project_muted(&project, muted).await?;
        self.post(crate::engine::Msg::List(
            crate::list_driver::ListMsg::RefreshProjects,
        ));
        Ok(project)
    }
}
