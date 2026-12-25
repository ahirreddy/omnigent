//! A pull request's changed files, patches and commits, read through the session's host.

use serde_json::{Map, Value};
use url::Url;

use super::{PullRequestPatch, decode_patch, github_resource};
use crate::client::json::{
    as_object, opt_bool_or, opt_objects, opt_str, opt_str_non_empty, opt_u64, req_str, req_u64,
};
use crate::client::requests::{invalid_input, malformed};
use crate::client::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::{pub_enums, pub_structs};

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
    /// The base commit.
    pub base_sha: &'a str,
    /// The head commit.
    pub head_sha: &'a str,
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] #[cfg_attr(feature = "uniffi", uniffi(name = "PullRequestFileStatus"))] pub enum ChangedFileStatus => "How a file changed in the pull request." {
        Created => "Added.",
        Modified => "Changed in place.",
        Deleted => "Removed.",
        Renamed => "Moved, possibly with changes.",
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
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "PullRequestChangedFile"))] pub struct ChangedFile => "One file the pull request changes, as the provider lists it." {
        pub path: String => "The current path (the new name of a renamed file).",
        pub status: ChangedFileStatus => "How it changed.",
        pub lines_added: Option<u64> => "Added lines; `None` when the provider has no line counts.",
        pub lines_removed: Option<u64> => "Removed lines; `None` when the provider has no line counts.",
        pub previous_path: Option<String> => "The old path of a renamed file.",
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PullRequestChanges => "The pull request's changed files, as the Changes list shows them." {
        pub available: bool => "`false` when the session has no workspace to read them from.",
        pub files: Vec<ChangedFile> => "The files, in the provider's order.",
        pub has_more: bool => "The provider truncated the list.",
        pub warning: Option<String> => "Why the list may be incomplete.",
        pub total_count: Option<u64> => "The provider's total changed-file count, when known.",
        pub head_sha: Option<String> => "The head the list describes, when the read was pinned and verified.",
        pub base_sha: Option<String> => "The base the list describes, when the read was pinned and verified.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PullRequestFileContents => "One file's full text before and after the pull request, for expanding context." {
        pub path: String => "The file.",
        pub before: Option<String> => "The text at the base; `None` for an added file.",
        pub after: Option<String> => "The text at the head; `None` for a deleted file.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct CommitHeadOf => "Another pull request whose head is a commit, such as a stacked PR's parent." {
        pub number: u64 => "Its number.",
        pub url: Option<String> => "Its page.",
        pub state: Option<String> => "`OPEN`, `MERGED` or `CLOSED`.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PullRequestCommit => "One commit of the pull request." {
        pub sha: String => "The full commit id.",
        pub title: String => "The first line of the message.",
        pub author: Option<String> => "The git author.",
        pub date: Option<String> => "The author date, ISO 8601.",
        pub head_of: Vec<CommitHeadOf> => "Other pull requests this commit heads.",
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct PullRequestCommits => "The pull request's commits, oldest first." {
        pub commits: Vec<PullRequestCommit> => "At most [`PULL_REQUEST_COMMITS_LIMIT`].",
        pub has_more: bool => "The pull request has more commits than listed.",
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
/// # Errors
/// A description of the first malformed field.
pub fn decode_changes(value: &Value) -> Result<PullRequestChanges, String> {
    let object = as_object(value, "changes")?;
    let files = opt_objects(object, "data")?
        .into_iter()
        .map(|file| {
            Ok(ChangedFile {
                path: req_str(file, "path")?,
                status: ChangedFileStatus::parse(opt_str(file, "status")?.as_deref()),
                lines_added: opt_u64(file, "lines_added")?,
                lines_removed: opt_u64(file, "lines_removed")?,
                previous_path: opt_str(file, "previous_path")?,
            })
        })
        .collect::<Result<_, String>>()?;
    Ok(PullRequestChanges {
        available: true,
        files,
        has_more: opt_bool_or(object, "has_more", false)?,
        warning: opt_str_non_empty(object, "warning")?,
        total_count: opt_u64(object, "total_count")?,
        head_sha: opt_str(object, "head_sha")?,
        base_sha: opt_str(object, "base_sha")?,
    })
}

fn decode_head_of(commit: &Map<String, Value>) -> Result<Vec<CommitHeadOf>, String> {
    opt_objects(commit, "head_of")?
        .into_iter()
        .map(|pr| {
            Ok(CommitHeadOf {
                number: req_u64(pr, "number")?,
                url: opt_str(pr, "url")?,
                state: opt_str(pr, "state")?,
            })
        })
        .collect()
}

/// Decodes a `/commits` body.
/// # Errors
/// A description of the first malformed field.
pub fn decode_commits(value: &Value) -> Result<PullRequestCommits, String> {
    let object = as_object(value, "commits")?;
    let commits = opt_objects(object, "data")?
        .into_iter()
        .map(|commit| {
            Ok(PullRequestCommit {
                sha: req_str(commit, "sha")?,
                title: opt_str(commit, "title")?.unwrap_or_default(),
                author: opt_str(commit, "author")?,
                date: opt_str(commit, "date")?,
                head_of: decode_head_of(commit)?,
            })
        })
        .collect::<Result<_, String>>()?;
    Ok(PullRequestCommits {
        commits,
        has_more: opt_bool_or(object, "has_more", false)?,
    })
}

fn decode_file_contents(value: &Value) -> Result<PullRequestFileContents, String> {
    let object = as_object(value, "session.github.file_diff")?;
    Ok(PullRequestFileContents {
        path: req_str(object, "path")?,
        before: opt_str(object, "before")?,
        after: opt_str(object, "after")?,
    })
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
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; [`SessionError::Rejected`] with the host's reason (a revision the PR moved past among them); [`SessionError::HostOffline`]; the read errors; [`SessionError::MalformedResponse`].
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
    /// # Errors
    /// As [`ClientCore::pull_request_changes`], with a `404` an error.
    pub async fn pull_request_patch(
        &self,
        session_id: &str,
        pr_url: Option<&str>,
        revision: Option<Revision<'_>>,
    ) -> Result<PullRequestPatch, SessionError> {
        let path = github_resource(session_id, "diff")?;
        let query = pinned_query(pr_url, revision);
        let result = self.host_resource_read(&path, &query).await;
        self.dispatch();
        decode_patch(&result?).map_err(malformed(&path))
    }

    /// One file's text before and after the pull request, for expanding unchanged context.
    /// # Errors
    /// [`SessionError::InvalidInput`] for a path with empty, `.` or `..` segments; otherwise as [`ClientCore::pull_request_patch`].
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
        let result = self.host_resource_read_at(&path, &segments, &query).await;
        self.dispatch();
        decode_file_contents(&result?).map_err(malformed(&path))
    }

    /// The pull request's commits at `head_sha`, oldest first; `None` when the server or host predates the commit routes (it answers `404`).
    /// # Errors
    /// As [`ClientCore::pull_request_patch`], except a `404`.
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
    /// # Errors
    /// As [`ClientCore::pull_request_commits`].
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
    /// # Errors
    /// As [`ClientCore::pull_request_patch`]; a server or host without the route is [`SessionError::Rejected`] with [`COMPARE_UNSUPPORTED`].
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
            .ok_or_else(|| SessionError::Rejected {
                status: 404,
                message: COMPARE_UNSUPPORTED.to_owned(),
            })
    }
}

pub(super) fn append_segments(url: &str, segments: &[&str]) -> Result<String, SessionError> {
    let mut parsed = Url::parse(url).map_err(|error| SessionError::MalformedResponse {
        detail: format!("the request URL: {error}"),
    })?;
    parsed
        .path_segments_mut()
        .map_err(|()| SessionError::MalformedResponse {
            detail: "the request URL cannot carry a path".to_owned(),
        })?
        .extend(segments);
    Ok(parsed.into())
}
