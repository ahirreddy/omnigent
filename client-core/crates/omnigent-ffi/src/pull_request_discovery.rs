//! Native bindings for host-provided pull request discovery and statistics.
use crate::{
    client::ClientCore, errors::CoreError, pull_request_detail::ReviewCandidates,
    pull_requests::PullRequestStatus,
};
use omnigent_core::pull_request_discovery as core;

/// A provider-verified pull request reference.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct DiscoveredPullRequest {
    /// The canonical URL.
    pub url: String,
    /// The provider's number.
    pub number: u64,
    /// Its current title.
    pub title: String,
    /// Its lifecycle state.
    pub status: PullRequestStatus,
}

impl From<core::Candidate> for DiscoveredPullRequest {
    fn from(row: core::Candidate) -> Self {
        Self {
            url: row.url,
            number: row.number,
            title: row.title,
            status: row.status.into(),
        }
    }
}

/// Branch candidates and whether the host read them all.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct BranchPullRequests {
    /// The newest candidates.
    pub candidates: Vec<DiscoveredPullRequest>,
    /// More may exist.
    pub has_more: bool,
}

/// Provider-reported line counts and last update.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct PullRequestListStat {
    /// Exact provider URL.
    pub url: String,
    /// Added lines.
    pub additions: Option<u64>,
    /// Removed lines.
    pub deletions: Option<u64>,
    /// Changed files.
    pub changed_files: Option<u64>,
    /// Last update in ISO-8601 format.
    pub updated_at: Option<String>,
}

/// A provider-backed Markdown autocomplete row.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct PullRequestEditorCompletion {
    /// Markdown text to insert.
    pub insert: String,
    /// Provider-displayed user name or pull request title.
    pub title: String,
}

#[uniffi::export]
impl ClientCore {
    /// Look up the checked-out branch's PR candidates.
    ///
    /// # Errors
    ///
    /// The session host is unavailable or refused the lookup.
    pub async fn branch_pull_requests(
        &self,
        session_id: String,
        branch: String,
    ) -> Result<BranchPullRequests, CoreError> {
        let answer = self
            .sessions()
            .branch_pull_requests(&session_id, &branch)
            .await?;
        Ok(BranchPullRequests {
            candidates: answer.items.into_iter().map(Into::into).collect(),
            has_more: answer.has_more,
        })
    }

    /// Read one explicit PR reference without linking it to the session.
    ///
    /// # Errors
    ///
    /// The host could not verify the reference.
    pub async fn lookup_pull_request(
        &self,
        session_id: String,
        pr_url: String,
    ) -> Result<DiscoveredPullRequest, CoreError> {
        self.sessions()
            .lookup_pull_request(&session_id, &pr_url)
            .await
            .map(Into::into)
            .map_err(Into::into)
    }

    /// Read diff sizes and update dates for a group of provider URLs.
    ///
    /// # Errors
    ///
    /// The batch failed or named an unexpected URL.
    pub async fn pull_request_list_stats(
        &self,
        session_id: String,
        pr_urls: Vec<String>,
    ) -> Result<Vec<PullRequestListStat>, CoreError> {
        Ok(self
            .sessions()
            .pull_request_list_stats(&session_id, &pr_urls)
            .await?
            .into_iter()
            .map(|r| PullRequestListStat {
                url: r.url,
                additions: r.additions,
                deletions: r.deletions,
                changed_files: r.changed_files,
                updated_at: r.updated_at,
            })
            .collect())
    }

    /// Looks up people or pull requests for the PR Markdown editor.
    ///
    /// # Errors
    ///
    /// The selected host did not offer or answer the search.
    pub async fn pull_request_completions(
        &self,
        session_id: String,
        pr_url: String,
        references: bool,
        query: String,
    ) -> Result<Vec<PullRequestEditorCompletion>, CoreError> {
        Ok(self
            .sessions()
            .pull_request_completions(&session_id, &pr_url, references, &query)
            .await?
            .into_iter()
            .map(|item| PullRequestEditorCompletion {
                insert: item.insert,
                title: item.title,
            })
            .collect())
    }

    /// Search the provider's candidate users and teams.
    ///
    /// # Errors
    ///
    /// The host failed to search or refused the operation.
    pub async fn search_pull_request_reviewers(
        &self,
        session_id: String,
        pr_url: String,
        text: String,
    ) -> Result<ReviewCandidates, CoreError> {
        self.sessions()
            .search_pull_request_reviewers(&session_id, &pr_url, &text)
            .await
            .map(Into::into)
            .map_err(Into::into)
    }
}
