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
use crate::macros::{export_fns, ffi_enums, ffi_records, session_methods, struct_from};

ffi_records! {
    pub struct PullRequestDetail {
        number: u64, title: String, url: String, status: PullRequestStatus,
        condition: PullRequestCondition, author: Option<String>, base_ref: Option<String>,
        head_ref: Option<String>, head_sha: Option<String>, base_sha: Option<String>,
        body: Option<String>, checks: PullRequestChecks, checks_supported: bool,
        comments: Vec<PullRequestComment>, comments_partial: bool,
        timeline_events: Vec<PullRequestTimelineEvent>, timeline_partial: bool,
        reviewers: Option<Vec<PullRequestReviewer>>, labels: Option<Vec<PullRequestLabel>>,
        merge_state_status: Option<String>, reports_merge_state: bool,
        auto_merge_method: Option<String>, ?head_repository_url: Option<String>,
    }
    [Clone, PartialEq]
    pub struct PullRequestInfo {
        availability: PullRequestAvailability, provider_name: Option<String>,
        number_prefix: String, branch: Option<String>, repository: Option<String>,
        base_ref: Option<String>, selected_url: Option<String>, tracking_available: bool,
        linked: Vec<SessionPullRequest>, warnings: Vec<String>,
        capabilities: PullRequestCapabilities, pull_request: Option<PullRequestDetail>,
        polling: PullRequestPolling, ?provider: Option<String>,
        ?accounts: Vec<PullRequestAccount>, ?selected_account: Option<String>,
        ?base_remotes: Vec<PullRequestBaseRemote>, ?request_name: Option<String>,
        ?workspace_host: Option<String>,
    }
    pub struct RepositoryLabels { labels: Vec<PullRequestLabel>, has_more: bool }
    pub struct PullRequestAttachment { url: String, name: String, content_type: String, markdown: String }
    pub struct ReviewCandidates { candidates: Vec<ReviewCandidate>, has_more: bool }
    [Clone, PartialEq, Eq]
    pub struct BranchPullRequests { candidates: Vec<DiscoveredPullRequest>, has_more: bool }
}

ffi_enums! {
    pub enum PublishedPullRequestChange {
        AutoMerge { method: MergeMethod, head: String },
        Resolution { thread: String, resolved: bool },
        Edit { inline: bool, number: u64, original: String, body: String },
        Delete { inline: bool, number: u64 },
        React { inline: bool, number: u64, content: String, add: bool },
        Review { event: PendingReviewEvent, head: String, body: String },
    }
}

struct_from!(core::PullRequestDetail => PullRequestDetail {
    same: [
        number, title, url, status, condition, author, base_ref, head_ref, head_sha,
        base_sha, body, checks, checks_supported, comments, comments_partial,
        timeline_events, timeline_partial, reviewers, labels, merge_state_status,
        reports_merge_state, head_repository_url,
    ],
    set(d): { auto_merge_method: d.auto_merge.map(|a| a.merge_method.unwrap_or_default()) },
});
struct_from!(core::PullRequestInfo => PullRequestInfo {
    same: [
        availability, provider_name, number_prefix, branch, repository, workspace_host,
        base_ref, selected_url, tracking_available, linked, warnings, capabilities,
        polling, provider, accounts, selected_account, base_remotes, request_name,
    ],
    opt_into: [pull_request],
});
struct_from!(edits::Capped<PullRequestLabel> => RepositoryLabels {
    same: [has_more], set(c): { labels: c.items },
});
struct_from!(edits::Capped<ReviewCandidate> => ReviewCandidates {
    same: [has_more], set(c): { candidates: c.items },
});
struct_from!(edits::Capped<DiscoveredPullRequest> => BranchPullRequests {
    same: [has_more], set(c): { candidates: c.items },
});

export_fns! {
    #[allow(clippy::missing_const_for_fn, reason = "UniFFI exports plain functions")]
    fn pull_request_polling_without_info() -> PullRequestPolling => PullRequestPolling::WITHOUT_INFO;
    fn pull_request_linked_poll_ms(statuses: Vec<PullRequestStatus>) -> Option<u64>
        => polling::linked_poll_ms(statuses);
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
    fwd panel_features() -> PanelFeatures;
    fwd pull_request_host_methods(session_id: String = r) -> Vec<String>;
    fwd session_pull_requests(session_id: String = r) -> SessionPullRequests;
    fwd unlink_session_pull_request(session_id: String = r, url: String = r) -> ();
    fwd pull_request_info(session_id: String = r, pr_url: Option<String> = d) -> PullRequestInfo => into;
    fwd link_pull_request(session_id: String = r, url: String = r) -> PullRequestInfo => into;
    fwd unlink_pull_request(session_id: String = r, url: String = r) -> PullRequestInfo => into;
    fwd pull_request_repository_labels(session_id: String = r, pr_url: String = r) -> RepositoryLabels => into;
    fwd update_pull_request_labels(session_id: String = r, pr_url: String = r, add: Vec<String> = r, remove: Vec<String> = r) -> Vec<PullRequestLabel>;
    fwd pull_request_review_candidates(session_id: String = r, pr_url: String = r) -> ReviewCandidates => into;
    fwd update_pull_request_reviewers(session_id: String = r, pr_url: String = r, add: Vec<ReviewerTarget> = r, remove: Vec<ReviewerTarget> = r) -> Vec<PullRequestReviewer>;
    fwd pull_request_merge_options(session_id: String = r, pr_url: String = r) -> MergeOptions;
    fwd merge_pull_request(session_id: String = r, pr_url: String = r, method: MergeMethod, expected_head: String = r) -> ();
    async fn merge_pull_request_as(session_id: String, pr_url: String, method: MergeMethod, expected_head: String, account: String) -> ()
        => |s| s.merge_pull_request_as(&session_id, &pr_url, method, &expected_head, Some(&account));
    fwd set_pull_request_account(session_id: String = r, pr_url: Option<String> = d, account: String = r) -> PullRequestInfo => into;
    fwd set_pull_request_base_remote(session_id: String = r, remote: String = r, repository: String = r) -> PullRequestInfo => into;
    fwd disable_pull_request_auto_merge(session_id: String = r, pr_url: String = r) -> ();
    fwd update_pull_request_details(session_id: String = r, pr_url: String = r, title: Option<String> = d, body: Option<String> = d) -> PullRequestText;
    fwd post_pull_request_comment(session_id: String = r, pr_url: String = r, body: String = r) -> PullRequestComment;
}

session_methods! {
    async fn pull_request_changes(session_id: String, pr_url: Option<String>, base_sha: Option<String>, head_sha: Option<String>) -> PullRequestChanges
        => |s| s.pull_request_changes(&session_id, pr_url.as_deref(), revision(base_sha.as_deref(), head_sha.as_deref()));
    async fn pull_request_patch(session_id: String, pr_url: Option<String>, base_sha: Option<String>, head_sha: Option<String>) -> PullRequestPatch
        => |s| s.pull_request_patch(&session_id, pr_url.as_deref(), revision(base_sha.as_deref(), head_sha.as_deref()));
    #[allow(clippy::too_many_arguments, reason = "the route's query parameters, each optional")]
    async fn pull_request_file_contents(
        session_id: String, path: String, base: Option<String>, pr_url: Option<String>,
        previous_path: Option<String>, base_sha: Option<String>, head_sha: Option<String>,
    ) -> PullRequestFileContents => |s| s.pull_request_file_contents(
        &session_id, &path, base.as_deref(), pr_url.as_deref(),
        previous_path.as_deref(), revision(base_sha.as_deref(), head_sha.as_deref()),
    );
    fwd pull_request_commits(session_id: String = r, pr_url: String = r, head_sha: String = r) -> Option<PullRequestCommits>;
    fwd pull_request_commit_diff(session_id: String = r, pr_url: String = r, commit_sha: String = r) -> Option<PullRequestPatch>;
    fwd pull_request_compare_diff(session_id: String = r, pr_url: String = r, from_sha: String = r, head_sha: String = r) -> PullRequestPatch;
    async fn pull_request_review_threads(session_id: String, pr_url: String, after_cursor: Option<String>, head_sha: String, base_sha: String) -> ReviewThreadsPage
        => |s| s.pull_request_review_threads(&session_id, &pr_url, after_cursor.as_deref().map(|c| (c, head_sha.as_str(), base_sha.as_str())));
    fwd review_thread_comments(session_id: String = r, pr_url: String = r, thread_id: String = r, cursor: String = r) -> ReviewCommentPage;
    fwd reply_to_review_thread(session_id: String = r, pr_url: String = r, thread_id: String = r, body: String = r) -> ReviewComment;
    fwd create_review_thread(session_id: String = r, pr_url: String = r, body: String = r, anchor: ReviewAnchor = r) -> ReviewThread;
    fwd branch_pull_requests(session_id: String = r, branch: String = r) -> BranchPullRequests => into;
    fwd lookup_pull_request(session_id: String = r, pr_url: String = r) -> DiscoveredPullRequest;
    fwd pull_request_list_stats(session_id: String = r, pr_urls: Vec<String> = r) -> Vec<PullRequestListStat>;
    fwd pull_request_completions(session_id: String = r, pr_url: String = r, references: bool, query: String = r) -> Vec<PullRequestEditorCompletion>;
    fwd search_pull_request_reviewers(session_id: String = r, pr_url: String = r, text: String = r) -> ReviewCandidates => into;
    fwd change_pull_request_lifecycle(session_id: String = r, pr_url: String = r, change: PullRequestLifecycleChange) -> ();
    fwd pull_request_stack(session_id: String = r, pr_url: String = r, native: bool) -> Option<PullRequestStack>;
    fwd pending_pull_request_review(session_id: String = r, pr_url: String = r) -> PendingReviewPage;
    fwd change_pending_pull_request_review(session_id: String = r, pr_url: String = r, change: PendingReviewChange = r) -> Option<String>;
    fwd pull_request_merge_queue(session_id: String = r, pr_url: String = r) -> PullRequestMergeQueue;
    fwd change_pull_request_queue(session_id: String = r, pr_url: String = r, enqueue_head: Option<String> = d) -> PullRequestMergeQueue;
    async fn read_pull_request_image(session_id: String, pr_url: String, image_url: String) -> Option<Vec<u8>> => raw |this| {
        match this.sessions().read_pull_request_image(&session_id, &pr_url, &image_url).await {
            Ok(bytes) => Ok(Some(bytes)),
            Err(omnigent_core::SessionError::HttpStatus { status: 404 }) => Ok(None),
            Err(error) => Err(error.into()),
        }
    };
    async fn publish_pull_request_change(session_id: String, pr_url: String, change: PublishedPullRequestChange) -> () => raw |this| {
        use PublishedPullRequestChange as I;
        let c = match &change {
            I::AutoMerge { method, head } => publication::Change::AutoMerge(*method, head),
            I::Resolution { thread, resolved } => publication::Change::Resolution(thread, *resolved),
            I::Edit { inline, number, original, body } => publication::Change::Edit { inline: *inline, number: *number, original, body },
            I::Delete { inline, number } => publication::Change::Delete(*inline, *number),
            I::React { inline, number, content, add } => publication::Change::React(*inline, *number, content, *add),
            I::Review { event, head, body } => publication::Change::Review(*event, head, body),
        };
        Ok(this.sessions().publish_pull_request_change(&session_id, &pr_url, c).await?)
    };
    async fn upload_pull_request_attachment(session_id: String, pr_url: String, file_name: String, content_type: String, bytes: Vec<u8>) -> PullRequestAttachment => raw |this| {
        let boundary = this.inner.multipart_boundary()?;
        let a = this.sessions().upload_pull_request_attachment(&session_id, &pr_url, &file_name, &content_type, &bytes, &boundary).await?;
        Ok(PullRequestAttachment { markdown: a.markdown(&file_name), url: a.url, name: a.name, content_type: a.content_type })
    };
}
