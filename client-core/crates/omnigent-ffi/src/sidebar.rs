//! The sidebar's ordering and environment line: drag a pin into a slot, save the project
//! order, and name where each session runs; and a project's settings and icon.

use omnigent_core::creation as core_creation;
use omnigent_core::project_settings as core_settings;
pub use omnigent_core::project_settings::{ProjectSettings, ProjectSortMode};
use omnigent_core::session_environment as environment;
pub use omnigent_core::session_environment::SessionEnvironment;

use crate::client::ClientCore;
use crate::creation::CreationHost;
use crate::errors::CoreError;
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
    let hosts: Vec<core_creation::CreationHost> = hosts.into_iter().map(Into::into).collect();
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

#[uniffi::export]
impl ClientCore {
    /// The stored new-session defaults of `project` (none for a label-only project).
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn project_settings(
        &self,
        project: ProjectSummary,
    ) -> Result<ProjectSettings, CoreError> {
        self.sessions()
            .project_settings(&project)
            .await
            .map_err(CoreError::from)
    }

    /// Saves `settings` as `project`'s defaults, keeping other stored keys; the worktree choice
    /// is stored only when it differs from `always_use_worktree`. Returns the project with its
    /// id (a label-only one is promoted).
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the promotion's, read and write errors.
    pub async fn save_project_settings(
        &self,
        project: ProjectSummary,
        settings: ProjectSettings,
        always_use_worktree: bool,
    ) -> Result<ProjectSummary, CoreError> {
        self.sessions()
            .save_project_settings(&project, &settings, always_use_worktree)
            .await
            .map_err(CoreError::from)
    }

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

    /// Sets or clears `project`'s emoji icon.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the promotion's, read and write errors.
    pub async fn set_project_icon(
        &self,
        project: ProjectSummary,
        icon: Option<String>,
    ) -> Result<ProjectSummary, CoreError> {
        self.sessions()
            .set_project_icon(&project, icon.as_deref())
            .await
            .map_err(CoreError::from)
    }

    /// How projects are sorted.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn project_sort_mode(&self) -> Result<ProjectSortMode, CoreError> {
        self.sessions()
            .project_sort_mode()
            .await
            .map_err(CoreError::from)
    }

    /// Drops the saved project order, so projects sort by name again.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the write errors.
    pub async fn sort_projects_alphabetically(&self) -> Result<(), CoreError> {
        self.sessions()
            .sort_projects_alphabetically()
            .await
            .map_err(CoreError::from)
    }

    /// Moves `session_id` into `target_id`'s slot of the Pinned section, pinning it when it is
    /// not pinned yet (the web's drag onto a pinned row). It answers once the rows it changed,
    /// or put back, are published.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `ReadOnly` without view permission; the read and write errors.
    pub async fn move_pin(&self, session_id: String, target_id: String) -> Result<(), CoreError> {
        let moved = self
            .sessions()
            .move_pin(&session_id, &target_id, self.unix_ms())
            .await;
        self.events_published().await;
        moved.map_err(CoreError::from)
    }

    /// Moves `session_id` into the nest of `destination_id`, or out of its nest with `None`
    /// (servers that report `session_nest_moves`). It answers once the moved row and the
    /// members of both nests read again are published.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` before any write; `ReadOnly` for a session
    /// the caller doesn't own; the write errors.
    pub async fn move_to_nest(
        &self,
        session_id: String,
        destination_id: Option<String>,
    ) -> Result<(), CoreError> {
        let moved = self
            .sessions()
            .move_to_nest(&session_id, destination_id.as_deref())
            .await;
        self.events_published().await;
        moved.map(|_| ()).map_err(CoreError::from)
    }

    /// Puts the pinned sessions named in `session_ids` into that order, in the slots they hold
    /// now; pins that are not named keep their place. It answers once the rows it changed, or
    /// put back, are published.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `ReadOnly` without view permission; the write errors.
    pub async fn set_pin_order(&self, session_ids: Vec<String>) -> Result<(), CoreError> {
        let ordered = self
            .sessions()
            .set_pin_order(&session_ids, self.unix_ms())
            .await;
        self.events_published().await;
        ordered.map_err(CoreError::from)
    }

    /// Saves `projects` as the caller's project order, promoting label-only ones; returns them
    /// with their ids. It answers once the rows a promotion re-filed are published.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the promotion's and the write's errors.
    pub async fn save_project_order(
        &self,
        projects: Vec<ProjectSummary>,
    ) -> Result<Vec<ProjectSummary>, CoreError> {
        let saved = self.sessions().save_project_order(&projects).await;
        self.events_published().await;
        saved.map_err(CoreError::from)
    }

    /// The server's hosts.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn hosts(&self) -> Result<Vec<CreationHost>, CoreError> {
        self.sessions()
            .hosts()
            .await
            .map(|hosts| hosts.into_iter().map(Into::into).collect())
            .map_err(CoreError::from)
    }
}
