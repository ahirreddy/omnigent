//! A new project from a repository (cloned onto a host, or saved for a sandbox) or from a folder
//! on a host. The rules are `omnigent_core::project_repository`.

pub use omnigent_core::project_repository::{
    FolderProject as FolderProjectRequest, ProjectTarget as ProjectRunTarget,
    RepositoryProject as RepositoryProjectRequest,
};

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::sessions::ProjectSummary;

#[uniffi::export]
impl ClientCore {
    /// Makes a project from a repository: clones it onto a host first (a sandbox prepares it
    /// per session), then creates the project with the repository in its config.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: kind `InvalidInput` with the words to show for a bad input, a
    /// failed clone or a refused create.
    pub async fn create_repository_project(
        &self,
        request: RepositoryProjectRequest,
    ) -> Result<ProjectSummary, CoreError> {
        let created = self
            .sessions()
            .create_repository_project(&request)
            .await
            .map_err(CoreError::from);
        self.events_published().await;
        created
    }

    /// Creates the folder `~/<name>` on `host_id` for a new project and returns its path.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: kind `InvalidInput` with the words to show.
    pub async fn create_project_folder(
        &self,
        host_id: String,
        name: String,
    ) -> Result<String, CoreError> {
        self.sessions()
            .create_project_folder(&host_id, &name)
            .await
            .map_err(CoreError::from)
    }

    /// Makes a project whose sessions start on a host, in a working directory when given.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: kind `InvalidInput` with the words to show.
    pub async fn create_folder_project(
        &self,
        request: FolderProjectRequest,
    ) -> Result<ProjectSummary, CoreError> {
        let created = self
            .sessions()
            .create_folder_project(&request)
            .await
            .map_err(CoreError::from);
        self.events_published().await;
        created
    }
}
