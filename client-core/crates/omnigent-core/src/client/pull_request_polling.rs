//! How often a reader re-reads a pull request's live info, as the web polls it (`computePullRequestPollInterval`, `computeLinkedPullRequestPollInterval` and `runnerOfflineRetryDelay` in `web/src/hooks`).

use serde_json::{Map, Value};

use super::PullRequestDetail;
use crate::client::json::Obj;
use crate::client::pull_requests::{PullRequestStatus, SessionPullRequest};
use crate::macros::pub_structs;

/// While setup can still change outside the app, or checks run.
pub const PULL_REQUEST_POLL_MS: u64 = 5_000;
/// The open panel's cadence on a host that links PRs per session.
pub const PULL_REQUEST_TRACKING_POLL_MS: u64 = 10_000;
/// List rows and the composer's linked PRs.
pub const PULL_REQUEST_LIST_POLL_MS: u64 = 30_000;
/// The last host-offline retry before the reader rests (about two minutes of backoff).
pub const HOST_OFFLINE_RETRIES: u32 = 12;
const HOST_OFFLINE_MAX_DELAY_MS: u64 = 15_000;

pub_structs! {
    #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PullRequestPolling => "Poll intervals for `session.github.info` in milliseconds." {
        pub panel_ms: Option<u64>, pub list_ms: Option<u64>, pub linked_ms: Option<u64>,
    }
}

impl PullRequestPolling {
    /// Before any info was read, or after a read failed with nothing shown: the panel keeps trying and list rows keep their cadence.
    pub const WITHOUT_INFO: Self = Self {
        panel_ms: Some(PULL_REQUEST_POLL_MS),
        list_ms: Some(PULL_REQUEST_LIST_POLL_MS),
        linked_ms: None,
    };

    pub(super) fn of(
        object: &Map<String, Value>,
        pull_request: Option<&PullRequestDetail>,
        linked: &[SessionPullRequest],
    ) -> Result<Self, String> {
        let obj = Obj(object);
        let list_ms = pull_request
            .is_none_or(|pr| is_open(pr.status))
            .then_some(PULL_REQUEST_LIST_POLL_MS);
        let panel_ms = if obj.bool("tracking_available")? {
            Some(PULL_REQUEST_TRACKING_POLL_MS)
        } else {
            panel_interval(obj, pull_request)?
        };
        let selected = pull_request.map(|pr| pr.url.as_str());
        let others = linked
            .iter()
            .filter(|row| Some(row.url.as_str()) != selected)
            .map(|row| row.status);
        Ok(Self {
            panel_ms,
            list_ms,
            linked_ms: linked_poll_ms(others.chain(pull_request.map(|pr| pr.status))),
        })
    }
}

const fn is_open(status: PullRequestStatus) -> bool {
    matches!(status, PullRequestStatus::Open | PullRequestStatus::Draft)
}

fn panel_interval(
    obj: Obj<'_>,
    pull_request: Option<&PullRequestDetail>,
) -> Result<Option<u64>, String> {
    let poll = Some(PULL_REQUEST_POLL_MS);
    let available = obj.bool("available")?;
    // Hosts before `auth` send the legacy GitHub fields; only an explicit false signs out.
    let authenticated = super::is_authenticated(obj, obj.obj("auth")?)?;
    if !available || !authenticated || obj.nested("repo", "name_with_owner")?.is_none() {
        return Ok(poll);
    }
    let Some(pr) = pull_request else {
        return Ok(poll);
    };
    let warned = obj
        .get("warnings")
        .and_then(Value::as_array)
        .is_some_and(|warnings| !warnings.is_empty());
    if warned || pr.checks.partial || pr.comments_partial {
        return Ok(poll);
    }
    Ok(
        (is_open(pr.status) && (pr.checks.pending > 0 || pr.checks.total == 0))
            .then_some(PULL_REQUEST_POLL_MS),
    )
}

/// The composer's cadence over the session's linked PRs: the list cadence while any of them can still change (an unknown state counts), rest once all are merged or closed.
#[must_use]
pub fn linked_poll_ms(statuses: impl IntoIterator<Item = PullRequestStatus>) -> Option<u64> {
    statuses
        .into_iter()
        .any(|status| {
            !matches!(
                status,
                PullRequestStatus::Merged | PullRequestStatus::Closed
            )
        })
        .then_some(PULL_REQUEST_LIST_POLL_MS)
}

/// The wait before retry `attempt` (0-based) of a read that found the host offline: 1, 2, 4 and 8 seconds, then 15; `None` after retry [`HOST_OFFLINE_RETRIES`].
#[must_use]
#[cfg_attr(
    feature = "uniffi",
    uniffi::export(name = "pull_request_host_offline_retry_ms")
)]
pub fn host_offline_retry_delay_ms(attempt: u32) -> Option<u64> {
    if attempt > HOST_OFFLINE_RETRIES {
        return None;
    }
    let delay = 1_000_u64.checked_shl(attempt).unwrap_or(u64::MAX);
    Some(delay.min(HOST_OFFLINE_MAX_DELAY_MS))
}
