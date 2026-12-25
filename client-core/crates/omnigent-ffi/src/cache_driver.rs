//! Engine integration for the on-disk session cache, offline mode, and early saved list.

use std::collections::BTreeSet;
use std::sync::Arc;

use futures::future::AbortHandle;
use omnigent_core::message_cache::{
    self as cache, CacheError, CacheScope, SavedProjects, SavedSessionList,
};
use omnigent_core::realtime::ConnectionState;
use omnigent_core::reconcile::ConversationSync;
use omnigent_core::sessions::SessionSummary;
use omnigent_protocol::{ConversationItem, ServerStreamEvent, SessionListItem, SessionSnapshot};

use crate::engine::{Engine, Msg};
use crate::events::{ConnectedServer, ConnectionPhase, CoreEvent, ErrorScope};
use crate::message_cache::{CacheFailureScope, MessageCache};
use crate::runtime::abort_opt;
use crate::stream_driver::{Applied, DriverInstance};

pub(crate) const STREAM_SAVE_DELAY_MS: u64 = 1_000;

#[derive(Debug, Default)]
pub(crate) struct SavedState {
    pub(crate) scope: Option<CacheScope>,
    pub(crate) offline: Option<String>,
    pub(crate) early: Option<String>,
    pub(crate) list: Option<SavedSessionList>,
    pub(crate) projects: Option<SavedProjects>,
}

#[derive(Debug, Default)]
pub(crate) struct DriverSaved {
    pub(crate) session: Option<SessionSnapshot>,
    pub(crate) streamed: Vec<ConversationItem>,
    pub(crate) showing_saved: bool,
    pub(crate) link_down: bool,
    pub(crate) offline_reported: bool,
    pub(crate) save_timer: Option<AbortHandle>,
}

pub(crate) enum SavedMsg {
    Connecting(String, Option<String>),
    Unreachable(String, Option<String>),
    Save(String, DriverInstance),
    ForgetAccount,
    ForgetServer(String),
    Failed(CacheFailureScope, CacheError),
}

fn corrupt(what: &str, cause: &str) -> CacheError {
    CacheError::Corrupt {
        what: what.to_owned(),
        cause: cause.to_owned(),
    }
}

impl Engine {
    pub(crate) fn saved_message(&mut self, message: SavedMsg) {
        match message {
            SavedMsg::Connecting(url, user) => self.enter_saved(&url, user.as_deref(), false),
            SavedMsg::Unreachable(url, user) => self.enter_saved(&url, user.as_deref(), true),
            SavedMsg::Save(id, driver) if self.is_current_driver(&id, driver) => {
                self.save_conversation(&id);
            }
            SavedMsg::Save(..) => {}
            SavedMsg::ForgetAccount => self.forget_saved_account(),
            SavedMsg::ForgetServer(url) => self.forget_saved_server(&url),
            SavedMsg::Failed(failure, error) => self.error(
                match failure {
                    CacheFailureScope::Session(session_id) => ErrorScope::Session { session_id },
                    CacheFailureScope::List => ErrorScope::SessionList,
                    CacheFailureScope::Connection => ErrorScope::Connection,
                },
                error.into(),
            ),
        }
    }

    pub(crate) fn cached(&self) -> Option<(Arc<MessageCache>, CacheScope)> {
        Some((Arc::clone(self.cache.as_ref()?), self.saved.scope.clone()?))
    }

    fn report_all_offline(&mut self) {
        for id in self.open_ids() {
            self.report_session_offline(&id);
        }
    }

    fn clear_saved_cache(&mut self) {
        for driver in self.drivers.values_mut() {
            abort_opt(&mut driver.saved.save_timer);
            driver.saved.streamed.clear();
        }
        (self.saved.scope, self.saved.list, self.saved.projects) = (None, None, None);
        self.leave_offline();
        self.leave_early();
    }

    pub(crate) fn saved_follows_phase(&mut self) {
        let ends = match &self.phase {
            ConnectionPhase::Discovering { .. }
            | ConnectionPhase::Connecting { .. }
            | ConnectionPhase::Connected { .. } => false,
            ConnectionPhase::Failed { error, .. } => !error.is_unreachable(),
            ConnectionPhase::Disconnected
            | ConnectionPhase::SignInRequired { .. }
            | ConnectionPhase::SigningIn { .. }
            | ConnectionPhase::AwaitingBrowserLogin { .. } => true,
        };
        if ends {
            self.leave_offline();
            self.leave_early();
            self.read_reset();
        }
        if matches!(self.phase, ConnectionPhase::Disconnected) {
            for id in self.open_ids() {
                self.save_pending(&id);
            }
            (self.saved.scope, self.saved.list, self.saved.projects) = (None, None, None);
        }
    }

    fn enter_saved(&mut self, server_url: &str, expected_user_id: Option<&str>, offline: bool) {
        if !offline && self.saved.offline.is_some() {
            return;
        }
        let Some(cache) = self.cache.clone() else {
            return;
        };
        let scope = self.offline_scope(&cache, server_url, expected_user_id);
        let shown = self.saved.early.is_some() || (offline && self.saved.offline.is_some());
        if shown {
            if scope.is_some() && self.saved.scope == scope {
                if offline && self.saved.early.is_some() {
                    self.saved.offline = Some(server_url.to_owned());
                    self.emit(CoreEvent::OfflineChanged {
                        server_url: Some(server_url.to_owned()),
                    });
                    self.leave_early();
                    self.report_all_offline();
                }
                return;
            }
            if offline {
                self.leave_offline();
            }
            self.leave_early();
            (self.saved.scope, self.saved.list) = (None, None);
        }
        let Some(scope) = scope else { return };
        let Some((list, summaries)) = self.read_saved_list(&cache, &scope) else {
            return;
        };
        if offline {
            self.saved.offline = Some(server_url.to_owned());
            self.emit(CoreEvent::OfflineChanged {
                server_url: Some(server_url.to_owned()),
            });
        } else {
            self.saved.early = Some(server_url.to_owned());
            self.emit(CoreEvent::SavedListShown {
                server_url: Some(server_url.to_owned()),
                viewer_id: list.viewer_id.clone(),
            });
        }
        self.show_saved(scope, list, &summaries);
    }

    fn read_saved_list(
        &self,
        cache: &MessageCache,
        scope: &CacheScope,
    ) -> Option<(SavedSessionList, Vec<SessionSummary>)> {
        let list = match cache.read_list(scope) {
            Ok(list) => list?,
            Err(error) => {
                self.error(ErrorScope::SessionList, error.into());
                return None;
            }
        };
        let Ok(summaries) = omnigent_core::sessions::saved_summaries(&list.rows) else {
            cache.discard(scope.list_path(), CacheFailureScope::List, cache::LIST_ROLE);
            self.error(
                ErrorScope::SessionList,
                corrupt(cache::LIST_ROLE, "it holds a row this app cannot show").into(),
            );
            return None;
        };
        Some((list, summaries))
    }

    fn show_saved(
        &mut self,
        scope: CacheScope,
        list: SavedSessionList,
        summaries: &[SessionSummary],
    ) {
        self.read.clear();
        self.list.folders.use_scope(Some(&scope));
        self.saved.scope = Some(scope);
        self.restore_read_marks();
        self.saved.projects.clone_from(&list.projects);
        self.saved.list = Some(list);
        let projects = self.saved.projects.clone();
        self.show_saved_list(summaries, projects.as_ref());
        for id in self.open_ids() {
            if let Some(applied) = self.restore_saved(&id) {
                self.publish(&id, applied);
            }
            self.report_session_offline(&id);
        }
    }

    pub(crate) fn leave_early(&mut self) {
        if self.saved.early.take().is_some() {
            self.emit(CoreEvent::SavedListShown {
                server_url: None,
                viewer_id: None,
            });
        }
    }

    fn offline_scope(
        &self,
        cache: &MessageCache,
        server_url: &str,
        expected_user_id: Option<&str>,
    ) -> Option<CacheScope> {
        let server = cache::server_key(server_url)?;
        let account = match expected_user_id {
            Some(user_id) => cache::account_key(user_id),
            None => match cache.read_last_account(&server) {
                Ok(account) => account?,
                Err(error) => {
                    self.error(ErrorScope::Connection, error.into());
                    return None;
                }
            },
        };
        Some(CacheScope::from_keys(server, account))
    }

    fn leave_offline(&mut self) {
        if self.saved.offline.take().is_some() {
            self.emit(CoreEvent::OfflineChanged { server_url: None });
            self.report_all_offline();
        }
    }

    pub(crate) fn saved_connected(&mut self, server: &ConnectedServer) {
        let shown = (self.saved.offline.is_some() || self.saved.early.is_some())
            .then(|| self.saved.scope.clone())
            .flatten();
        self.leave_offline();
        let scope = CacheScope::new(&server.base_url, &server.user_id);
        self.list.folders.use_scope(scope.as_ref());
        let same = shown.is_some() && shown == scope;
        if !same {
            self.saved.list = None;
            self.read_reset();
        }
        if scope != self.saved.scope {
            self.saved.projects = None;
        }
        self.saved.scope.clone_from(&scope);
        let (Some(cache), Some(scope)) = (self.cache.clone(), scope) else {
            self.leave_early();
            return;
        };
        match shown {
            Some(shown) if shown == scope => self.list.holds_for_saved = true,
            Some(_) => {
                self.drop_saved_rows();
                self.list.holds_for_saved = false;
                self.list.folders.forget_known();
                self.emit_sessions_reset(&[]);
                self.leave_early();
            }
            None => {}
        }
        if !same {
            self.restore_read_marks();
        }
        cache.save_last_account(&scope, self.host.unix_ms());
        for id in self.open_ids() {
            if let Some(applied) = self.restore_saved(&id) {
                self.publish(&id, applied);
            }
        }
    }

    fn drop_saved_rows(&mut self) {
        for id in self.open_ids() {
            let Some(driver) = self.drivers.get_mut(&id).filter(|d| d.saved.showing_saved) else {
                continue;
            };
            driver.sync.stop();
            driver.sync = ConversationSync::new(&id);
            driver.saved = DriverSaved::default();
            driver.paging = None;
            self.emit_transcript_reset(&id);
            self.emit_paging(&id);
        }
    }

    pub(crate) fn restore_saved(&mut self, session_id: &str) -> Option<Applied> {
        let (cache, scope) = self.cached()?;
        if self.drivers.get(session_id)?.sync.published().is_some() {
            return None;
        }
        let saved = match cache.read_conversation(&scope, session_id) {
            Ok(saved) => saved?,
            Err(error) => {
                self.session_error(session_id, error.into());
                return None;
            }
        };
        let Ok(applied) = self
            .drivers
            .get_mut(session_id)?
            .try_apply(|s| s.restore_saved(&saved))
        else {
            cache.discard(
                scope.conversation_path(session_id),
                CacheFailureScope::Session(session_id.to_owned()),
                cache::CONVERSATION_ROLE,
            );
            self.session_error(
                session_id,
                corrupt(
                    cache::CONVERSATION_ROLE,
                    "it holds an item this app cannot show",
                )
                .into(),
            );
            return None;
        };
        cache.touch_conversation(&scope, session_id, self.host.unix_ms());
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.saved.session = Some(saved.session);
            driver.saved.showing_saved = true;
        }
        Some(applied)
    }

    pub(crate) fn report_session_offline(&mut self, session_id: &str) {
        let conn_offline = self.saved.offline.is_some();
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        let offline = conn_offline || (driver.saved.showing_saved && driver.saved.link_down);
        if offline != driver.saved.offline_reported {
            driver.saved.offline_reported = offline;
            self.emit(CoreEvent::SessionOfflineChanged {
                session_id: session_id.to_owned(),
                offline,
            });
        }
    }

    pub(crate) fn saved_link(&mut self, session_id: &str, state: &ConnectionState) {
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.saved.link_down = matches!(
                state,
                ConnectionState::Reconnecting { .. }
                    | ConnectionState::Failed { .. }
                    | ConnectionState::Closed
            );
        }
        self.report_session_offline(session_id);
    }

    pub(crate) fn saved_hydrated(&mut self, session_id: &str, snapshot: SessionSnapshot) {
        if let Some(driver) = self.drivers.get_mut(session_id) {
            driver.saved.session = Some(snapshot);
            driver.saved.streamed.clear();
            driver.saved.showing_saved = false;
        }
        self.save_conversation(session_id);
        self.report_session_offline(session_id);
    }

    pub(crate) fn save_conversation(&mut self, session_id: &str) {
        let (Some((cache, scope)), now) = (self.cached(), self.host.unix_ms()) else {
            return;
        };
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        abort_opt(&mut driver.saved.save_timer);
        let Some(session) = driver.saved.session.clone() else {
            return;
        };
        let saved = driver
            .sync
            .saved_conversation(now, session, &driver.saved.streamed);
        cache.save_conversation(&scope, session_id, saved);
    }

    pub(crate) fn saved_streamed(&mut self, session_id: &str, event: &ServerStreamEvent) {
        let item = match event {
            ServerStreamEvent::OutputItemDone(done) => done.item.clone(),
            ServerStreamEvent::SessionInputConsumed(c) => match c.data.item() {
                Ok(item) => item,
                Err(_) => return,
            },
            _ => return,
        };
        if self.cached().is_none() {
            return;
        }
        let Some(driver) = self.drivers.get_mut(session_id) else {
            return;
        };
        match driver.saved.streamed.iter_mut().find(|k| k.id == item.id) {
            Some(slot) => *slot = item,
            None => driver.saved.streamed.push(item),
        }
        if driver.saved.save_timer.is_none() {
            driver.saved.save_timer = Some(self.host.post_after(
                STREAM_SAVE_DELAY_MS,
                &self.tx,
                Msg::Saved(SavedMsg::Save(session_id.to_owned(), driver.instance)),
            ));
        }
    }

    pub(crate) fn save_pending(&mut self, session_id: &str) {
        if self
            .drivers
            .get(session_id)
            .is_some_and(|d| d.saved.save_timer.is_some())
        {
            self.save_conversation(session_id);
        }
    }

    fn update_saved_list(&mut self, f: impl FnOnce(&mut SavedSessionList) -> bool) {
        let Some((cache, scope)) = self.cached() else {
            return;
        };
        if let Some(list) = self.saved.list.as_mut()
            && f(list)
        {
            cache.save_list(&scope, list.clone());
        }
    }

    pub(crate) fn saved_list_reset(&mut self, mut rows: Vec<SessionListItem>) {
        let Some((cache, scope)) = self.cached() else {
            return;
        };
        let mut ids: BTreeSet<_> = rows.iter().map(|r| r.id.clone()).collect();
        let folders: Vec<_> = self
            .list
            .folders
            .saved_rows()
            .filter(|r| ids.insert(r.id.clone()))
            .cloned()
            .collect();
        rows.extend(folders);
        let list = SavedSessionList {
            saved_at_ms: self.host.unix_ms(),
            rows,
            projects: self.saved.projects.clone(),
            viewer_id: self.viewer_id().map(str::to_owned),
        };
        cache.save_list(&scope, list.clone());
        self.saved.list = Some(list);
    }

    pub(crate) fn saved_projects(&mut self, projects: SavedProjects) {
        if self.saved.projects.as_ref() != Some(&projects) {
            self.saved.projects = Some(projects.clone());
            self.update_saved_list(|list| {
                list.projects = Some(projects);
                true
            });
        }
    }

    pub(crate) fn saved_list_more(&mut self, rows: &[SessionListItem]) {
        let now = self.host.unix_ms();
        self.update_saved_list(|list| {
            list.upsert(rows);
            list.saved_at_ms = now;
            true
        });
    }

    pub(crate) fn saved_list_removed(&mut self, ids: &[String]) {
        let Some((cache, scope)) = self.cached() else {
            return;
        };
        self.update_saved_list(|list| list.remove(ids));
        for id in ids {
            cache.discard(
                scope.conversation_path(id),
                CacheFailureScope::Session(id.clone()),
                cache::CONVERSATION_ROLE,
            );
        }
    }

    fn forget_saved_account(&mut self) {
        let scope = self.saved.scope.take();
        self.clear_saved_cache();
        if let (Some(cache), Some(scope)) = (self.cache.clone(), scope) {
            cache.forget_account(&scope);
        }
    }

    fn forget_saved_server(&mut self, server_url: &str) {
        let (Some(cache), Some(server)) = (self.cache.clone(), cache::server_key(server_url))
        else {
            return;
        };
        if self
            .saved
            .scope
            .as_ref()
            .is_some_and(|s| s.server_key() == server)
        {
            self.clear_saved_cache();
        }
        cache.forget_server(server);
    }
}

#[cfg(test)]
#[path = "cache_driver_tests.rs"]
mod tests;
