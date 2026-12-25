//! Server-side session search (`GET /v1/sessions?search_query=`), for the command palette's title matches beyond the loaded list and its "In messages" group.

use omnigent_protocol::FromWire;
use omnigent_protocol::sessions::SessionList;

use super::requests::{malformed_detail, page_query};
use super::sessions::{SessionProjection, SessionSummary};
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

client_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum SearchScope => "Which matches a search returns." {
        Title, Content,
    }
}

impl SearchScope {
    const fn wire(self) -> &'static str {
        match self {
            Self::Title => "title",
            Self::Content => "content",
        }
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// The first `limit` sessions matching `query` in `scope`, archived included, most recent first.
    pub async fn search_sessions(
        &self,
        query: &str,
        scope: SearchScope,
        limit: u32,
    ) -> Result<Vec<SessionSummary>, SessionError> {
        dispatch!(
            self,
            self.search(Some((query, scope)), true, None, limit).await
        )
        .map(|page| page.sessions)
    }

    /// The latest sessions for the palette, including archived sessions, without changing the sidebar.
    pub async fn recent_palette_sessions(
        &self,
        limit: u32,
    ) -> Result<Vec<SessionSummary>, SessionError> {
        dispatch!(self, self.search(None, true, None, limit).await).map(|page| page.sessions)
    }

    /// The page after `after` (the first when `None`) of up to `limit` sessions matching `query` in `scope`, archived ones only when `include_archived`, most recent first.
    pub async fn search_session_page(
        &self,
        query: &str,
        scope: SearchScope,
        include_archived: bool,
        after: Option<&str>,
        limit: u32,
    ) -> Result<SessionSearchPage, SessionError> {
        dispatch!(
            self,
            self.search(Some((query, scope)), include_archived, after, limit)
                .await
        )
    }

    async fn search(
        &self,
        filter: Option<(&str, SearchScope)>,
        include_archived: bool,
        after: Option<&str>,
        limit: u32,
    ) -> Result<SessionSearchPage, SessionError> {
        let mut parameters = page_query(after, limit)?;
        if let Some((query, scope)) = filter {
            if query.trim().is_empty() {
                return Ok(SessionSearchPage::default());
            }
            parameters.push(("search_query", query.trim().to_owned()));
            parameters.push(("search_scope", scope.wire().to_owned()));
        }
        parameters.extend([
            ("sort_by", "updated_at".to_owned()),
            ("include_archived", include_archived.to_string()),
            ("visibility", "all".to_owned()),
        ]);
        let response = self
            .read(self.prepare("GET", "/v1/sessions", &parameters, None)?)
            .await?;
        let page = SessionList::from_json(&response.body)
            .map_err(|error| malformed_detail(format!("/v1/sessions?search_query: {error}")))?;
        let state = lock(&self.state);
        let sessions = page
            .data
            .iter()
            .map(|row| {
                SessionProjection::from_list_item(row)
                    .summary(state.summaries.get(&row.id))
                    .map_err(malformed_detail)
            })
            .collect::<Result<Vec<_>, _>>()?;
        let next_cursor = page
            .last_id
            .filter(|cursor| page.has_more && !cursor.is_empty());
        Ok(SessionSearchPage {
            sessions,
            next_cursor,
        })
    }
}

pub_structs! {
    #[derive(Debug, Clone, Default)] pub struct SessionSearchPage => "One page of a session search." {
        pub sessions: Vec<SessionSummary>, pub next_cursor: Option<String>,
    }
}

#[cfg(test)]
mod tests {
    use super::SearchScope;
    use crate::client::test_support::prelude::*;

    #[test]
    fn search_scopes_recents_paging_and_validation() {
        let c = core_ok("/v1/sessions", "[5]");
        let bad = run(c.search_sessions("x", SearchScope::Title, 10));
        let r0 = c.transport().taken().pop().unwrap();
        c.transport().ok("/v1/sessions", r#"{"data":[{"id":"a","title":"Archived","archived":true,"status":"idle","created_at":1,"pull_requests_synced":true}],"has_more":false}"#);
        let rec = run(c.recent_palette_sessions(5)).unwrap();
        let r1 = c.transport().taken().pop().unwrap();
        c.transport().ok("/v1/sessions", r#"{"data":[{"id":"a","status":"idle","created_at":1,"title":"Deploy","search_snippet":"...the rollout..."}],"has_more":false}"#);
        let found = run(c.search_sessions(" rollout ", SearchScope::Content, 10)).unwrap();
        let r2 = c.transport().taken().pop().unwrap();
        let before = c.transport().taken().len();
        let blank = run(c.search_sessions("  ", SearchScope::Title, 10));
        let after_blank = c.transport().taken().len();
        c.transport().ok("/v1/sessions", r#"{"data":[{"id":"a","status":"idle","created_at":1,"title":"Lead"}],"has_more":true,"last_id":"a"}"#);
        let page =
            run(c.search_session_page("lead", SearchScope::Title, false, Some("z"), 20)).unwrap();
        let r3 = c.transport().taken().pop().unwrap();
        let bad_page = run(c.search_session_page("lead", SearchScope::Title, false, Some(""), 20));
        asserts! { rec[0].is_archived; rec[0].pull_requests_synced; }
        chk! {
            bad => Err(SessionError::MalformedResponse { detail }) if detail.contains("search_query");
            bad_page => Err(SessionError::InvalidPagination);
        }
        eqs! {
            (path_of(&r0).as_str(), query_value(&r0, "search_scope").as_deref()) => ("/v1/sessions", Some("title"));
            (query_value(&r1, "include_archived").as_deref(), query_value(&r1, "limit").as_deref(), query_value(&r1, "sort_by").as_deref(), query_value(&r1, "search_query")) => (Some("true"), Some("5"), Some("updated_at"), None);
            (found[0].preview.as_str(), query_value(&r2, "search_query").as_deref(), query_value(&r2, "search_scope").as_deref()) => ("...the rollout...", Some("rollout"), Some("content"));
            (blank, after_blank, page.sessions.len(), page.next_cursor.as_deref()) => (Ok(vec![]), before, 1, Some("a"));
            (query_value(&r3, "include_archived").as_deref(), query_value(&r3, "after").as_deref(), query_value(&r3, "limit").as_deref()) => (Some("false"), Some("z"), Some("20"));
        }
    }
}
