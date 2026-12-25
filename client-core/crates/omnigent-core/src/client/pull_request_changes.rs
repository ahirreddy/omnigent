//! A pull request's changed files, patches and commits, read through the session's host.

use serde_json::Value;
use url::Url;

use super::{PullRequestPatch, decode_patch, github_resource};
use crate::client::SessionError;
use crate::client::requests::{invalid_input, malformed, malformed_detail, rejected};

pub const PULL_REQUEST_COMMITS_LIMIT: u64 = 250;
pub const COMMITS_UNSUPPORTED: &str =
    "This Omnigent server doesn't support pull request commits. Update it to browse commits.";
pub const COMPARE_UNSUPPORTED: &str =
    "Showing changes since a commit needs an updated Omnigent server and host.";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Revision<'a> {
    pub base_sha: &'a str,
    pub head_sha: &'a str,
}
client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "PullRequestFileStatus"))]
    pub enum ChangedFileStatus { Created, Modified, Deleted, Renamed }
}
client_records! {
    uniffi("PullRequestChangedFile") pub struct ChangedFile {
        path: String, status: ChangedFileStatus, lines_added: Option<u64>,
        lines_removed: Option<u64>, previous_path: Option<String>,
    }
    [Clone, Default, PartialEq, Eq, Hash] uniffi pub struct PullRequestChanges {
        available: bool, files: Vec<ChangedFile>, has_more: bool, warning: Option<String>,
        total_count: Option<u64>, head_sha: Option<String>, base_sha: Option<String>,
    }
    uniffi pub struct PullRequestFileContents { path: String, before: Option<String>, after: Option<String> }
    uniffi pub struct CommitHeadOf { number: u64, url: Option<String>, state: Option<String> }
    uniffi pub struct PullRequestCommit {
        sha: String, title: String, author: Option<String>, date: Option<String>, head_of: Vec<CommitHeadOf>,
    }
    [Clone, Default, PartialEq, Eq, Hash] uniffi pub struct PullRequestCommits { commits: Vec<PullRequestCommit>, has_more: bool }
}
impl_fns! {
    ChangedFileStatus {
        fn parse(value: Option<&str>) -> Self => match value {
            Some("created") => Self::Created, Some("deleted") => Self::Deleted,
            Some("renamed") => Self::Renamed, _ => Self::Modified,
        };
    }
}
decoders! {
    pub fn decode_changes(obj, "changes") -> PullRequestChanges {
        available = true,
        files: map_objs("data", |f| decode_obj! { f => ChangedFile {
            path: req_str, status = ChangedFileStatus::parse(f.str("status")?.as_deref()),
            lines_added: opt_u64, lines_removed: opt_u64, previous_path: str,
        }}),
        has_more: bool, warning: non_empty, total_count: opt_u64, head_sha: str, base_sha: str,
    }
    pub fn decode_commits(obj, "commits") -> PullRequestCommits {
        commits: map_objs("data", |c| decode_obj! { c => PullRequestCommit {
            sha: req_str, title: str_or, author: str, date: str,
            head_of: map_objs("head_of", |pr| decode_obj! { pr => CommitHeadOf { number: req_u64, url: str, state: str } }),
        }}),
        has_more: bool,
    }
    fn decode_file_contents(obj, "session.github.file_diff") -> PullRequestFileContents {
        path: req_str, before: str, after: str,
    }
}
fns! {
    fn pinned_query(pr_url: Option<&str>, revision: Option<Revision<'_>>) -> Vec<(&'static str, String)> => {
        let Some(url) = pr_url else { return Vec::new(); };
        let mut query = vec![("pr_url", url.to_owned())];
        if let Some(r) = revision && !r.base_sha.is_empty() && !r.head_sha.is_empty() {
            query.extend([("base_sha", r.base_sha.to_owned()), ("head_sha", r.head_sha.to_owned())]);
        }
        query
    };
    fn file_segments(path: &str) -> Result<Vec<&str>, SessionError> => {
        let segments: Vec<&str> = path.split('/').collect();
        if path.is_empty() || segments.iter().any(|s| s.is_empty() || *s == "." || *s == "..") {
            return Err(invalid_input("That file path can't be read."));
        }
        Ok(segments)
    };
    fn unless_missing [T] (result: Result<T, SessionError>) -> Result<Option<T>, SessionError> => match result {
        Ok(value) => Ok(Some(value)),
        Err(SessionError::Rejected { status: 404, .. }) => Ok(None),
        Err(error) => Err(error),
    };
    pub(super) fn append_segments(url: &str, segments: &[&str]) -> Result<String, SessionError> => {
        let mut parsed = Url::parse(url).map_err(|e| malformed_detail(format!("the request URL: {e}")))?;
        parsed.path_segments_mut().map_err(|()| malformed_detail("the request URL cannot carry a path"))?.extend(segments);
        Ok(parsed.into())
    };
}
client_methods! {
    async fn github_get_opt [R] (&self, session_id: &str, resource: &str, query: &[(&str, String)], decode: impl FnOnce(&Value) -> Result<R, String>) -> Option<R> => {
        let path = github_resource(session_id, resource)?;
        let result = dispatch!(self, self.host_resource_read(&path, query).await);
        let Some(value) = unless_missing(result)? else { return Ok(None); };
        decode(&value).map(Some).map_err(malformed(&path))
    };
    pub async fn pull_request_changes(&self, session_id: &str, pr_url: Option<&str>, revision: Option<Revision<'_>>) -> PullRequestChanges =>
        Ok(self.github_get_opt(session_id, "changes", &pinned_query(pr_url, revision), decode_changes).await?.unwrap_or_default());
    pub async fn pull_request_patch(&self, session_id: &str, pr_url: Option<&str>, revision: Option<Revision<'_>>) -> PullRequestPatch => {
        let path = github_resource(session_id, "diff")?;
        let value = dispatch!(self, self.host_resource_read(&path, &pinned_query(pr_url, revision)).await)?;
        decode_patch(&value).map_err(malformed(&path))
    };
    pub async fn pull_request_file_contents(&self, session_id: &str, file: &str, base: Option<&str>, pr_url: Option<&str>, previous_path: Option<&str>, revision: Option<Revision<'_>>) -> PullRequestFileContents => {
        let (path, segments) = (github_resource(session_id, "diff")?, file_segments(file)?);
        let query: Vec<(&str, String)> = [
            ("base", base), ("pr_url", pr_url), ("previous_path", previous_path),
            ("head_sha", revision.map(|r| r.head_sha)), ("base_sha", revision.map(|r| r.base_sha)),
        ].into_iter().filter_map(|(k, v)| v.filter(|s| !s.is_empty()).map(|s| (k, s.to_owned()))).collect();
        let value = dispatch!(self, self.host_resource_read_at(&path, &segments, &query).await)?;
        decode_file_contents(&value).map_err(malformed(&path))
    };
    pub async fn pull_request_commits(&self, session_id: &str, pr_url: &str, head_sha: &str) -> Option<PullRequestCommits> =>
        self.github_get_opt(session_id, "commits", &[("pr_url", pr_url.to_owned()), ("head_sha", head_sha.to_owned())], decode_commits).await;
    pub async fn pull_request_commit_diff(&self, session_id: &str, pr_url: &str, commit_sha: &str) -> Option<PullRequestPatch> =>
        self.github_get_opt(session_id, "commit-diff", &[("pr_url", pr_url.to_owned()), ("commit_sha", commit_sha.to_owned())], decode_patch).await;
    pub async fn pull_request_compare_diff(&self, session_id: &str, pr_url: &str, from_sha: &str, head_sha: &str) -> PullRequestPatch =>
        self.github_get_opt(session_id, "compare-diff", &[("pr_url", pr_url.to_owned()), ("head_sha", head_sha.to_owned()), ("from_sha", from_sha.to_owned())], decode_patch)
            .await?.ok_or_else(|| rejected(404, COMPARE_UNSUPPORTED));
}
