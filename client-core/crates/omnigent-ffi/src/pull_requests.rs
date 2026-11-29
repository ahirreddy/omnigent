//! The right panel's server reads: stored pull requests and the panel features.
//!
//! The decoding and status rules are `omnigent_core::pull_requests`'s.

use omnigent_core::pull_requests as core;

use crate::client::ClientCore;
use crate::errors::CoreError;

/// What the server's right panel can offer. Missing fields mean unsupported.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Record)]
pub struct PanelFeatures {
    /// The session workspace can be searched by content.
    pub content_search: bool,
    /// The server stores each session's linked pull requests.
    pub pull_requests: bool,
    /// Whether this server enables the host-backed pull request page.
    #[uniffi(default = false)]
    pub host_pull_requests: bool,
    /// Session comments can carry a pull request's diff coordinates (local review comments).
    #[uniffi(default)]
    pub comment_anchors: bool,
    /// The server keeps session journals, whose plans the Tasks tab shows (`features.workflows`
    /// and `session_journal`).
    #[uniffi(default = false)]
    pub session_journal: bool,
    /// Session agents may drive the owner's browser (`features.agent_browser_devtools`).
    #[uniffi(default = false)]
    pub agent_browser_devtools: bool,
}

impl From<core::PanelFeatures> for PanelFeatures {
    fn from(features: core::PanelFeatures) -> Self {
        Self {
            content_search: features.content_search,
            pull_requests: features.pull_requests,
            host_pull_requests: features.host_pull_requests,
            comment_anchors: features.comment_anchors,
            session_journal: features.session_journal,
            agent_browser_devtools: features.agent_browser_devtools,
        }
    }
}

/// Where a linked pull request stands.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum PullRequestStatus {
    /// Open and ready for review.
    Open,
    /// Open as a draft.
    Draft,
    /// Merged.
    Merged,
    /// Closed without merging.
    Closed,
    /// Not fetched yet, or a state this client does not know.
    Unknown,
}

impl From<core::PullRequestStatus> for PullRequestStatus {
    fn from(status: core::PullRequestStatus) -> Self {
        match status {
            core::PullRequestStatus::Open => Self::Open,
            core::PullRequestStatus::Draft => Self::Draft,
            core::PullRequestStatus::Merged => Self::Merged,
            core::PullRequestStatus::Closed => Self::Closed,
            core::PullRequestStatus::Unknown => Self::Unknown,
        }
    }
}

impl From<PullRequestStatus> for core::PullRequestStatus {
    fn from(status: PullRequestStatus) -> Self {
        match status {
            PullRequestStatus::Open => Self::Open,
            PullRequestStatus::Draft => Self::Draft,
            PullRequestStatus::Merged => Self::Merged,
            PullRequestStatus::Closed => Self::Closed,
            PullRequestStatus::Unknown => Self::Unknown,
        }
    }
}

/// A pull request linked to a session, as the server stores it.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SessionPullRequest {
    /// The PR page; unique within the session.
    pub url: String,
    /// The forge host, for example `github.com`.
    pub host: String,
    /// The base repository, `owner/name`.
    pub repository: String,
    /// The PR number.
    pub number: u64,
    /// The title the host last looked up.
    pub title: Option<String>,
    /// How the PR joined the session: `created`, `worked_on`, `attached` or `inferred`.
    pub relationship: String,
    /// The git provider's display name ("GitHub"), when known.
    pub provider_name: Option<String>,
    /// What precedes the number: `#`, or `!` for a GitLab merge request.
    #[uniffi(default = "#")]
    pub number_prefix: String,
    /// Whether this provider uses a bare hash as a pull request reference in prose.
    #[uniffi(default = true)]
    pub hash_references: bool,
    /// Where it stands.
    pub status: PullRequestStatus,
    /// Epoch seconds of the fetch that read the state.
    pub state_checked_at: Option<f64>,
    /// The git provider's id (`github`, `gitlab`, `azure_devops`).
    #[uniffi(default)]
    pub provider: String,
    /// What the provider calls a PR ("merge request"), when the server says.
    #[uniffi(default)]
    pub request_name: Option<String>,
}

impl From<core::SessionPullRequest> for SessionPullRequest {
    fn from(pr: core::SessionPullRequest) -> Self {
        Self {
            url: pr.url,
            host: pr.host,
            repository: pr.repository,
            number: pr.number,
            title: pr.title,
            relationship: pr.relationship,
            provider_name: pr.provider_name,
            number_prefix: pr.number_prefix,
            hash_references: pr.hash_references,
            status: pr.status.into(),
            state_checked_at: pr.state_checked_at,
            provider: pr.provider,
            request_name: pr.request_name,
        }
    }
}

/// A session's linked pull requests, in the server's display order.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SessionPullRequests {
    /// The pull requests.
    pub pull_requests: Vec<SessionPullRequest>,
    /// Whether the server has imported the session's PRs from its host; until then an empty
    /// list means "not known yet".
    pub synced: bool,
}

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
            .map(Into::into)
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
        let list = self
            .sessions()
            .session_pull_requests(&session_id)
            .await
            .map_err(CoreError::from)?;
        Ok(SessionPullRequests {
            pull_requests: list.pull_requests.into_iter().map(Into::into).collect(),
            synced: list.synced,
        })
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
