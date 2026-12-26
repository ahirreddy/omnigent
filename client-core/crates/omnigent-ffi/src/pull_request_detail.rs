//! Pull request live detail and panel reads.

use omnigent_core::pull_request_detail as core;
use omnigent_core::pull_request_detail::polling;
pub use omnigent_core::pull_request_detail::polling::PullRequestPolling;
pub use omnigent_core::pull_request_detail::{
    CheckBucket, CheckRun, PullRequestAccount, PullRequestAvailability, PullRequestBaseRemote,
    PullRequestCapabilities, PullRequestChecks, PullRequestComment, PullRequestCondition,
    PullRequestLabel, PullRequestReviewer, PullRequestTimelineEvent, ReviewState, ReviewerKind,
    TimelineEventKind,
};
pub use omnigent_core::pull_request_publication::{
    CommentPublication, Reaction as PublishedReaction,
};
pub use omnigent_core::pull_requests::{
    PanelFeatures, PullRequestStatus, SessionPullRequest, SessionPullRequests,
};

use crate::client::ClientCore;
use crate::macros::{export_fns, ffi_records, session_methods, struct_from};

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
}

struct_from! {
    core::PullRequestDetail => PullRequestDetail {
        same: [
            number, title, url, status, condition, author, base_ref, head_ref, head_sha,
            base_sha, body, checks, checks_supported, comments, comments_partial,
            timeline_events, timeline_partial, reviewers, labels, merge_state_status,
            reports_merge_state, head_repository_url,
        ],
        set(d): { auto_merge_method: d.auto_merge.map(|a| a.merge_method.unwrap_or_default()) },
    };
    core::PullRequestInfo => PullRequestInfo {
        same: [
            availability, provider_name, number_prefix, branch, repository, workspace_host,
            base_ref, selected_url, tracking_available, linked, warnings, capabilities,
            polling, provider, accounts, selected_account, base_remotes, request_name,
        ],
        opt_into: [pull_request],
    };
}

export_fns! {
    fn pull_request_linked_poll_ms(statuses: Vec<PullRequestStatus>) -> Option<u64>
        => polling::linked_poll_ms(statuses);
}

session_methods! {
    fwd panel_features() -> PanelFeatures;
    fwd session_pull_requests(session_id: String = r) -> SessionPullRequests;
    fwd pull_request_info(session_id: String = r, pr_url: Option<String> = d) -> PullRequestInfo => into;
}
