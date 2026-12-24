//! Pull request live detail, diffs, reviews, and panel edits.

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
use crate::macros::{export_fns, ffi_records, session_methods, struct_from};

ffi_records! {
    /// Live detail of the selected pull request.
    pub struct PullRequestDetail {
        number: u64, title: String, url: String, status: PullRequestStatus,
        condition: PullRequestCondition, author: Option<String>, base_ref: Option<String>,
        head_ref: Option<String>, head_sha: Option<String>, base_sha: Option<String>,
        body: Option<String>, checks: PullRequestChecks, checks_supported: bool,
        comments: Vec<PullRequestComment>, comments_partial: bool,
        timeline_events: Vec<PullRequestTimelineEvent>, timeline_partial: bool,
        reviewers: Option<Vec<PullRequestReviewer>>, labels: Option<Vec<PullRequestLabel>>,
        merge_state_status: Option<String>, reports_merge_state: bool,
        auto_merge_method: Option<String>,
        #[uniffi(default)] head_repository_url: Option<String>,
    }
    /// Session linked pull requests and the selected pull request's detail.
    [Clone, PartialEq]
    pub struct PullRequestInfo {
        availability: PullRequestAvailability, provider_name: Option<String>,
        number_prefix: String, branch: Option<String>, repository: Option<String>,
        base_ref: Option<String>, selected_url: Option<String>, tracking_available: bool,
        linked: Vec<SessionPullRequest>, warnings: Vec<String>,
        capabilities: PullRequestCapabilities, pull_request: Option<PullRequestDetail>,
        polling: PullRequestPolling,
        #[uniffi(default)] provider: Option<String>,
        #[uniffi(default)] accounts: Vec<PullRequestAccount>,
        #[uniffi(default)] selected_account: Option<String>,
        #[uniffi(default)] base_remotes: Vec<PullRequestBaseRemote>,
        #[uniffi(default)] request_name: Option<String>,
        #[uniffi(default)] workspace_host: Option<String>,
    }
    /// Repository labels and whether more exist.
    pub struct RepositoryLabels { labels: Vec<PullRequestLabel>, has_more: bool }
    /// Uploaded pull request description attachment.
    pub struct PullRequestAttachment {
        url: String, name: String, content_type: String, markdown: String,
    }
    /// Candidate reviewers and whether more exist.
    pub struct ReviewCandidates { candidates: Vec<ReviewCandidate>, has_more: bool }
    /// Discovered branch pull request candidates and whether more exist.
    [Clone, PartialEq, Eq]
    pub struct BranchPullRequests { candidates: Vec<DiscoveredPullRequest>, has_more: bool }
}

/// Confirmed change on published pull request activity.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(
    missing_docs,
    reason = "variants mirror pull request publication actions"
)]
pub enum PublishedPullRequestChange {
    AutoMerge {
        method: MergeMethod,
        head: String,
    },
    Resolution {
        thread: String,
        resolved: bool,
    },
    Edit {
        inline: bool,
        number: u64,
        original: String,
        body: String,
    },
    Delete {
        inline: bool,
        number: u64,
    },
    React {
        inline: bool,
        number: u64,
        content: String,
        add: bool,
    },
    Review {
        event: PendingReviewEvent,
        head: String,
        body: String,
    },
}

struct_from!(core::PullRequestDetail => PullRequestDetail {
    same: [
        number, title, url, status, condition, author, base_ref, head_ref, head_sha,
        base_sha, body, checks, checks_supported, comments, comments_partial,
        timeline_events, timeline_partial, reviewers, labels, merge_state_status,
        reports_merge_state, head_repository_url,
    ],
    set(detail): {
        auto_merge_method: detail.auto_merge.map(|auto| auto.merge_method.unwrap_or_default()),
    },
});

struct_from!(core::PullRequestInfo => PullRequestInfo {
    same: [
        availability, provider_name, number_prefix, branch, repository, workspace_host,
        base_ref, selected_url, tracking_available, linked, warnings, capabilities,
        polling, provider, accounts, selected_account, base_remotes, request_name,
    ],
    opt_into: [pull_request],
});

macro_rules! capped_from {
    ($( $Item:ty => $Dst:ident . $field:ident ),+ $(,)?) => {
        $(
            impl From<edits::Capped<$Item>> for $Dst {
                fn from(capped: edits::Capped<$Item>) -> Self {
                    Self { $field: capped.items, has_more: capped.has_more }
                }
            }
        )+
    };
}

capped_from! {
    PullRequestLabel => RepositoryLabels.labels,
    ReviewCandidate => ReviewCandidates.candidates,
    DiscoveredPullRequest => BranchPullRequests.candidates,
}

export_fns! {
    /// Returns polling intervals before any info has been loaded.
    #[allow(clippy::missing_const_for_fn, reason = "UniFFI exports plain functions")]
    fn pull_request_polling_without_info() -> PullRequestPolling => PullRequestPolling::WITHOUT_INFO;
    /// Returns the composer polling cadence over linked PR statuses.
    fn pull_request_linked_poll_ms(statuses: Vec<PullRequestStatus>) -> Option<u64>
        => polling::linked_poll_ms(statuses);
    /// Returns the maximum commits listed for one pull request.
    #[allow(clippy::missing_const_for_fn, reason = "UniFFI exports plain functions")]
    fn pull_request_commits_limit() -> u64 => pr_changes::PULL_REQUEST_COMMITS_LIMIT;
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
    /// Reads right-panel feature flags from `/v1/info`.
    fwd panel_features() -> PanelFeatures;
    /// Lists host workspace methods available for creating pull requests.
    fwd pull_request_host_methods(session_id: String = r) -> Vec<String>;
    /// Lists pull requests linked to `session_id`.
    fwd session_pull_requests(session_id: String = r) -> SessionPullRequests;
    /// Unlinks `url` from `session_id` on the server.
    fwd unlink_session_pull_request(session_id: String = r, url: String = r) -> ();
    /// Reads linked pull requests and live detail of `pr_url`.
    fwd pull_request_info(session_id: String = r, pr_url: Option<String> = d) -> PullRequestInfo => into;
    /// Links `url` to `session_id`.
    fwd link_pull_request(session_id: String = r, url: String = r) -> PullRequestInfo => into;
    /// Unlinks `url` from `session_id`.
    fwd unlink_pull_request(session_id: String = r, url: String = r) -> PullRequestInfo => into;
    /// Lists repository labels for `pr_url`.
    fwd pull_request_repository_labels(session_id: String = r, pr_url: String = r) -> RepositoryLabels => into;
    /// Adds and removes labels on `pr_url`.
    fwd update_pull_request_labels(
        session_id: String = r,
        pr_url: String = r,
        add: Vec<String> = r,
        remove: Vec<String> = r,
    ) -> Vec<PullRequestLabel>;
    /// Lists candidate reviewers for `pr_url`.
    fwd pull_request_review_candidates(session_id: String = r, pr_url: String = r) -> ReviewCandidates => into;
    /// Updates reviewers on `pr_url`.
    fwd update_pull_request_reviewers(
        session_id: String = r,
        pr_url: String = r,
        add: Vec<ReviewerTarget> = r,
        remove: Vec<ReviewerTarget> = r,
    ) -> Vec<PullRequestReviewer>;
    /// Reads allowed merge methods for `pr_url`.
    fwd pull_request_merge_options(session_id: String = r, pr_url: String = r) -> MergeOptions;
    /// Merges `pr_url` if its head still matches `expected_head`.
    fwd merge_pull_request(
        session_id: String = r,
        pr_url: String = r,
        method: MergeMethod,
        expected_head: String = r,
    ) -> ();
    /// Merges `pr_url` as `account`.
    async fn merge_pull_request_as(
        session_id: String,
        pr_url: String,
        method: MergeMethod,
        expected_head: String,
        account: String,
    ) -> () => |s| s.merge_pull_request_as(&session_id, &pr_url, method, &expected_head, Some(&account));
    /// Saves the provider account used for `session_id`'s PRs.
    fwd set_pull_request_account(
        session_id: String = r,
        pr_url: Option<String> = d,
        account: String = r,
    ) -> PullRequestInfo => into;
    /// Saves the workspace base remote for PR operations.
    fwd set_pull_request_base_remote(
        session_id: String = r,
        remote: String = r,
        repository: String = r,
    ) -> PullRequestInfo => into;
    /// Disables auto-merge on `pr_url`.
    fwd disable_pull_request_auto_merge(session_id: String = r, pr_url: String = r) -> ();
    /// Updates title and/or body of `pr_url`.
    fwd update_pull_request_details(
        session_id: String = r,
        pr_url: String = r,
        title: Option<String> = d,
        body: Option<String> = d,
    ) -> PullRequestText;
    /// Posts a conversation comment on `pr_url`.
    fwd post_pull_request_comment(
        session_id: String = r,
        pr_url: String = r,
        body: String = r,
    ) -> PullRequestComment;
}

session_methods! {
    /// Reads changed files for `pr_url`.
    async fn pull_request_changes(
        session_id: String,
        pr_url: Option<String>,
        base_sha: Option<String>,
        head_sha: Option<String>,
    ) -> PullRequestChanges => |s| s.pull_request_changes(
        &session_id,
        pr_url.as_deref(),
        revision(base_sha.as_deref(), head_sha.as_deref()),
    );
    /// Reads the unified diff patch for `pr_url`.
    async fn pull_request_patch(
        session_id: String,
        pr_url: Option<String>,
        base_sha: Option<String>,
        head_sha: Option<String>,
    ) -> PullRequestPatch => |s| s.pull_request_patch(
        &session_id,
        pr_url.as_deref(),
        revision(base_sha.as_deref(), head_sha.as_deref()),
    );
    /// Reads before and after contents of one changed file in `pr_url`.
    #[allow(clippy::too_many_arguments, reason = "the route's query parameters, each optional")]
    async fn pull_request_file_contents(
        session_id: String,
        path: String,
        base: Option<String>,
        pr_url: Option<String>,
        previous_path: Option<String>,
        base_sha: Option<String>,
        head_sha: Option<String>,
    ) -> PullRequestFileContents => |s| s.pull_request_file_contents(
        &session_id,
        &path,
        base.as_deref(),
        pr_url.as_deref(),
        previous_path.as_deref(),
        revision(base_sha.as_deref(), head_sha.as_deref()),
    );
    /// Lists commits on `pr_url` at `head_sha`.
    fwd pull_request_commits(
        session_id: String = r,
        pr_url: String = r,
        head_sha: String = r,
    ) -> Option<PullRequestCommits>;
    /// Reads one commit's patch on `pr_url`.
    fwd pull_request_commit_diff(
        session_id: String = r,
        pr_url: String = r,
        commit_sha: String = r,
    ) -> Option<PullRequestPatch>;
    /// Reads changes between `from_sha` and `head_sha` on `pr_url`.
    fwd pull_request_compare_diff(
        session_id: String = r,
        pr_url: String = r,
        from_sha: String = r,
        head_sha: String = r,
    ) -> PullRequestPatch;
    /// Lists a page of review threads on `pr_url`.
    async fn pull_request_review_threads(
        session_id: String,
        pr_url: String,
        after_cursor: Option<String>,
        head_sha: String,
        base_sha: String,
    ) -> ReviewThreadsPage => |s| s.pull_request_review_threads(
        &session_id,
        &pr_url,
        after_cursor.as_deref().map(|cursor| (cursor, head_sha.as_str(), base_sha.as_str())),
    );
    /// Lists older comments in a review thread.
    fwd review_thread_comments(
        session_id: String = r,
        pr_url: String = r,
        thread_id: String = r,
        cursor: String = r,
    ) -> ReviewCommentPage;
    /// Replies to a review thread.
    fwd reply_to_review_thread(
        session_id: String = r,
        pr_url: String = r,
        thread_id: String = r,
        body: String = r,
    ) -> ReviewComment;
    /// Starts a new review thread at `anchor`.
    fwd create_review_thread(
        session_id: String = r,
        pr_url: String = r,
        body: String = r,
        anchor: ReviewAnchor = r,
    ) -> ReviewThread;
    /// Looks up PR candidates for `branch`.
    fwd branch_pull_requests(session_id: String = r, branch: String = r) -> BranchPullRequests => into;
    /// Looks up an explicit PR reference without linking it.
    fwd lookup_pull_request(session_id: String = r, pr_url: String = r) -> DiscoveredPullRequest;
    /// Reads list stats for a batch of PR URLs.
    fwd pull_request_list_stats(
        session_id: String = r,
        pr_urls: Vec<String> = r,
    ) -> Vec<PullRequestListStat>;
    /// Searches people or PR reference completions for the editor.
    fwd pull_request_completions(
        session_id: String = r,
        pr_url: String = r,
        references: bool,
        query: String = r,
    ) -> Vec<PullRequestEditorCompletion>;
    /// Searches candidate users and teams for review.
    fwd search_pull_request_reviewers(
        session_id: String = r,
        pr_url: String = r,
        text: String = r,
    ) -> ReviewCandidates => into;
    /// Changes PR lifecycle state (close, reopen, draft, ready).
    fwd change_pull_request_lifecycle(
        session_id: String = r,
        pr_url: String = r,
        change: PullRequestLifecycleChange,
    ) -> ();
    /// Reads the native or branch-derived PR stack.
    fwd pull_request_stack(
        session_id: String = r,
        pr_url: String = r,
        native: bool,
    ) -> Option<PullRequestStack>;
    /// Reads the viewer's pending review and draft comments.
    fwd pending_pull_request_review(session_id: String = r, pr_url: String = r) -> PendingReviewPage;
    /// Applies a pending review edit.
    fwd change_pending_pull_request_review(
        session_id: String = r,
        pr_url: String = r,
        change: PendingReviewChange = r,
    ) -> Option<String>;
    /// Reads merge queue membership for `pr_url`.
    fwd pull_request_merge_queue(session_id: String = r, pr_url: String = r) -> PullRequestMergeQueue;
    /// Enqueues or dequeues `pr_url` in the merge queue.
    fwd change_pull_request_queue(
        session_id: String = r,
        pr_url: String = r,
        enqueue_head: Option<String> = d,
    ) -> PullRequestMergeQueue;
}

#[uniffi::export]
impl ClientCore {
    /// Reads a protected Markdown image attachment through the session host.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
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

    /// Publishes a scoped change on a pull request.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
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

    /// Uploads a media attachment for `pr_url`'s description.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] or [`CoreError::Entropy`].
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
