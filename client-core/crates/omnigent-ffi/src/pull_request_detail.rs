//! Pull request live detail and panel reads.

pub use omnigent_core::pull_request_detail::{
    PullRequestAvailability, PullRequestCondition, PullRequestDetail, PullRequestInfo,
};
pub use omnigent_core::pull_requests::{
    PanelFeatures, PullRequestStatus, SessionPullRequest, SessionPullRequests,
};

use crate::client::ClientCore;
use crate::macros::session_methods;

session_methods! {
    fwd panel_features() -> PanelFeatures;
    fwd session_pull_requests(session_id: String = r) -> SessionPullRequests;
    fwd pull_request_info(session_id: String = r, pr_url: Option<String> = d) -> PullRequestInfo;
}
