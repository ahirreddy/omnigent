//! One pull request's live detail and the panel's changes to it, read and written through the
//! session's host.
//!
//! The decoding, status rule and error mapping are `omnigent_core::pull_request_detail`'s and
//! `omnigent_core::pull_request_edits`'.

pub use omnigent_core::pending_pull_request_review::{
    Change as PendingReviewChange, Draft as PendingReviewDraft, Event as PendingReviewEvent,
    Page as PendingReviewPage, Review as PendingReviewSummary,
};
use omnigent_core::pull_request_detail as core;
use omnigent_core::pull_request_detail::changes as pr_changes;
pub use omnigent_core::pull_request_detail::changes::{
    ChangedFile as PullRequestChangedFile, ChangedFileStatus as PullRequestFileStatus,
    CommitHeadOf, PullRequestChanges, PullRequestCommit, PullRequestCommits,
    PullRequestFileContents,
};
use omnigent_core::pull_request_detail::polling;
pub use omnigent_core::pull_request_detail::polling::PullRequestPolling;
pub use omnigent_core::pull_request_detail::reviews::{
    ReviewAnchor, ReviewComment, ReviewCommentPage, ReviewSide, ReviewThread, ReviewThreadsPage,
    review_comment_problem,
};
pub use omnigent_core::pull_request_detail::{
    CheckBucket, CheckRun, PullRequestAccount, PullRequestAvailability, PullRequestBaseRemote,
    PullRequestCapabilities, PullRequestChecks, PullRequestComment, PullRequestCondition,
    PullRequestLabel, PullRequestPatch, PullRequestReviewer, PullRequestTimelineEvent, ReviewState,
    ReviewerKind, TimelineEventKind,
};
pub use omnigent_core::pull_request_discovery::{
    Candidate as DiscoveredPullRequest, Completion as PullRequestEditorCompletion,
    Stats as PullRequestListStat,
};
use omnigent_core::pull_request_edits as edits;
pub use omnigent_core::pull_request_edits::{
    MergeMethod, MergeOptions, PullRequestText, ReviewCandidate, ReviewerTarget,
};
pub use omnigent_core::pull_request_lifecycle::{
    Change as PullRequestLifecycleChange, Member as PullRequestStackMember,
    Stack as PullRequestStack,
};
use omnigent_core::pull_request_publication as publication;
pub use omnigent_core::pull_request_publication::{
    CommentPublication, Reaction as PublishedReaction,
};
pub use omnigent_core::pull_request_queue::MergeQueue as PullRequestMergeQueue;
pub use omnigent_core::pull_requests::{
    PanelFeatures, PullRequestStatus, SessionPullRequest, SessionPullRequests,
};

use crate::client::ClientCore;
use crate::errors::CoreError;
use crate::macros::{map_struct, session_methods};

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
        map_struct!(detail => Self {
            same: [
                number, title, url, status, condition, author, base_ref, head_ref, head_sha,
                base_sha, body, checks, checks_supported, comments, comments_partial,
                timeline_events, timeline_partial, reviewers, labels, merge_state_status,
                reports_merge_state, head_repository_url,
            ],
            set: {
                auto_merge_method: detail
                    .auto_merge
                    .map(|auto| auto.merge_method.unwrap_or_default()),
            },
        })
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
        map_struct!(info => Self {
            same: [
                availability, provider_name, number_prefix, branch, repository, workspace_host,
                base_ref, selected_url, tracking_available, linked, warnings, capabilities,
                polling, provider, accounts, selected_account, base_remotes, request_name,
            ],
            opt_into: [pull_request],
        })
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

impl From<edits::Capped<PullRequestLabel>> for RepositoryLabels {
    fn from(labels: edits::Capped<PullRequestLabel>) -> Self {
        Self {
            labels: labels.items,
            has_more: labels.has_more,
        }
    }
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

/// Branch candidates and whether the host read them all.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BranchPullRequests {
    /// The newest candidates.
    pub candidates: Vec<DiscoveredPullRequest>,
    /// More may exist.
    pub has_more: bool,
}

impl From<edits::Capped<DiscoveredPullRequest>> for BranchPullRequests {
    fn from(answer: edits::Capped<DiscoveredPullRequest>) -> Self {
        Self {
            candidates: answer.items,
            has_more: answer.has_more,
        }
    }
}

/// A specific change the user confirmed on published PR activity.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum PublishedPullRequestChange {
    /// Enable automatic merging at the displayed commit.
    AutoMerge {
        /// Repository merge method.
        method: MergeMethod,
        /// Confirmed head.
        head: String,
    },
    /// Resolve or reopen a thread.
    Resolution {
        /// Thread ID.
        thread: String,
        /// Desired status.
        resolved: bool,
    },
    /// Edit the viewer's existing comment.
    Edit {
        /// Is an inline comment.
        inline: bool,
        /// Numeric comment ID.
        number: u64,
        /// Original text for the provider's conditional update.
        original: String,
        /// Replacement Markdown.
        body: String,
    },
    /// Remove the viewer's comment.
    Delete {
        /// Is an inline comment.
        inline: bool,
        /// Numeric comment ID.
        number: u64,
    },
    /// Change the viewer's reaction to this comment.
    React {
        /// Is an inline comment.
        inline: bool,
        /// Numeric comment ID.
        number: u64,
        /// Reaction accepted by the provider.
        content: String,
        /// Add rather than remove.
        add: bool,
    },
    /// Submit a review without a pending review.
    Review {
        /// The selected review verdict.
        event: PendingReviewEvent,
        /// The displayed head.
        head: String,
        /// Markdown body.
        body: String,
    },
}

/// The most commits the server lists for one pull request.
#[uniffi::export]
#[must_use]
#[allow(
    clippy::missing_const_for_fn,
    reason = "UniFFI exports plain functions"
)]
pub fn pull_request_commits_limit() -> u64 {
    pr_changes::PULL_REQUEST_COMMITS_LIMIT
}

fn revision<'a>(
    base_sha: Option<&'a str>,
    head_sha: Option<&'a str>,
) -> Option<pr_changes::Revision<'a>> {
    Some(pr_changes::Revision {
        base_sha: base_sha?,
        head_sha: head_sha?,
    })
}

session_methods! {
    /// What the server's right panel can offer (`GET /v1/info`).
    async fn panel_features() -> PanelFeatures => |s| s.panel_features();
    /// The host workspace methods this account can use for the new pull request page.
    async fn pull_request_host_methods(session_id: String) -> Vec<String>
        => |s| s.pull_request_host_methods(&session_id);
    /// Every pull request linked to `session_id`, from the server.
    async fn session_pull_requests(session_id: String) -> SessionPullRequests
        => |s| s.session_pull_requests(&session_id);
    /// Unlinks `url` from `session_id` on the server.
    async fn unlink_session_pull_request(session_id: String, url: String) -> ()
        => |s| s.unlink_session_pull_request(&session_id, &url);
    /// The session's linked PRs and the live detail of `pr_url`, from the session's host.
    async fn pull_request_info(session_id: String, pr_url: Option<String>) -> PullRequestInfo
        => into |s| s.pull_request_info(&session_id, pr_url.as_deref());
    /// Links the PR at `url` to the session.
    async fn link_pull_request(session_id: String, url: String) -> PullRequestInfo
        => into |s| s.link_pull_request(&session_id, &url);
    /// Unlinks the PR at `url` from the session.
    async fn unlink_pull_request(session_id: String, url: String) -> PullRequestInfo
        => into |s| s.unlink_pull_request(&session_id, &url);
    /// The labels `pr_url`'s repository offers.
    async fn pull_request_repository_labels(
        session_id: String,
        pr_url: String,
    ) -> RepositoryLabels => into |s| s.pull_request_repository_labels(&session_id, &pr_url);
    /// Adds and removes labels on `pr_url`; answers its labels.
    async fn update_pull_request_labels(
        session_id: String,
        pr_url: String,
        add: Vec<String>,
        remove: Vec<String>,
    ) -> Vec<PullRequestLabel>
        => |s| s.update_pull_request_labels(&session_id, &pr_url, &add, &remove);
    /// The users and teams a review of `pr_url` can be requested from.
    async fn pull_request_review_candidates(
        session_id: String,
        pr_url: String,
    ) -> ReviewCandidates => into |s| s.pull_request_review_candidates(&session_id, &pr_url);
    /// Requests reviews from `add` and withdraws `remove`; answers the reviewers.
    async fn update_pull_request_reviewers(
        session_id: String,
        pr_url: String,
        add: Vec<ReviewerTarget>,
        remove: Vec<ReviewerTarget>,
    ) -> Vec<PullRequestReviewer>
        => |s| s.update_pull_request_reviewers(&session_id, &pr_url, &add, &remove);
    /// The merge methods `pr_url`'s repository allows.
    async fn pull_request_merge_options(session_id: String, pr_url: String) -> MergeOptions
        => |s| s.pull_request_merge_options(&session_id, &pr_url);
    /// Merges `pr_url`, only while its head is still `expected_head`.
    async fn merge_pull_request(
        session_id: String,
        pr_url: String,
        method: MergeMethod,
        expected_head: String,
    ) -> () => |s| s.merge_pull_request(&session_id, &pr_url, method, &expected_head);
    /// Merges `pr_url` through the host's `merge-as` route as `account`.
    async fn merge_pull_request_as(
        session_id: String,
        pr_url: String,
        method: MergeMethod,
        expected_head: String,
        account: String,
    ) -> () => |s| s.merge_pull_request_as(
        &session_id, &pr_url, method, &expected_head, Some(&account),
    );
    /// Saves the provider account the host reads and writes the session's PRs as.
    async fn set_pull_request_account(
        session_id: String,
        pr_url: Option<String>,
        account: String,
    ) -> PullRequestInfo => into |s| s.set_pull_request_account(&session_id, pr_url.as_deref(), &account);
    /// Saves a reported workspace remote as the provider's base.
    async fn set_pull_request_base_remote(
        session_id: String,
        remote: String,
        repository: String,
    ) -> PullRequestInfo
        => into |s| s.set_pull_request_base_remote(&session_id, &remote, &repository);
    /// Turns off `pr_url`'s auto-merge.
    async fn disable_pull_request_auto_merge(session_id: String, pr_url: String) -> ()
        => |s| s.disable_pull_request_auto_merge(&session_id, &pr_url);
    /// Replaces `pr_url`'s title and/or description; `None` keeps one.
    async fn update_pull_request_details(
        session_id: String,
        pr_url: String,
        title: Option<String>,
        body: Option<String>,
    ) -> PullRequestText
        => |s| s.update_pull_request_details(&session_id, &pr_url, title.as_deref(), body.as_deref());
    /// Posts a conversation comment on `pr_url`.
    async fn post_pull_request_comment(
        session_id: String,
        pr_url: String,
        body: String,
    ) -> PullRequestComment => |s| s.post_pull_request_comment(&session_id, &pr_url, &body);
    /// The pull request's changed files, pinned to `base_sha`..`head_sha` when both are given.
    async fn pull_request_changes(
        session_id: String,
        pr_url: Option<String>,
        base_sha: Option<String>,
        head_sha: Option<String>,
    ) -> PullRequestChanges
        => |s| s.pull_request_changes(
            &session_id,
            pr_url.as_deref(),
            revision(base_sha.as_deref(), head_sha.as_deref()),
        );
    /// The whole of `pr_url` as one unified-diff patch, pinned as `pull_request_changes` is.
    async fn pull_request_patch(
        session_id: String,
        pr_url: Option<String>,
        base_sha: Option<String>,
        head_sha: Option<String>,
    ) -> PullRequestPatch
        => |s| s.pull_request_patch(
            &session_id,
            pr_url.as_deref(),
            revision(base_sha.as_deref(), head_sha.as_deref()),
        );
    /// One file's full text before and after the pull request, for expanding context.
    #[allow(
        clippy::too_many_arguments,
        reason = "the route's query parameters, each optional"
    )]
    async fn pull_request_file_contents(
        session_id: String,
        path: String,
        base: Option<String>,
        pr_url: Option<String>,
        previous_path: Option<String>,
        base_sha: Option<String>,
        head_sha: Option<String>,
    ) -> PullRequestFileContents
        => |s| s.pull_request_file_contents(
            &session_id,
            &path,
            base.as_deref(),
            pr_url.as_deref(),
            previous_path.as_deref(),
            revision(base_sha.as_deref(), head_sha.as_deref()),
        );
    /// The pull request's commits at `head_sha`, oldest first.
    async fn pull_request_commits(
        session_id: String,
        pr_url: String,
        head_sha: String,
    ) -> Option<PullRequestCommits>
        => |s| s.pull_request_commits(&session_id, &pr_url, &head_sha);
    /// One commit's patch; `None` when the server or host predates the commit routes.
    async fn pull_request_commit_diff(
        session_id: String,
        pr_url: String,
        commit_sha: String,
    ) -> Option<PullRequestPatch>
        => |s| s.pull_request_commit_diff(&session_id, &pr_url, &commit_sha);
    /// The pull request's changes after `from_sha` up to `head_sha`.
    async fn pull_request_compare_diff(
        session_id: String,
        pr_url: String,
        from_sha: String,
        head_sha: String,
    ) -> PullRequestPatch
        => |s| s.pull_request_compare_diff(&session_id, &pr_url, &from_sha, &head_sha);
    /// A page of `pr_url`'s review threads.
    async fn pull_request_review_threads(
        session_id: String,
        pr_url: String,
        after_cursor: Option<String>,
        head_sha: String,
        base_sha: String,
    ) -> ReviewThreadsPage
        => |s| s.pull_request_review_threads(
            &session_id,
            &pr_url,
            after_cursor
                .as_deref()
                .map(|cursor| (cursor, head_sha.as_str(), base_sha.as_str())),
        );
    /// The page of `thread_id`'s older comments at `cursor`.
    async fn review_thread_comments(
        session_id: String,
        pr_url: String,
        thread_id: String,
        cursor: String,
    ) -> ReviewCommentPage
        => |s| s.review_thread_comments(&session_id, &pr_url, &thread_id, &cursor);
    /// Replies to `thread_id`.
    async fn reply_to_review_thread(
        session_id: String,
        pr_url: String,
        thread_id: String,
        body: String,
    ) -> ReviewComment
        => |s| s.reply_to_review_thread(&session_id, &pr_url, &thread_id, &body);
    /// Starts a review thread at `anchor`.
    async fn create_review_thread(
        session_id: String,
        pr_url: String,
        body: String,
        anchor: ReviewAnchor,
    ) -> ReviewThread
        => |s| s.create_review_thread(&session_id, &pr_url, &body, &anchor);
    /// Look up the checked-out branch's PR candidates.
    async fn branch_pull_requests(session_id: String, branch: String) -> BranchPullRequests
        => into |s| s.branch_pull_requests(&session_id, &branch);
    /// Read one explicit PR reference without linking it to the session.
    async fn lookup_pull_request(session_id: String, pr_url: String) -> DiscoveredPullRequest
        => |s| s.lookup_pull_request(&session_id, &pr_url);
    /// Read diff sizes and update dates for a group of provider URLs.
    async fn pull_request_list_stats(
        session_id: String,
        pr_urls: Vec<String>,
    ) -> Vec<PullRequestListStat>
        => |s| s.pull_request_list_stats(&session_id, &pr_urls);
    /// Looks up people or pull requests for the PR Markdown editor.
    async fn pull_request_completions(
        session_id: String,
        pr_url: String,
        references: bool,
        query: String,
    ) -> Vec<PullRequestEditorCompletion>
        => |s| s.pull_request_completions(&session_id, &pr_url, references, &query);
    /// Search the provider's candidate users and teams.
    async fn search_pull_request_reviewers(
        session_id: String,
        pr_url: String,
        text: String,
    ) -> ReviewCandidates
        => into |s| s.search_pull_request_reviewers(&session_id, &pr_url, &text);
    /// Close, reopen, convert to draft, or mark ready on this host.
    async fn change_pull_request_lifecycle(
        session_id: String,
        pr_url: String,
        change: PullRequestLifecycleChange,
    ) -> () => |s| s.change_pull_request_lifecycle(&session_id, &pr_url, change);
    /// Read the provider's native stack or the host's branch-derived stack.
    async fn pull_request_stack(
        session_id: String,
        pr_url: String,
        native: bool,
    ) -> Option<PullRequestStack>
        => |s| s.pull_request_stack(&session_id, &pr_url, native);
    /// The viewer's pending review and its draft comments on the session host.
    async fn pending_pull_request_review(
        session_id: String,
        pr_url: String,
    ) -> PendingReviewPage
        => |s| s.pending_pull_request_review(&session_id, &pr_url);
    /// Send this pending review edit to the session host once.
    async fn change_pending_pull_request_review(
        session_id: String,
        pr_url: String,
        change: PendingReviewChange,
    ) -> Option<String>
        => |s| s.change_pending_pull_request_review(&session_id, &pr_url, &change);
    /// Read merge queue membership and position from the session's host.
    async fn pull_request_merge_queue(
        session_id: String,
        pr_url: String,
    ) -> PullRequestMergeQueue
        => |s| s.pull_request_merge_queue(&session_id, &pr_url);
    /// Add the confirmed head to the queue, or remove membership when no head is supplied.
    async fn change_pull_request_queue(
        session_id: String,
        pr_url: String,
        enqueue_head: Option<String>,
    ) -> PullRequestMergeQueue
        => |s| s.change_pull_request_queue(&session_id, &pr_url, enqueue_head.as_deref());
}

#[uniffi::export]
impl ClientCore {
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

    /// Send a scoped change and require the matching provider acknowledgement.
    ///
    /// # Errors
    ///
    /// The host no longer offers the operation or its outcome was refused or uncertain.
    pub async fn publish_pull_request_change(
        &self,
        session_id: String,
        pr_url: String,
        change: PublishedPullRequestChange,
    ) -> Result<(), CoreError> {
        use PublishedPullRequestChange as Input;
        let change = match &change {
            Input::AutoMerge { method, head } => publication::Change::AutoMerge(*method, head),
            Input::Resolution { thread, resolved } => {
                publication::Change::Resolution(thread, *resolved)
            }
            Input::Edit {
                inline,
                number,
                original,
                body,
            } => publication::Change::Edit {
                inline: *inline,
                number: *number,
                original,
                body,
            },
            Input::Delete { inline, number } => publication::Change::Delete(*inline, *number),
            Input::React {
                inline,
                number,
                content,
                add,
            } => publication::Change::React(*inline, *number, content, *add),
            Input::Review { event, head, body } => publication::Change::Review(*event, head, body),
        };
        self.sessions()
            .publish_pull_request_change(&session_id, &pr_url, change)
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
}
