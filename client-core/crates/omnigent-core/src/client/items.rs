//! Conversation history: `GET /v1/sessions/{id}/items` pages and combined conversation pages.

use std::collections::BTreeSet;

use omnigent_protocol::sessions::{ItemPage, SessionSnapshot};
use omnigent_protocol::{ConversationItem, FromWire};

use super::requests::{
    malformed, page_query, session_not_found, session_path, validate_identifier,
};
use super::sessions::{DEFAULT_PAGE_LIMIT, SessionSummary};
use super::{ClientEvent, SessionError, lock};
use crate::decisions::Decision;
use crate::sandbox_state::SandboxLaunch;

client_records! {
    [Clone, PartialEq, Eq] pub struct HistoryPage { items: Vec<ConversationItem>, next_cursor: Option<String> }
    [Clone, PartialEq] pub struct ConversationPage {
        revision: u64, summary: SessionSummary, snapshot: SessionSnapshot,
        items: Vec<ConversationItem>, next_cursor: Option<String>, decisions: Vec<Decision>,
    }
}

fns! {
    fn launch_of(summary: Option<&SessionSummary>) -> Option<SandboxLaunch> =>
        summary?.configuration.as_ref()?.sandbox_launch.clone();
}

client_methods! {
    pub async fn history_page(&self, session_id: &str, after: Option<&str>, limit: u32) -> HistoryPage =>
        dispatch!(self, self.history(session_id, after, limit).await);
    async fn history(&self, session_id: &str, after: Option<&str>, limit: u32) -> HistoryPage => {
        let (path, query) = (session_path(session_id, "/items")?, page_query(after, limit)?);
        let response = self.read(self.prepare("GET", &path, &query, None)?).await.map_err(session_not_found(session_id))?;
        let page = ItemPage::from_json(&response.body).map_err(|e| malformed(&path)(e.to_string()))?;
        let next_cursor = page.next_cursor(after).map_err(|_| SessionError::InvalidPagination)?.map(str::to_owned);
        let mut seen = BTreeSet::new();
        let mut items: Vec<ConversationItem> = page.data.into_iter().filter(|i| seen.insert(i.id.clone())).collect();
        items.reverse();
        Ok(HistoryPage { items, next_cursor })
    };
    pub async fn conversation_page(&self, session_id: &str, limit: u32) -> ConversationPage =>
        dispatch!(self, self.conversation(session_id, limit).await);
    pub async fn conversation_snapshot(&self, session_id: &str) -> ConversationPage =>
        self.conversation_page(session_id, DEFAULT_PAGE_LIMIT).await;
    pub(crate) async fn conversation(&self, session_id: &str, limit: u32) -> ConversationPage => {
        validate_identifier(session_id)?;
        page_query(None, limit)?;
        let (snapshot, history) = futures::future::join(self.fetch_snapshot(session_id), self.history(session_id, None, limit)).await;
        let ((decoded, epoch), history) = (snapshot?, history?);
        let decisions = decoded.snapshot.pending_elicitations.iter().map(|r| Decision::from_request(r, session_id)).collect();
        let mut state = lock(&self.state);
        let launch_before = launch_of(state.summaries.get(session_id));
        let summary = state.accept_projection(&decoded.projection, epoch)?;
        state.observe_send_history(&decoded.snapshot, &history.items);
        if launch_of(Some(&summary)) != launch_before {
            state.events.push(ClientEvent::SessionsChanged { sessions: vec![summary.clone()] });
        }
        state.revision = state.revision.wrapping_add(1);
        Ok(ConversationPage {
            revision: state.revision, summary, snapshot: decoded.snapshot,
            items: history.items, next_cursor: history.next_cursor, decisions,
        })
    };
}
