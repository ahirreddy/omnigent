//! A pull request's changed files, patches and commits, read through the session's host.

use serde_json::Value;
use url::Url;

use super::{PullRequestPatch, decode_patch, github_resource};
use crate::client::json::Obj;
use crate::client::requests::{invalid_input, malformed, malformed_detail, rejected};
use crate::client::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

/// The most commits the server lists for one pull request (GitHub's own limit).
pub const PULL_REQUEST_COMMITS_LIMIT: u64 = 250;

/// What a commit read says when the server or host predates the commit routes.
pub const COMMITS_UNSUPPORTED: &str =
    "This Omnigent server doesn't support pull request commits. Update it to browse commits.";

/// What "Changes since" says when the server or host predates the compare route.
pub const COMPARE_UNSUPPORTED: &str =
    "Showing changes since a commit needs an updated Omnigent server and host.";

/// The revision a read is pinned to: the base and head the panel shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Revision<'a> {
    pub base_sha: &'a str,
    pub head_sha: &'a str,
}

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] #[cfg_attr(feature = "uniffi", uniffi(name = "PullRequestFileStatus"))] pub enum ChangedFileStatus => "How a file changed in the pull request." {
        Created, Modified, Deleted, Renamed,
    }
}

impl ChangedFileStatus {
    fn parse(value: Option<&str>) -> Self {
        match value {
            Some("created") => Self::Created,
            Some("deleted") => Self::Deleted,
            Some("renamed") => Self::Renamed,
            _ => Self::Modified,
        }
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "PullRequestChangedFile"))] pub struct ChangedFile => "Changed file in a pull request." {
        pub path: String, pub status: ChangedFileStatus,
        pub lines_added: Option<u64>, pub lines_removed: Option<u64>, pub previous_path: Option<String>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PullRequestChanges => "Pull request changed files listing." {
        pub available: bool, pub files: Vec<ChangedFile>, pub has_more: bool,
        pub warning: Option<String>, pub total_count: Option<u64>,
        pub head_sha: Option<String>, pub base_sha: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PullRequestFileContents => "Before/after file text for context expansion." {
        pub path: String, pub before: Option<String>, pub after: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CommitHeadOf => "Another PR headed by a commit." {
        pub number: u64, pub url: Option<String>, pub state: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PullRequestCommit => "One commit of the pull request." {
        pub sha: String, pub title: String, pub author: Option<String>,
        pub date: Option<String>, pub head_of: Vec<CommitHeadOf>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PullRequestCommits => "The pull request's commits, oldest first." {
        pub commits: Vec<PullRequestCommit>, pub has_more: bool,
    }
}

fn pinned_query(
    pr_url: Option<&str>,
    revision: Option<Revision<'_>>,
) -> Vec<(&'static str, String)> {
    let Some(url) = pr_url else {
        return Vec::new();
    };
    let mut query = vec![("pr_url", url.to_owned())];
    if let Some(revision) = revision
        && !revision.base_sha.is_empty()
        && !revision.head_sha.is_empty()
    {
        query.push(("base_sha", revision.base_sha.to_owned()));
        query.push(("head_sha", revision.head_sha.to_owned()));
    }
    query
}

/// Decodes a `/changes` body.
pub fn decode_changes(value: &Value) -> Result<PullRequestChanges, String> {
    let obj = Obj::of(value, "changes")?;
    let files = obj.map_objs("data", |file| {
        decode_obj! { file => ChangedFile {
            path: req_str, status = ChangedFileStatus::parse(file.str("status")?.as_deref()),
            lines_added: opt_u64, lines_removed: opt_u64, previous_path: str,
        }}
    })?;
    decode_obj! { obj => PullRequestChanges {
        available = true, = files, has_more: bool, warning: non_empty,
        total_count: opt_u64, head_sha: str, base_sha: str,
    }}
}

/// Decodes a `/commits` body.
pub fn decode_commits(value: &Value) -> Result<PullRequestCommits, String> {
    let obj = Obj::of(value, "commits")?;
    let commits = obj.map_objs("data", |commit| {
        decode_obj! { commit => PullRequestCommit {
            sha: req_str, title: str_or, author: str, date: str,
            head_of: map_objs("head_of", |pr| decode_obj! { pr => CommitHeadOf { number: req_u64, url: str, state: str } }),
        }}
    })?;
    decode_obj! { obj => PullRequestCommits { = commits, has_more: bool } }
}

fn decode_file_contents(value: &Value) -> Result<PullRequestFileContents, String> {
    let obj = Obj::of(value, "session.github.file_diff")?;
    decode_obj! { obj => PullRequestFileContents { path: req_str, before: str, after: str } }
}

fn file_segments(path: &str) -> Result<Vec<&str>, SessionError> {
    let segments: Vec<&str> = path.split('/').collect();
    if path.is_empty()
        || segments
            .iter()
            .any(|segment| segment.is_empty() || *segment == "." || *segment == "..")
    {
        return Err(invalid_input("That file path can't be read."));
    }
    Ok(segments)
}

fn unless_missing<T>(result: Result<T, SessionError>) -> Result<Option<T>, SessionError> {
    match result {
        Ok(value) => Ok(Some(value)),
        Err(SessionError::Rejected { status: 404, .. }) => Ok(None),
        Err(error) => Err(error),
    }
}

impl<T: HttpTransport> ClientCore<T> {
    async fn github_get_opt<R>(
        &self,
        session_id: &str,
        resource: &str,
        query: &[(&str, String)],
        decode: impl FnOnce(&Value) -> Result<R, String>,
    ) -> Result<Option<R>, SessionError> {
        let path = github_resource(session_id, resource)?;
        let result = self.host_resource_read(&path, query).await;
        self.dispatch();
        let Some(value) = unless_missing(result)? else {
            return Ok(None);
        };
        decode(&value).map(Some).map_err(malformed(&path))
    }

    /// The pull request's changed files, pinned to `revision` when given.
    pub async fn pull_request_changes(
        &self,
        session_id: &str,
        pr_url: Option<&str>,
        revision: Option<Revision<'_>>,
    ) -> Result<PullRequestChanges, SessionError> {
        let query = pinned_query(pr_url, revision);
        Ok(self
            .github_get_opt(session_id, "changes", &query, decode_changes)
            .await?
            .unwrap_or_default())
    }

    /// The whole of `pr_url` as one unified-diff patch, pinned to `revision` when given; the answer names the revision it was read at.
    pub async fn pull_request_patch(
        &self,
        session_id: &str,
        pr_url: Option<&str>,
        revision: Option<Revision<'_>>,
    ) -> Result<PullRequestPatch, SessionError> {
        let path = github_resource(session_id, "diff")?;
        let value = dispatch!(
            self,
            self.host_resource_read(&path, &pinned_query(pr_url, revision))
                .await
        )?;
        decode_patch(&value).map_err(malformed(&path))
    }

    /// One file's text before and after the pull request, for expanding unchanged context.
    pub async fn pull_request_file_contents(
        &self,
        session_id: &str,
        file: &str,
        base: Option<&str>,
        pr_url: Option<&str>,
        previous_path: Option<&str>,
        revision: Option<Revision<'_>>,
    ) -> Result<PullRequestFileContents, SessionError> {
        let path = github_resource(session_id, "diff")?;
        let segments = file_segments(file)?;
        let mut query: Vec<(&str, String)> = Vec::new();
        let mut put = |name: &'static str, value: Option<&str>| {
            if let Some(value) = value.filter(|value| !value.is_empty()) {
                query.push((name, value.to_owned()));
            }
        };
        put("base", base);
        put("pr_url", pr_url);
        put("previous_path", previous_path);
        put("head_sha", revision.map(|revision| revision.head_sha));
        put("base_sha", revision.map(|revision| revision.base_sha));
        let value = dispatch!(
            self,
            self.host_resource_read_at(&path, &segments, &query).await
        )?;
        decode_file_contents(&value).map_err(malformed(&path))
    }

    /// The pull request's commits at `head_sha`, oldest first; `None` when the server or host predates the commit routes (it answers `404`).
    pub async fn pull_request_commits(
        &self,
        session_id: &str,
        pr_url: &str,
        head_sha: &str,
    ) -> Result<Option<PullRequestCommits>, SessionError> {
        let query = [
            ("pr_url", pr_url.to_owned()),
            ("head_sha", head_sha.to_owned()),
        ];
        self.github_get_opt(session_id, "commits", &query, decode_commits)
            .await
    }

    /// One commit's patch, read by its full id; `None` when the server or host predates the commit routes.
    pub async fn pull_request_commit_diff(
        &self,
        session_id: &str,
        pr_url: &str,
        commit_sha: &str,
    ) -> Result<Option<PullRequestPatch>, SessionError> {
        let query = [
            ("pr_url", pr_url.to_owned()),
            ("commit_sha", commit_sha.to_owned()),
        ];
        self.github_get_opt(session_id, "commit-diff", &query, decode_patch)
            .await
    }

    /// The pull request's changes after `from_sha`, one of its commits, up to `head_sha`.
    pub async fn pull_request_compare_diff(
        &self,
        session_id: &str,
        pr_url: &str,
        from_sha: &str,
        head_sha: &str,
    ) -> Result<PullRequestPatch, SessionError> {
        let query = [
            ("pr_url", pr_url.to_owned()),
            ("head_sha", head_sha.to_owned()),
            ("from_sha", from_sha.to_owned()),
        ];
        self.github_get_opt(session_id, "compare-diff", &query, decode_patch)
            .await?
            .ok_or_else(|| rejected(404, COMPARE_UNSUPPORTED))
    }
}

pub(super) fn append_segments(url: &str, segments: &[&str]) -> Result<String, SessionError> {
    let mut parsed =
        Url::parse(url).map_err(|error| malformed_detail(format!("the request URL: {error}")))?;
    parsed
        .path_segments_mut()
        .map_err(|()| malformed_detail("the request URL cannot carry a path"))?
        .extend(segments);
    Ok(parsed.into())
}
