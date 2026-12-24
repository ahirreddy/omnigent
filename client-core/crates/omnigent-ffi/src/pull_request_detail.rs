//! One pull request's live detail and the panel's changes to it, read and written through the
//! session's host.
//!
//! The decoding, status rule and error mapping are `omnigent_core::pull_request_detail`'s and
//! `omnigent_core::pull_request_edits`'.

use omnigent_core::pull_request_detail as core;
use omnigent_core::pull_request_detail::polling;
pub use omnigent_core::pull_request_detail::polling::PullRequestPolling;
pub use omnigent_core::pull_request_detail::{
    CheckBucket, CheckRun, PullRequestAccount, PullRequestAvailability, PullRequestBaseRemote,
    PullRequestCapabilities, PullRequestChecks, PullRequestComment, PullRequestCondition,
    PullRequestLabel, PullRequestPatch, PullRequestReviewer, PullRequestTimelineEvent, ReviewState,
    ReviewerKind, TimelineEventKind,
};
use omnigent_core::pull_request_edits as edits;
pub use omnigent_core::pull_request_edits::{
    MergeMethod, MergeOptions, PullRequestText, ReviewCandidate, ReviewerTarget,
};

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::pull_requests::{PullRequestStatus, SessionPullRequest};

#[path = "pull_request_changes.rs"]
pub mod changes;
#[path = "pull_request_reviews.rs"]
pub mod reviews;

/// The selected PR as the host read it.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct PullRequestDetail {
    /// The number.
    pub number: u64,
    /// The title.
    pub title: String,
    /// The page.
    pub url: String,
    /// Open, draft, merged or closed.
    pub status: PullRequestStatus,
    /// The status chip's condition.
    pub condition: PullRequestCondition,
    /// The author's login.
    pub author: Option<String>,
    /// The base branch.
    pub base_ref: Option<String>,
    /// The head branch.
    pub head_ref: Option<String>,
    /// The head commit a merge must match.
    pub head_sha: Option<String>,
    /// The base commit the diff is against.
    pub base_sha: Option<String>,
    /// Markdown description.
    pub body: Option<String>,
    /// CI.
    pub checks: PullRequestChecks,
    /// `false` when the account cannot read checks.
    pub checks_supported: bool,
    /// Conversation comments.
    pub comments: Vec<PullRequestComment>,
    /// Some comments could not be read.
    pub comments_partial: bool,
    /// Commits and force pushes, oldest first.
    pub timeline_events: Vec<PullRequestTimelineEvent>,
    /// Some commit and push history could not be read.
    pub timeline_partial: bool,
    /// Reviewers, when reported.
    pub reviewers: Option<Vec<PullRequestReviewer>>,
    /// Labels, when reported.
    pub labels: Option<Vec<PullRequestLabel>>,
    /// GitHub's `mergeStateStatus`.
    pub merge_state_status: Option<String>,
    /// The host reports a merge state, so the panel can merge.
    pub reports_merge_state: bool,
    /// Auto-merge's method, when it is on (for example `SQUASH`; empty when unknown).
    pub auto_merge_method: Option<String>,
    /// The web page of the source (possibly fork) repository, when known.
    #[uniffi(default)]
    pub head_repository_url: Option<String>,
}

impl From<core::PullRequestDetail> for PullRequestDetail {
    fn from(detail: core::PullRequestDetail) -> Self {
        Self {
            number: detail.number,
            title: detail.title,
            url: detail.url,
            status: detail.status,
            condition: detail.condition,
            author: detail.author,
            base_ref: detail.base_ref,
            head_ref: detail.head_ref,
            head_sha: detail.head_sha,
            base_sha: detail.base_sha,
            body: detail.body,
            checks: detail.checks,
            checks_supported: detail.checks_supported,
            comments: detail.comments,
            comments_partial: detail.comments_partial,
            timeline_events: detail.timeline_events,
            timeline_partial: detail.timeline_partial,
            reviewers: detail.reviewers,
            labels: detail.labels,
            merge_state_status: detail.merge_state_status,
            reports_merge_state: detail.reports_merge_state,
            auto_merge_method: detail
                .auto_merge
                .map(|auto| auto.merge_method.unwrap_or_default()),
            head_repository_url: detail.head_repository_url,
        }
    }
}

/// The session's linked PRs and the selected one's detail.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PullRequestInfo {
    /// Whether there is a PR to show, or why not.
    pub availability: PullRequestAvailability,
    /// The provider's name.
    pub provider_name: Option<String>,
    /// What precedes a PR number.
    pub number_prefix: String,
    /// The branch.
    pub branch: Option<String>,
    /// `owner/name`.
    pub repository: Option<String>,
    /// The base branch.
    pub base_ref: Option<String>,
    /// The PR the detail is for.
    pub selected_url: Option<String>,
    /// The host links and unlinks PRs.
    pub tracking_available: bool,
    /// The linked PRs.
    pub linked: Vec<SessionPullRequest>,
    /// Provider warnings.
    pub warnings: Vec<String>,
    /// What the panel can change.
    pub capabilities: PullRequestCapabilities,
    /// The selected PR.
    pub pull_request: Option<PullRequestDetail>,
    /// How often readers of this info re-read it.
    pub polling: PullRequestPolling,
    /// The provider's id (`github`, `gitlab`, `azure_devops`); `None` when none serves the
    /// workspace.
    #[uniffi(default)]
    pub provider: Option<String>,
    /// The accounts the provider's CLI is signed in as.
    #[uniffi(default)]
    pub accounts: Vec<PullRequestAccount>,
    /// The account the host reads and writes this PR as.
    #[uniffi(default)]
    pub selected_account: Option<String>,
    /// The host's authorized choices for the workspace's base.
    #[uniffi(default)]
    pub base_remotes: Vec<PullRequestBaseRemote>,
    /// What the provider calls a PR ("merge request"); `None` for "pull request".
    #[uniffi(default)]
    pub request_name: Option<String>,
    /// The workspace checkout's forge host, independent of the selected pull request.
    #[uniffi(default)]
    pub workspace_host: Option<String>,
}

/// The intervals before any info was read, or after a read failed with nothing shown.
#[uniffi::export]
#[must_use]
#[allow(
    clippy::missing_const_for_fn,
    reason = "UniFFI exports plain functions"
)]
pub fn pull_request_polling_without_info() -> PullRequestPolling {
    PullRequestPolling::WITHOUT_INFO
}

/// The composer's cadence over the linked PRs' statuses; `None` once all are settled.
#[uniffi::export]
#[must_use]
pub fn pull_request_linked_poll_ms(statuses: Vec<PullRequestStatus>) -> Option<u64> {
    polling::linked_poll_ms(statuses)
}

impl From<core::PullRequestInfo> for PullRequestInfo {
    fn from(info: core::PullRequestInfo) -> Self {
        Self {
            availability: info.availability,
            provider_name: info.provider_name,
            number_prefix: info.number_prefix,
            branch: info.branch,
            repository: info.repository,
            workspace_host: info.workspace_host,
            base_ref: info.base_ref,
            selected_url: info.selected_url,
            tracking_available: info.tracking_available,
            linked: info.linked,
            warnings: info.warnings,
            capabilities: info.capabilities,
            pull_request: info.pull_request.map(Into::into),
            polling: info.polling,
            provider: info.provider,
            accounts: info.accounts,
            selected_account: info.selected_account,
            base_remotes: info.base_remotes,
            request_name: info.request_name,
        }
    }
}

/// The labels a repository offers.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct RepositoryLabels {
    /// The labels.
    pub labels: Vec<PullRequestLabel>,
    /// There are more than the host lists.
    pub has_more: bool,
}

/// An uploaded description attachment.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct PullRequestAttachment {
    /// The address to embed.
    pub url: String,
    /// The name the provider stored.
    pub name: String,
    /// Its media type.
    pub content_type: String,
    /// The Markdown that embeds it.
    pub markdown: String,
}

/// Why a file of `content_type` and `size` bytes cannot be attached; `None` when it can.
#[uniffi::export]
#[must_use]
pub fn pull_request_attachment_problem(
    file_name: String,
    content_type: String,
    size: u64,
) -> Option<String> {
    edits::attachment_problem(&file_name, &content_type, size)
}

/// The users and teams a review can be requested from.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ReviewCandidates {
    /// Users, then teams.
    pub candidates: Vec<ReviewCandidate>,
    /// There are more than the host lists.
    pub has_more: bool,
}

impl From<edits::Capped<ReviewCandidate>> for ReviewCandidates {
    fn from(candidates: edits::Capped<ReviewCandidate>) -> Self {
        Self {
            candidates: candidates.items,
            has_more: candidates.has_more,
        }
    }
}

#[uniffi::export]
impl ClientCore {
    /// The session's linked PRs and the live detail of `pr_url` (the host's default when
    /// `None`), from the session's host.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, `Rejected` with the host's reason,
    /// `HostOffline` while the host is offline, the read errors and `MalformedResponse`.
    pub async fn pull_request_info(
        &self,
        session_id: String,
        pr_url: Option<String>,
    ) -> Result<PullRequestInfo, CoreError> {
        self.sessions()
            .pull_request_info(&session_id, pr_url.as_deref())
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Links the PR at `url` to the session.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput`, `Rejected` with the host's reason, and the write
    /// errors.
    pub async fn link_pull_request(
        &self,
        session_id: String,
        url: String,
    ) -> Result<PullRequestInfo, CoreError> {
        self.sessions()
            .link_pull_request(&session_id, &url)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Unlinks the PR at `url` from the session.
    ///
    /// # Errors
    ///
    /// As `link_pull_request`.
    pub async fn unlink_pull_request(
        &self,
        session_id: String,
        url: String,
    ) -> Result<PullRequestInfo, CoreError> {
        self.sessions()
            .unlink_pull_request(&session_id, &url)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// The labels `pr_url`'s repository offers.
    ///
    /// # Errors
    ///
    /// As `pull_request_info`.
    pub async fn pull_request_repository_labels(
        &self,
        session_id: String,
        pr_url: String,
    ) -> Result<RepositoryLabels, CoreError> {
        let labels = self
            .sessions()
            .pull_request_repository_labels(&session_id, &pr_url)
            .await
            .map_err(CoreError::from)?;
        Ok(RepositoryLabels {
            labels: labels.items,
            has_more: labels.has_more,
        })
    }

    /// Adds and removes labels on `pr_url`; answers its labels.
    ///
    /// # Errors
    ///
    /// As `link_pull_request`.
    pub async fn update_pull_request_labels(
        &self,
        session_id: String,
        pr_url: String,
        add: Vec<String>,
        remove: Vec<String>,
    ) -> Result<Vec<PullRequestLabel>, CoreError> {
        self.sessions()
            .update_pull_request_labels(&session_id, &pr_url, &add, &remove)
            .await
            .map_err(CoreError::from)
    }

    /// The users and teams a review of `pr_url` can be requested from.
    ///
    /// # Errors
    ///
    /// As `pull_request_info`.
    pub async fn pull_request_review_candidates(
        &self,
        session_id: String,
        pr_url: String,
    ) -> Result<ReviewCandidates, CoreError> {
        let candidates = self
            .sessions()
            .pull_request_review_candidates(&session_id, &pr_url)
            .await
            .map_err(CoreError::from)?;
        Ok(candidates.into())
    }

    /// Requests reviews from `add` and withdraws `remove`; answers the reviewers.
    ///
    /// # Errors
    ///
    /// As `link_pull_request`.
    pub async fn update_pull_request_reviewers(
        &self,
        session_id: String,
        pr_url: String,
        add: Vec<ReviewerTarget>,
        remove: Vec<ReviewerTarget>,
    ) -> Result<Vec<PullRequestReviewer>, CoreError> {
        self.sessions()
            .update_pull_request_reviewers(&session_id, &pr_url, &add, &remove)
            .await
            .map_err(CoreError::from)
    }

    /// The merge methods `pr_url`'s repository allows.
    ///
    /// # Errors
    ///
    /// As `pull_request_info`.
    pub async fn pull_request_merge_options(
        &self,
        session_id: String,
        pr_url: String,
    ) -> Result<MergeOptions, CoreError> {
        self.sessions()
            .pull_request_merge_options(&session_id, &pr_url)
            .await
            .map_err(CoreError::from)
    }

    /// Merges `pr_url`, only while its head is still `expected_head`.
    ///
    /// # Errors
    ///
    /// As `link_pull_request`.
    pub async fn merge_pull_request(
        &self,
        session_id: String,
        pr_url: String,
        method: MergeMethod,
        expected_head: String,
    ) -> Result<(), CoreError> {
        self.sessions()
            .merge_pull_request(&session_id, &pr_url, method, &expected_head)
            .await
            .map_err(CoreError::from)
    }

    /// Merges `pr_url` as `merge_pull_request` does, through the host's `merge-as` route as
    /// `account`.
    ///
    /// # Errors
    ///
    /// As `merge_pull_request`; `Rejected` saying so when the server or host can't merge as a
    /// chosen account.
    pub async fn merge_pull_request_as(
        &self,
        session_id: String,
        pr_url: String,
        method: MergeMethod,
        expected_head: String,
        account: String,
    ) -> Result<(), CoreError> {
        self.sessions()
            .merge_pull_request_as(&session_id, &pr_url, method, &expected_head, Some(&account))
            .await
            .map_err(CoreError::from)
    }

    /// Saves the provider account the host reads and writes the session's PRs as, for
    /// `pr_url`'s repository; answers the info read as that account.
    ///
    /// # Errors
    ///
    /// As `link_pull_request`.
    pub async fn set_pull_request_account(
        &self,
        session_id: String,
        pr_url: Option<String>,
        account: String,
    ) -> Result<PullRequestInfo, CoreError> {
        self.sessions()
            .set_pull_request_account(&session_id, pr_url.as_deref(), &account)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Saves a reported workspace remote as the provider's base.
    ///
    /// # Errors
    ///
    /// As the account preference, also refusing an unavailable or unconfirmed remote.
    pub async fn set_pull_request_base_remote(
        &self,
        session_id: String,
        remote: String,
        repository: String,
    ) -> Result<PullRequestInfo, CoreError> {
        self.sessions()
            .set_pull_request_base_remote(&session_id, &remote, &repository)
            .await
            .map(Into::into)
            .map_err(Into::into)
    }

    /// Turns off `pr_url`'s auto-merge.
    ///
    /// # Errors
    ///
    /// As `link_pull_request`.
    pub async fn disable_pull_request_auto_merge(
        &self,
        session_id: String,
        pr_url: String,
    ) -> Result<(), CoreError> {
        self.sessions()
            .disable_pull_request_auto_merge(&session_id, &pr_url)
            .await
            .map_err(CoreError::from)
    }

    /// Replaces `pr_url`'s title and/or description; `None` keeps one.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput` for a blank title or nothing to change, and as
    /// `link_pull_request`.
    pub async fn update_pull_request_details(
        &self,
        session_id: String,
        pr_url: String,
        title: Option<String>,
        body: Option<String>,
    ) -> Result<PullRequestText, CoreError> {
        self.sessions()
            .update_pull_request_details(&session_id, &pr_url, title.as_deref(), body.as_deref())
            .await
            .map_err(CoreError::from)
    }

    /// Uploads an image or video for `pr_url`'s description.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidInput` for a file of the wrong type or size, and as
    /// `link_pull_request`.
    pub async fn upload_pull_request_attachment(
        &self,
        session_id: String,
        pr_url: String,
        file_name: String,
        content_type: String,
        bytes: Vec<u8>,
    ) -> Result<PullRequestAttachment, CoreError> {
        let boundary = self.multipart_boundary()?;
        let attachment = self
            .sessions()
            .upload_pull_request_attachment(
                &session_id,
                &pr_url,
                &file_name,
                &content_type,
                &bytes,
                &boundary,
            )
            .await
            .map_err(CoreError::from)?;
        Ok(PullRequestAttachment {
            markdown: attachment.markdown(&file_name),
            url: attachment.url,
            name: attachment.name,
            content_type: attachment.content_type,
        })
    }

    /// Posts a conversation comment on `pr_url`.
    ///
    /// # Errors
    ///
    /// As `link_pull_request`.
    pub async fn post_pull_request_comment(
        &self,
        session_id: String,
        pr_url: String,
        body: String,
    ) -> Result<PullRequestComment, CoreError> {
        self.sessions()
            .post_pull_request_comment(&session_id, &pr_url, &body)
            .await
            .map_err(CoreError::from)
    }
}
