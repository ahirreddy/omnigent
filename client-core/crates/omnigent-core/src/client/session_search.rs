//! Server-side session search (`GET /v1/sessions?search_query=`), for the command palette's
//! title matches beyond the loaded list and its "In messages" group.

use omnigent_protocol::FromWire;
use omnigent_protocol::sessions::SessionList;

use super::requests::page_query;
use super::sessions::{SessionProjection, SessionSummary};
use super::{ClientCore, SessionError, lock};
use crate::http::HttpTransport;

/// Which matches a search returns.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SearchScope {
    /// Title matches.
    Title,
    /// Message content matches; the preview is the matching snippet.
    Content,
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
    /// The first `limit` sessions matching `query` in `scope`, archived included, most recent
    /// first. The results are not cached, so a snippet never replaces a list row's preview.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidPageLimit`] before any request; the read errors;
    /// [`SessionError::MalformedResponse`]. A blank query returns nothing without a request.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn search_sessions(
        &self,
        query: &str,
        scope: SearchScope,
        limit: u32,
    ) -> Result<Vec<SessionSummary>, SessionError> {
        let result = self.search(Some((query, scope)), true, None, limit).await;
        self.dispatch();
        result.map(|page| page.sessions)
    }

    /// The latest sessions for the palette, including archived sessions, without changing the sidebar.
    ///
    /// # Errors
    ///
    /// Returns page validation, transport, or projection errors.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn recent_palette_sessions(
        &self,
        limit: u32,
    ) -> Result<Vec<SessionSummary>, SessionError> {
        let result = self.search(None, true, None, limit).await;
        self.dispatch();
        result.map(|page| page.sessions)
    }

    /// The page after `after` (the first when `None`) of up to `limit` sessions matching
    /// `query` in `scope`, archived ones only when `include_archived`, most recent first.
    ///
    /// # Errors
    ///
    /// [`SessionError::InvalidPageLimit`] and [`SessionError::InvalidPagination`] before any
    /// request; the read errors; [`SessionError::MalformedResponse`]. A blank query returns an
    /// empty last page without a request.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn search_session_page(
        &self,
        query: &str,
        scope: SearchScope,
        include_archived: bool,
        after: Option<&str>,
        limit: u32,
    ) -> Result<SessionSearchPage, SessionError> {
        let result = self
            .search(Some((query, scope)), include_archived, after, limit)
            .await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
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
        parameters.push(("sort_by", "updated_at".to_owned()));
        parameters.push(("include_archived", include_archived.to_string()));
        parameters.push(("visibility", "all".to_owned()));
        let response = self
            .read(self.prepare("GET", "/v1/sessions", &parameters, None)?)
            .await?;
        let page = SessionList::from_json(&response.body).map_err(|error| {
            SessionError::MalformedResponse {
                detail: format!("/v1/sessions?search_query: {error}"),
            }
        })?;
        let state = lock(&self.state);
        let sessions = page
            .data
            .iter()
            .map(|row| {
                SessionProjection::from_list_item(row)
                    .summary(state.summaries.get(&row.id))
                    .map_err(|detail| SessionError::MalformedResponse { detail })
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

/// One page of a session search.
#[derive(Debug, Clone, Default)]
pub struct SessionSearchPage {
    /// The matches, most recent first.
    pub sessions: Vec<SessionSummary>,
    /// The `after` cursor of the next page; `None` on the last.
    pub next_cursor: Option<String>,
}

#[cfg(test)]
mod tests {
    use futures::executor::block_on;

    use super::SearchScope;
    use crate::client::SessionError;
    use crate::client::test_support::{RouteTransport, connected, path_of, query_value};

    #[test]
    fn search_scopes_recents_paging_and_validation() {
        let t = RouteTransport::local();
        t.ok("/v1/sessions", "[5]");
        let c = connected(t);
        assert!(
            matches!(block_on(c.search_sessions("x", SearchScope::Title, 10)), Err(SessionError::MalformedResponse { detail }) if detail.contains("search_query"))
        );
        let r = c.transport().taken().pop().unwrap();
        assert_eq!(
            (
                path_of(&r).as_str(),
                query_value(&r, "search_scope").as_deref()
            ),
            ("/v1/sessions", Some("title"))
        );

        c.transport().ok("/v1/sessions", r#"{"data":[{"id":"a","title":"Archived","archived":true,"status":"idle","created_at":1,"pull_requests_synced":true}],"has_more":false}"#);
        let rec = block_on(c.recent_palette_sessions(5)).unwrap();
        assert!(rec[0].is_archived && rec[0].pull_requests_synced);
        let r = c.transport().taken().pop().unwrap();
        assert_eq!(query_value(&r, "include_archived").as_deref(), Some("true"));
        assert_eq!(query_value(&r, "limit").as_deref(), Some("5"));
        assert_eq!(query_value(&r, "sort_by").as_deref(), Some("updated_at"));
        assert_eq!(query_value(&r, "search_query"), None);

        c.transport().ok("/v1/sessions", r#"{"data":[{"id":"a","status":"idle","created_at":1,"title":"Deploy","search_snippet":"...the rollout..."}],"has_more":false}"#);
        let found = block_on(c.search_sessions(" rollout ", SearchScope::Content, 10)).unwrap();
        assert_eq!(found[0].preview, "...the rollout...");
        let r = c.transport().taken().pop().unwrap();
        assert_eq!(query_value(&r, "search_query").as_deref(), Some("rollout"));
        assert_eq!(query_value(&r, "search_scope").as_deref(), Some("content"));
        let before = c.transport().taken().len();
        assert_eq!(
            block_on(c.search_sessions("  ", SearchScope::Title, 10)),
            Ok(vec![])
        );
        assert_eq!(c.transport().taken().len(), before);

        c.transport().ok("/v1/sessions", r#"{"data":[{"id":"a","status":"idle","created_at":1,"title":"Lead"}],"has_more":true,"last_id":"a"}"#);
        let page =
            block_on(c.search_session_page("lead", SearchScope::Title, false, Some("z"), 20))
                .unwrap();
        assert_eq!(
            (page.sessions.len(), page.next_cursor.as_deref()),
            (1, Some("a"))
        );
        let r = c.transport().taken().pop().unwrap();
        assert_eq!(
            query_value(&r, "include_archived").as_deref(),
            Some("false")
        );
        assert_eq!(query_value(&r, "after").as_deref(), Some("z"));
        assert_eq!(query_value(&r, "limit").as_deref(), Some("20"));
        assert!(matches!(
            block_on(c.search_session_page("lead", SearchScope::Title, false, Some(""), 20)),
            Err(SessionError::InvalidPagination)
        ));
    }
}
