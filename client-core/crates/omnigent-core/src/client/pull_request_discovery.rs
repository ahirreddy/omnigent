//! Host-side branch discovery, list statistics, reviewer search and reference lookup.

use super::pull_request_edits::{Capped, ReviewCandidate, decode_candidates};
use super::pull_requests::PullRequestStatus;
use super::workspace_pull_requests::method_missing;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::HashSet;
use url::Url;

fn malformed(method: &str) -> SessionError {
    SessionError::MalformedResponse {
        detail: format!("{method} returned an invalid pull request result."),
    }
}

fn identity(value: &str) -> Option<(&str, u64)> {
    let url = Url::parse(value).ok()?;
    if url.scheme() != "https"
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return None;
    }
    let path = value.trim_end_matches('/').rsplit_once("/pull/")?;
    let number = path.1.parse::<u64>().ok().filter(|n| *n > 0)?;
    let relative = url.path().trim_matches('/').split('/').collect::<Vec<_>>();
    if !matches!(relative.as_slice(), [owner,repo,"pull",_] if !owner.is_empty() && !repo.is_empty())
    {
        return None;
    }
    Some((path.0, number))
}

/// A provider-verified pull request summary, usable without opening the full detail.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "DiscoveredPullRequest"))]
pub struct Candidate {
    /// Canonical provider URL.
    pub url: String,
    /// Provider number.
    pub number: u64,
    /// Display title.
    pub title: String,
    /// Reported lifecycle.
    pub status: PullRequestStatus,
}

impl Candidate {
    fn read(value: &Value) -> Option<Self> {
        let url = value["url"].as_str()?;
        let (_, number) = identity(url)?;
        if value["number"].as_u64() != Some(number) {
            return None;
        }
        let state = value["state"].as_str()?;
        if !matches!(state, "OPEN" | "MERGED" | "CLOSED") {
            return None;
        }
        Some(Self {
            url: url.to_owned(),
            number,
            title: value["title"].as_str().unwrap_or_default().to_owned(),
            status: PullRequestStatus::of(Some(state), value["is_draft"].as_bool() == Some(true)),
        })
    }
}

/// Comparable statistics for one exact list entry.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Deserialize)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "PullRequestListStat"))]
pub struct Stats {
    /// Which provider URL was read.
    pub url: String,
    /// Added lines.
    pub additions: Option<u64>,
    /// Removed lines.
    pub deletions: Option<u64>,
    /// Number of changed files.
    pub changed_files: Option<u64>,
    /// Provider-supplied last update time.
    pub updated_at: Option<String>,
}

/// A reference or person the provider suggests at the Markdown caret.
#[derive(Clone, Debug, Eq, PartialEq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
#[cfg_attr(feature = "uniffi", uniffi(name = "PullRequestEditorCompletion"))]
pub struct Completion {
    /// Text inserted into Markdown, with its prefix.
    pub insert: String,
    /// A readable name or PR title.
    pub title: String,
}

impl<T: HttpTransport> ClientCore<T> {
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    async fn discovery(
        &self,
        session: &str,
        method: &str,
        request: &Value,
    ) -> Result<Value, SessionError> {
        self.read_served_pull_request(session, method, request)
            .await?
            .ok_or_else(|| method_missing(method))
    }

    /// The exact PRs the provider found for the workspace branch. Partial reads never select a PR automatically.
    ///
    /// # Errors
    ///
    /// The branch is invalid, the host does not offer discovery, or its response is unreadable.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn branch_pull_requests(
        &self,
        session: &str,
        branch: &str,
    ) -> Result<Capped<Candidate>, SessionError> {
        let method = "ListBranchPullRequests";
        let data = self
            .discovery(session, method, &json!({"branch":branch}))
            .await?;
        let rows = data
            .get("data")
            .and_then(Value::as_array)
            .ok_or_else(|| malformed(method))?;
        let mut seen = HashSet::new();
        let items: Vec<_> = rows
            .iter()
            .filter_map(Candidate::read)
            .filter(|row| seen.insert(row.url.clone()))
            .collect();
        let has_more = data.get("has_more").and_then(Value::as_bool) != Some(false)
            || items.len() != rows.len();
        Ok(Capped { items, has_more })
    }

    /// Look up an explicit provider reference and verify its identity.
    ///
    /// # Errors
    ///
    /// The host lacks the method, or the reference or returned identity is invalid.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn lookup_pull_request(
        &self,
        session: &str,
        url: &str,
    ) -> Result<Candidate, SessionError> {
        let method = "LookupPullRequest";
        if identity(url).is_none() {
            return Err(SessionError::InvalidInput {
                reason: "Enter a complete pull request URL.".into(),
            });
        }
        let value = self
            .discovery(session, method, &json!({"pr_url":url}))
            .await?;
        Candidate::read(&value)
            .filter(|row| {
                value.get("object").and_then(Value::as_str)
                    == Some("session.github.pull_request_lookup")
                    && row.url == url
            })
            .ok_or_else(|| malformed(method))
    }

    /// Gets diff sizes and update dates for a bounded group of PRs on the same host.
    ///
    /// # Errors
    ///
    /// A request or response names an invalid PR or a different host.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn pull_request_list_stats(
        &self,
        session: &str,
        urls: &[String],
    ) -> Result<Vec<Stats>, SessionError> {
        let method = "GetPullRequestListStats";
        let hosts = urls
            .iter()
            .filter_map(|item| Url::parse(item).ok()?.host_str().map(str::to_lowercase))
            .collect::<HashSet<_>>();
        if !(1..=50).contains(&urls.len())
            || hosts.len() != 1
            || urls.iter().any(|u| identity(u).is_none())
        {
            return Err(SessionError::InvalidInput {
                reason: "Choose up to 50 pull requests on one provider host.".into(),
            });
        }
        let value = self
            .discovery(session, method, &json!({"pr_urls":urls}))
            .await?;
        let stats: Vec<Stats> = serde_json::from_value(
            value
                .get("data")
                .cloned()
                .ok_or_else(|| malformed(method))?,
        )
        .map_err(|_| malformed(method))?;
        if value.get("object").and_then(Value::as_str) != Some("list")
            || stats.iter().any(|row| !urls.contains(&row.url))
        {
            return Err(malformed(method));
        }
        Ok(stats)
    }

    /// Searches PR references or mentionable people in the displayed PR’s repository.
    ///
    /// # Errors
    ///
    /// The host is unavailable, the input is too long, or the response has the wrong kind.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn pull_request_completions(
        &self,
        session: &str,
        url: &str,
        references: bool,
        query: &str,
    ) -> Result<Vec<Completion>, SessionError> {
        let method = "SearchCompletions";
        if query.chars().count() > 256 {
            return Err(SessionError::InvalidInput {
                reason: "The completion query is too long.".into(),
            });
        }
        let (kind, list) = if references {
            ("REFERENCE", "pull_requests")
        } else {
            ("MENTION", "people")
        };
        let answer = self
            .discovery(
                session,
                method,
                &json!({"pr_url":url,"kind":format!("COMPLETION_KIND_{kind}"),"text":query}),
            )
            .await?;
        if answer.get("kind").and_then(Value::as_str) != Some(kind.to_ascii_lowercase().as_str()) {
            return Err(malformed(method));
        }
        let rows = answer
            .get(list)
            .and_then(Value::as_array)
            .ok_or_else(|| malformed(method))?;
        let repo = identity(url).map(|(repo, _)| repo);
        Ok(rows
            .iter()
            .filter_map(|row| {
                if references {
                    let candidate = Candidate::read(row)?;
                    if repo.is_none() || identity(&candidate.url).map(|(repo, _)| repo) != repo {
                        return None;
                    }
                    Some(Completion {
                        insert: format!("#{}", candidate.number),
                        title: candidate.title,
                    })
                } else {
                    let login = row["login"].as_str()?;
                    if login.is_empty()
                        || !login
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
                    {
                        return None;
                    }
                    Some(Completion {
                        insert: format!("@{login}"),
                        title: row["name"].as_str().unwrap_or(login).to_owned(),
                    })
                }
            })
            .collect())
    }

    /// Searches authorized repository users and teams for the active reviewer picker.
    ///
    /// # Errors
    ///
    /// The search was rejected or did not return a valid list.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn search_pull_request_reviewers(
        &self,
        session: &str,
        url: &str,
        text: &str,
    ) -> Result<Capped<ReviewCandidate>, SessionError> {
        let method = "SearchReviewers";
        if text.chars().count() > 256 {
            return Err(SessionError::InvalidInput {
                reason: "Reviewer searches can contain up to 256 characters.".into(),
            });
        }
        let answer = self
            .discovery(
                session,
                method,
                &json!({"pr_url":url,"text":text,"page_size":20}),
            )
            .await?;
        if !answer.get("data").is_some_and(Value::is_array) {
            return Err(malformed(method));
        }
        decode_candidates(&answer).map_err(|_| malformed(method))
    }
}
