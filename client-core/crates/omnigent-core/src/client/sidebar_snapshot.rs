//! Account-scoped first pages of the sidebar returned by `GET /v1/sidebar`.

use std::collections::BTreeMap;

use omnigent_protocol::sessions::SessionList;
use serde::Deserialize;
use serde_json::Value;

use super::project_settings::ProjectSortMode;
use super::projects::{ProjectSummary, project_from};
use super::requests::page_query;
use super::sessions::{ListedSessions, SessionPage};
use super::{ClientCore, SessionError, lock};
use crate::auth::endpoint::ServerIdentityScope;
use crate::http::HttpTransport;

/// A single initial read may include this many open folders. Others use normal folder paging.
pub const MAX_SIDEBAR_FOLDERS: usize = 16;

/// The initial pages, plus the owner's project index and ordering.
#[derive(Debug)]
pub struct SidebarSnapshot {
    /// The first page of the session list.
    pub sessions: SessionPage,
    /// Pinned rows and family members.
    pub pinned: SessionPage,
    /// Owned projects, in the owner's preferred order.
    pub projects: Vec<ProjectSummary>,
    /// The user's project ordering choice.
    pub sort_mode: ProjectSortMode,
    /// First pages of requested, currently owned folders, keyed by their stable folder ID.
    pub folders: BTreeMap<String, SessionPage>,
}

#[derive(Deserialize)]
struct WireSidebar {
    sessions: SessionList,
    pinned: SessionList,
    projects: Vec<Value>,
    sort_mode: ProjectSortMode,
    folders: BTreeMap<String, SessionList>,
}

impl<T: HttpTransport> ClientCore<T> {
    /// Reads and projects the requested first pages for the account that scheduled the read.
    ///
    /// # Errors
    ///
    /// Returns the HTTP or decoding error, or `NotConnected` if the account changed.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn sidebar_snapshot(
        &self,
        scope: &ServerIdentityScope,
        listed: ListedSessions,
        limit: u32,
        folders: &[String],
    ) -> Result<SidebarSnapshot, SessionError> {
        let mut query = page_query(None, limit)?;
        if listed == ListedSessions::WithArchived {
            query.push(("include_archived", "true".to_owned()));
        }
        query.extend(
            folders
                .iter()
                .take(MAX_SIDEBAR_FOLDERS)
                .map(|id| ("folder", id.clone())),
        );
        let prepared = self.prepare("GET", "/v1/sidebar", &query, None)?;
        let epoch = prepared.epoch;
        let epochs = {
            let state = lock(&self.state);
            if state.epoch != epoch
                || state
                    .connected
                    .as_ref()
                    .is_none_or(|server| &server.scope != scope)
            {
                return Err(SessionError::NotConnected);
            }
            state.metadata_epochs.clone()
        };
        let result = self.read(prepared).await;
        self.dispatch();
        let response = result?;
        let malformed = |detail: String| SessionError::MalformedResponse {
            detail: format!("/v1/sidebar: {detail}"),
        };
        let wire: WireSidebar =
            serde_json::from_slice(&response.body).map_err(|error| malformed(error.to_string()))?;
        let projects = wire
            .projects
            .iter()
            .map(project_from)
            .collect::<Result<_, _>>()
            .map_err(malformed)?;
        let mut state = lock(&self.state);
        if state.epoch != epoch || !state.is_connected() {
            return Err(SessionError::NotConnected);
        }
        let mut sessions = state.record_list_page(wire.sessions, None, &epochs)?;
        state.keep_unlisted_creations(&mut sessions.sessions);
        let pinned = state.record_list_page(wire.pinned, None, &epochs)?;
        let mut pages = BTreeMap::new();
        for (id, page) in wire.folders {
            if folders.contains(&id) {
                let mut page = state.record_list_page(page, None, &epochs)?;
                page.sessions.retain(|session| !session.is_archived);
                pages.insert(id, page);
            }
        }
        Ok(SidebarSnapshot {
            sessions,
            pinned,
            projects,
            sort_mode: wire.sort_mode,
            folders: pages,
        })
    }
}
