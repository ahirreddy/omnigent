//! Pull request live-info polling intervals and host-offline retry backoff.

use serde_json::{Map, Value};

use super::PullRequestDetail;
use crate::client::json::Obj;
use crate::client::pull_requests::{PullRequestStatus, SessionPullRequest};

pub const PULL_REQUEST_POLL_MS: u64 = 5_000;
pub const PULL_REQUEST_TRACKING_POLL_MS: u64 = 10_000;
pub const PULL_REQUEST_LIST_POLL_MS: u64 = 30_000;
pub const HOST_OFFLINE_RETRIES: u32 = 12;
const HOST_OFFLINE_MAX_DELAY_MS: u64 = 15_000;

client_records! {
    [Clone, Copy, Default, PartialEq, Eq, Hash] uniffi pub struct PullRequestPolling {
        panel_ms: Option<u64>, list_ms: Option<u64>, linked_ms: Option<u64>,
    }
}

impl PullRequestPolling {
    pub const WITHOUT_INFO: Self = Self {
        panel_ms: Some(PULL_REQUEST_POLL_MS),
        list_ms: Some(PULL_REQUEST_LIST_POLL_MS),
        linked_ms: None,
    };
}

impl_fns! {
    PullRequestPolling {
        pub(super) fn of(object: &Map<String, Value>, pull_request: Option<&PullRequestDetail>, linked: &[SessionPullRequest]) -> Result<Self, String> => {
            let obj = Obj(object);
            let list_ms = pull_request.is_none_or(|pr| is_open(pr.status)).then_some(PULL_REQUEST_LIST_POLL_MS);
            let panel_ms = if obj.bool("tracking_available")? { Some(PULL_REQUEST_TRACKING_POLL_MS) } else { panel_interval(obj, pull_request)? };
            let selected = pull_request.map(|pr| pr.url.as_str());
            let others = linked.iter().filter(|r| Some(r.url.as_str()) != selected).map(|r| r.status);
            Ok(Self { panel_ms, list_ms, linked_ms: linked_poll_ms(others.chain(pull_request.map(|pr| pr.status))) })
        };
    }
}

fns! {
    const fn is_open(status: PullRequestStatus) -> bool => matches!(status, PullRequestStatus::Open | PullRequestStatus::Draft);
    fn panel_interval(obj: Obj<'_>, pull_request: Option<&PullRequestDetail>) -> Result<Option<u64>, String> => {
        let poll = Some(PULL_REQUEST_POLL_MS);
        let available = obj.bool("available")?;
        let authenticated = super::is_authenticated(obj, obj.obj("auth")?)?;
        if !available || !authenticated || obj.nested("repo", "name_with_owner")?.is_none() { return Ok(poll); }
        let Some(pr) = pull_request else { return Ok(poll); };
        let warned = obj.get("warnings").and_then(Value::as_array).is_some_and(|w| !w.is_empty());
        if warned || pr.checks.partial || pr.comments_partial { return Ok(poll); }
        Ok((is_open(pr.status) && (pr.checks.pending > 0 || pr.checks.total == 0)).then_some(PULL_REQUEST_POLL_MS))
    };
    #[must_use]
    pub fn linked_poll_ms(statuses: impl IntoIterator<Item = PullRequestStatus>) -> Option<u64> =>
        statuses.into_iter().any(|s| !matches!(s, PullRequestStatus::Merged | PullRequestStatus::Closed)).then_some(PULL_REQUEST_LIST_POLL_MS);
    #[must_use]
    #[cfg_attr(feature = "uniffi", uniffi::export(name = "pull_request_host_offline_retry_ms"))]
    pub fn host_offline_retry_delay_ms(attempt: u32) -> Option<u64> =>
        (attempt <= HOST_OFFLINE_RETRIES).then(|| 1_000_u64.checked_shl(attempt).unwrap_or(u64::MAX).min(HOST_OFFLINE_MAX_DELAY_MS));
}
