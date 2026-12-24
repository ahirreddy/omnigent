//! The right panel's server reads: stored pull requests and the panel features.
//!
//! The decoding and status rules are `omnigent_core::pull_requests`'s.

pub use omnigent_core::pull_requests::{
    PanelFeatures, PullRequestStatus, SessionPullRequest, SessionPullRequests,
};

use crate::client::ClientCore;
use crate::errors::CoreError;

#[uniffi::export]
impl ClientCore {
    /// What the server's right panel can offer (`GET /v1/info`).
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn panel_features(&self) -> Result<PanelFeatures, CoreError> {
        self.sessions()
            .panel_features()
            .await
            .map_err(CoreError::from)
    }

    /// The host workspace methods this account can use for the new pull request page.
    /// An empty list selects the classic page.
    ///
    /// # Errors
    ///
    /// A connection, host, identifier, or response error.
    pub async fn pull_request_host_methods(
        &self,
        session_id: String,
    ) -> Result<Vec<String>, CoreError> {
        self.sessions()
            .pull_request_host_methods(&session_id)
            .await
            .map_err(CoreError::from)
    }

    /// Reads a protected Markdown attachment through the granted session host. A not-found
    /// response returns `None` so the caller can try the public attachment anonymously.
    ///
    /// # Errors
    ///
    /// Returns the connection, host, or attachment validation error.
    pub async fn read_pull_request_image(
        &self,
        session_id: String,
        pr_url: String,
        image_url: String,
    ) -> Result<Option<Vec<u8>>, CoreError> {
        match self
            .sessions()
            .read_pull_request_image(&session_id, &pr_url, &image_url)
            .await
        {
            Ok(bytes) => Ok(Some(bytes)),
            Err(omnigent_core::SessionError::HttpStatus { status: 404 }) => Ok(None),
            Err(error) => Err(CoreError::from(error)),
        }
    }

    /// Every pull request linked to `session_id`, from the server; it answers while the host is
    /// offline. Check `PanelFeatures::pull_requests` first.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors, `InvalidPagination` and
    /// `MalformedResponse`.
    pub async fn session_pull_requests(
        &self,
        session_id: String,
    ) -> Result<SessionPullRequests, CoreError> {
        self.sessions()
            .session_pull_requests(&session_id)
            .await
            .map_err(CoreError::from)
    }

    /// Unlinks `url` from `session_id` on the server, which answers while the host is offline.
    /// Check `PanelFeatures::pull_requests` first.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier` and the write errors.
    pub async fn unlink_session_pull_request(
        &self,
        session_id: String,
        url: String,
    ) -> Result<(), CoreError> {
        self.sessions()
            .unlink_session_pull_request(&session_id, &url)
            .await
            .map_err(CoreError::from)
    }
}
