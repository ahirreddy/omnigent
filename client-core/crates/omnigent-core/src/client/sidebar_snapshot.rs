//! Account-scoped first pages of the sidebar returned by `GET /v1/sidebar`.

use std::collections::BTreeMap;

use omnigent_protocol::sessions::SessionList;
use serde::Deserialize;
use serde_json::Value;

use super::project_settings::ProjectSortMode;
use super::projects::{ProjectSummary, project_from};
use super::requests::{malformed, page_query};
use super::sessions::{ListedSessions, SessionPage};
use super::{ClientCore, SessionError, lock};
use crate::auth::endpoint::ServerIdentityScope;
use crate::http::HttpTransport;
use crate::macros::pub_structs;

/// A single initial read may include this many open folders.
pub const MAX_SIDEBAR_FOLDERS: usize = 16;

pub_structs! {
    #[derive(Debug)] pub struct SidebarSnapshot => "The initial pages, plus the owner's project index and ordering." {
        pub sessions: SessionPage => "The first page of the session list.",
        pub pinned: SessionPage => "Pinned rows and family members.",
        pub projects: Vec<ProjectSummary> => "Owned projects, in the owner's preferred order.",
        pub sort_mode: ProjectSortMode => "The user's project ordering choice.",
        pub folders: BTreeMap<String, SessionPage> => "First pages of requested, currently owned folders, keyed by their stable folder ID.",
    }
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
    /// # Errors
    /// Returns the HTTP or decoding error, or `NotConnected` if the account changed.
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
        let bad = malformed("/v1/sidebar");
        let wire: WireSidebar =
            serde_json::from_slice(&response.body).map_err(|error| bad(error.to_string()))?;
        let projects = wire
            .projects
            .iter()
            .map(project_from)
            .collect::<Result<_, _>>()
            .map_err(bad)?;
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
