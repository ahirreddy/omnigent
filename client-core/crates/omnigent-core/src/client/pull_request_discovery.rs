//! Host-side branch discovery, list statistics, reviewer search and reference lookup.

use std::collections::HashSet;

use serde::Deserialize;
use serde_json::{Value, json};
use url::Url;

use super::SessionError;
use super::pull_request_edits::{Capped, ReviewCandidate, decode_candidates};
use super::pull_requests::PullRequestStatus;
use super::requests::{invalid_input, malformed_detail};
use super::workspace_pull_requests::method_missing;

client_records! {
    uniffi("DiscoveredPullRequest") pub struct Candidate { url: String, number: u64, title: String, status: PullRequestStatus }
    [Clone, PartialEq, Eq, Hash, Deserialize] uniffi("PullRequestListStat") pub struct Stats {
        url: String, additions: Option<u64>, deletions: Option<u64>, changed_files: Option<u64>, updated_at: Option<String>,
    }
    uniffi("PullRequestEditorCompletion") pub struct Completion { insert: String, title: String }
}
impl_fns! {
    Candidate {
        fn read(value: &Value) -> Option<Self> => {
            let url = value["url"].as_str()?;
            let (_, number) = identity(url)?;
            if value["number"].as_u64() != Some(number) { return None; }
            let state = value["state"].as_str()?;
            if !matches!(state, "OPEN" | "MERGED" | "CLOSED") { return None; }
            Some(Self {
                url: url.to_owned(), number, title: value["title"].as_str().unwrap_or_default().to_owned(),
                status: PullRequestStatus::of(Some(state), value["is_draft"].as_bool() == Some(true)),
            })
        };
    }
}
fns! {
    fn malformed(method: &str) -> SessionError => malformed_detail(format!("{method} returned an invalid pull request result."));
    fn identity(value: &str) -> Option<(&str, u64)> => {
        let url = Url::parse(value).ok()?;
        if url.scheme() != "https" || url.host_str().is_none() || !url.username().is_empty()
            || url.password().is_some() || url.query().is_some() || url.fragment().is_some()
        { return None; }
        let path = value.trim_end_matches('/').rsplit_once("/pull/")?;
        let number = path.1.parse::<u64>().ok().filter(|n| *n > 0)?;
        let relative: Vec<_> = url.path().trim_matches('/').split('/').collect();
        matches!(relative.as_slice(), [owner, repo, "pull", _] if !owner.is_empty() && !repo.is_empty()).then_some((path.0, number))
    };
}
client_methods! {
    async fn discovery(&self, session: &str, method: &str, request: &Value) -> Value =>
        self.read_served_pull_request(session, method, request).await?.ok_or_else(|| method_missing(method));
    pub async fn branch_pull_requests(&self, session: &str, branch: &str) -> Capped<Candidate> => {
        let method = "ListBranchPullRequests";
        let data = self.discovery(session, method, &json!({"branch": branch})).await?;
        let rows = data.get("data").and_then(Value::as_array).ok_or_else(|| malformed(method))?;
        let mut seen = HashSet::new();
        let items: Vec<_> = rows.iter().filter_map(Candidate::read).filter(|r| seen.insert(r.url.clone())).collect();
        let has_more = data.get("has_more").and_then(Value::as_bool) != Some(false) || items.len() != rows.len();
        Ok(Capped { items, has_more })
    };
    pub async fn lookup_pull_request(&self, session: &str, url: &str) -> Candidate => {
        let method = "LookupPullRequest";
        if identity(url).is_none() { return Err(invalid_input("Enter a complete pull request URL.")); }
        let value = self.discovery(session, method, &json!({"pr_url": url})).await?;
        Candidate::read(&value)
            .filter(|r| value.get("object").and_then(Value::as_str) == Some("session.github.pull_request_lookup") && r.url == url)
            .ok_or_else(|| malformed(method))
    };
    pub async fn pull_request_list_stats(&self, session: &str, urls: &[String]) -> Vec<Stats> => {
        let method = "GetPullRequestListStats";
        let hosts: HashSet<_> = urls.iter().filter_map(|i| Url::parse(i).ok()?.host_str().map(str::to_lowercase)).collect();
        if !(1..=50).contains(&urls.len()) || hosts.len() != 1 || urls.iter().any(|u| identity(u).is_none()) {
            return Err(invalid_input("Choose up to 50 pull requests on one provider host."));
        }
        let value = self.discovery(session, method, &json!({"pr_urls": urls})).await?;
        let stats: Vec<Stats> = serde_json::from_value(value.get("data").cloned().ok_or_else(|| malformed(method))?).map_err(|_| malformed(method))?;
        if value.get("object").and_then(Value::as_str) != Some("list") || stats.iter().any(|r| !urls.contains(&r.url)) {
            return Err(malformed(method));
        }
        Ok(stats)
    };
    pub async fn pull_request_completions(&self, session: &str, url: &str, references: bool, query: &str) -> Vec<Completion> => {
        let method = "SearchCompletions";
        if query.chars().count() > 256 { return Err(invalid_input("The completion query is too long.")); }
        let (kind, list) = if references { ("REFERENCE", "pull_requests") } else { ("MENTION", "people") };
        let answer = self.discovery(session, method, &json!({"pr_url": url, "kind": format!("COMPLETION_KIND_{kind}"), "text": query})).await?;
        if answer.get("kind").and_then(Value::as_str) != Some(kind.to_ascii_lowercase().as_str()) { return Err(malformed(method)); }
        let rows = answer.get(list).and_then(Value::as_array).ok_or_else(|| malformed(method))?;
        let repo = identity(url).map(|(r, _)| r);
        Ok(rows.iter().filter_map(|row| if references {
            let c = Candidate::read(row)?;
            (repo.is_some() && identity(&c.url).map(|(r, _)| r) == repo)
                .then(|| Completion { insert: format!("#{}", c.number), title: c.title })
        } else {
            let login = row["login"].as_str()?;
            (!login.is_empty() && login.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.')))
                .then(|| Completion { insert: format!("@{login}"), title: row["name"].as_str().unwrap_or(login).to_owned() })
        }).collect())
    };
    pub async fn search_pull_request_reviewers(&self, session: &str, url: &str, text: &str) -> Capped<ReviewCandidate> => {
        let method = "SearchReviewers";
        if text.chars().count() > 256 { return Err(invalid_input("Reviewer searches can contain up to 256 characters.")); }
        let answer = self.discovery(session, method, &json!({"pr_url": url, "text": text, "page_size": 20})).await?;
        if !answer.get("data").is_some_and(Value::is_array) { return Err(malformed(method)); }
        decode_candidates(&answer).map_err(|_| malformed(method))
    };
}
