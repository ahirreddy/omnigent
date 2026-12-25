//! Session list window, pagination, pins, and sidebar snapshot loading.

use std::collections::BTreeSet;

use futures::future::AbortHandle;
use omnigent_core::SessionError;
use omnigent_core::auth::mode::SidebarRead;
use omnigent_core::http::TransportError;
use omnigent_core::message_cache::SavedProjects;
use omnigent_core::project_settings::ProjectSortMode as CoreSortMode;
use omnigent_core::projects::ProjectSummary as CoreProject;
use omnigent_core::sessions::{
    CANVAS_PAGE_LIMIT, DEFAULT_PAGE_LIMIT, ListedSessions, SessionPage, SessionSummary,
};
use omnigent_core::sidebar_snapshot::SidebarSnapshot;

use crate::engine::{Engine, Msg};
use crate::errors::CoreError;
use crate::events::{CoreEvent, ErrorScope};
use crate::macros::u32_of;
use crate::project_driver::{FolderRead, Folders};
use crate::runtime::abort_opt;

pub(crate) enum ListMsg {
    Refresh,
    SnapshotLoaded(u64, u64, Box<Result<SidebarSnapshot, SessionError>>),
    Loaded(u64, Result<SessionPage, SessionError>),
    LoadMore,
    ShowArchived(bool),
    MoreLoaded(u64, Result<SessionPage, SessionError>),
    PinsLoaded(u64, Result<Option<SessionPage>, SessionError>),
    RefreshProjects,
    PollProjects(u64),
    ProjectsLoaded(
        u64,
        bool,
        Result<(Vec<CoreProject>, CoreSortMode), SessionError>,
    ),
    OpenFolders(BTreeSet<String>),
    LoadFolder(CoreProject, bool),
    FolderLoaded(String, u64, FolderRead, Result<SessionPage, SessionError>),
    HoldElapsed(u64),
}

pub(crate) const LIST_RECONCILE_INTERVAL_MS: u64 = 60_000;
pub(crate) const HELD_PAGE_MAX_MS: u64 = 1_500;

#[derive(Default)]
pub(crate) struct ListWindow {
    pub(crate) generation: u64,
    pub(crate) refresh: Option<AbortHandle>,
    pub(crate) reconcile: Option<AbortHandle>,
    last_empty_watch_read: Option<u64>,
    rows: u32,
    reload_pages: Option<ReloadPages>,
    next_cursor: Option<String>,
    loading_more: bool,
    reported: Option<(bool, bool)>,
    pins: Vec<SessionSummary>,
    page_shown: bool,
    early_pins: Option<SessionPage>,
    pub(crate) folders: Folders,
    pub(crate) listed: ListedSessions,
    pub(crate) holds_for_saved: bool,
    retry_initial_page: bool,
    held: Option<SessionPage>,
    pins_answered: bool,
    hold_timer: Option<AbortHandle>,
}

struct ReloadPages {
    remaining: u32,
    pages: Vec<SessionPage>,
    cursors: BTreeSet<String>,
    more_requested: bool,
}

impl ReloadPages {
    fn new(rows: u32) -> Option<Self> {
        (rows > CANVAS_PAGE_LIMIT).then(|| Self {
            remaining: rows,
            pages: Vec::new(),
            cursors: BTreeSet::new(),
            more_requested: false,
        })
    }

    fn next_read(&mut self, page: &SessionPage) -> Result<Option<(String, u32)>, SessionError> {
        self.remaining = self.remaining.saturating_sub(u32_of(page.selected_rows));
        match &page.next_cursor {
            Some(cursor) if !self.cursors.insert(cursor.clone()) => {
                Err(SessionError::InvalidPagination)
            }
            Some(cursor) if self.remaining > 0 => Ok(Some((
                cursor.clone(),
                self.remaining.min(CANVAS_PAGE_LIMIT),
            ))),
            _ => Ok(None),
        }
    }

    fn finish(self, last: SessionPage, sessions: &crate::runtime::Sessions) -> SessionPage {
        let mut pages = self.pages.into_iter();
        let Some(mut result) = pages.next() else {
            return last;
        };
        for page in pages.chain([last]) {
            result.selected_rows += page.selected_rows;
            result.sessions.extend(page.sessions);
            result.rows.extend(page.rows);
            result.next_cursor = page.next_cursor;
        }
        let mut seen = BTreeSet::new();
        let ids: Vec<_> = result
            .sessions
            .into_iter()
            .map(|r| r.id)
            .filter(|id| seen.insert(id.clone()))
            .collect();
        result.sessions = sessions.shown_summaries(&ids);
        seen.clear();
        result.rows.reverse();
        result.rows.retain(|r| seen.insert(r.id.clone()));
        result.rows.reverse();
        result
    }
}

impl ListWindow {
    pub(crate) fn remove_sessions(&mut self, ids: &[String]) {
        let removed: BTreeSet<_> = ids.iter().map(String::as_str).collect();
        self.folders.remove_sessions(&removed);
        self.pins.retain(|r| !removed.contains(r.id.as_str()));
        for page in self
            .held
            .iter_mut()
            .chain(&mut self.early_pins)
            .chain(self.reload_pages.iter_mut().flat_map(|r| &mut r.pages))
        {
            page.sessions.retain(|r| !removed.contains(r.id.as_str()));
            page.rows.retain(|r| !removed.contains(r.id.as_str()));
        }
    }

    pub(crate) fn reload_limit(&self) -> u32 {
        self.rows.clamp(DEFAULT_PAGE_LIMIT, CANVAS_PAGE_LIMIT)
    }
}

impl Engine {
    pub(crate) fn list_message(&mut self, message: ListMsg) {
        match message {
            ListMsg::Refresh => self.refresh_list(),
            ListMsg::SnapshotLoaded(generation, pr, res) => {
                self.sidebar_loaded(generation, pr, *res);
            }
            ListMsg::Loaded(generation, res) => self.list_loaded(generation, res),
            ListMsg::LoadMore => self.load_more_sessions(),
            ListMsg::ShowArchived(shown) => self.show_archived(shown),
            ListMsg::MoreLoaded(generation, res) => self.more_loaded(generation, res),
            ListMsg::PinsLoaded(generation, res) => self.pins_loaded(generation, res),
            ListMsg::RefreshProjects => self.read_projects(),
            ListMsg::PollProjects(read) => self.poll_projects(read),
            ListMsg::ProjectsLoaded(read, periodic, res) => {
                self.projects_loaded(read, periodic, res);
            }
            ListMsg::OpenFolders(open) => self.set_open_folders(open),
            ListMsg::LoadFolder(project, next) => self.load_folder(project, next),
            ListMsg::FolderLoaded(f, tok, read, res) => self.folder_loaded(&f, tok, read, res),
            ListMsg::HoldElapsed(generation) if generation == self.list.generation => {
                self.release_held_page(true);
            }
            ListMsg::HoldElapsed(_) => {}
        }
    }

    pub(crate) fn reset_list_window(&mut self) {
        self.cancel_list_timers();
        let (generation, folders, listed) = (
            self.list.generation,
            self.list.folders.for_new_connection(),
            self.list.listed,
        );
        self.list = ListWindow {
            generation,
            folders,
            listed,
            ..ListWindow::default()
        };
        self.report_folders();
    }

    pub(crate) fn cancel_list_timers(&mut self) {
        abort_opt(&mut self.list.refresh);
        abort_opt(&mut self.list.reconcile);
        abort_opt(&mut self.list.hold_timer);
    }

    pub(crate) fn recheck_empty_watch(&mut self, now: u64) {
        if self
            .list
            .last_empty_watch_read
            .is_some_and(|last| now.saturating_sub(last) < LIST_RECONCILE_INTERVAL_MS)
        {
            return;
        }
        self.list.last_empty_watch_read = Some(now);
        self.refresh_list();
    }

    fn schedule_list_reconcile(&mut self) {
        abort_opt(&mut self.list.reconcile);
        if !self.is_demo() {
            self.list.reconcile = Some(self.host.post_after(
                LIST_RECONCILE_INTERVAL_MS,
                &self.tx,
                Msg::List(ListMsg::Refresh),
            ));
        }
    }

    pub(crate) fn first_sidebar_read(&mut self) {
        self.list.retry_initial_page = true;
        let Some(server) = self
            .sessions
            .connected_server()
            .filter(|s| s.sidebar_read == SidebarRead::Snapshot)
        else {
            self.refresh_list();
            self.read_projects();
            self.read_open_folders();
            return;
        };
        self.list.generation = self.list.generation.wrapping_add(1);
        let (generation, listed, limit) = (
            self.list.generation,
            self.list.listed,
            self.list.reload_limit(),
        );
        let (projects_read, ids) = self.list.folders.reserve_snapshot();
        self.spawn_msg(move |sessions| async move {
            let res = sessions
                .sidebar_snapshot(&server.scope, listed, limit, &ids)
                .await;
            Msg::List(ListMsg::SnapshotLoaded(
                generation,
                projects_read,
                Box::new(res),
            ))
        });
    }

    fn sidebar_loaded(
        &mut self,
        generation: u64,
        projects_read: u64,
        result: Result<SidebarSnapshot, SessionError>,
    ) {
        if generation != self.list.generation || !self.is_connected() {
            return;
        }
        let snapshot = match result {
            Ok(s) => s,
            Err(error) => {
                let reason = CoreError::from(error);
                if reason.requires_sign_in() {
                    self.sign_in_lost(reason);
                } else {
                    self.refresh_list();
                }
                return;
            }
        };
        self.list.folders.accept_snapshot_folders(
            projects_read,
            &snapshot.projects,
            snapshot.folders,
        );
        self.projects_loaded(
            projects_read,
            false,
            Ok((snapshot.projects, snapshot.sort_mode)),
        );
        self.pins_loaded(generation, Ok(Some(snapshot.pinned)));
        self.list_loaded(generation, Ok(snapshot.sessions));
    }

    pub(crate) fn refresh_list(&mut self) {
        self.cancel_list_timers();
        if !self.is_connected() {
            return;
        }
        if self.list.folders.snapshot_pending() {
            self.read_projects();
        }
        self.list.generation = self.list.generation.wrapping_add(1);
        self.list.loading_more = false;
        self.list.page_shown = false;
        self.list.early_pins = None;
        self.list.pins_answered = false;
        self.list.held = None;
        self.list.reload_pages = ReloadPages::new(self.list.rows);
        self.read_reload_page(None, self.list.reload_limit());
        if self.is_demo() {
            return;
        }
        let generation = self.list.generation;
        self.spawn_msg(move |sessions| async move {
            Msg::List(ListMsg::PinsLoaded(
                generation,
                sessions.pinned_session_page().await,
            ))
        });
        self.refresh_folders();
    }

    fn read_reload_page(&self, after: Option<String>, limit: u32) {
        let (generation, listed) = (self.list.generation, self.list.listed);
        self.spawn_msg(move |sessions| async move {
            let res = sessions.listed_page(after.as_deref(), limit, listed).await;
            Msg::List(ListMsg::Loaded(generation, res))
        });
    }

    fn list_loaded(&mut self, generation: u64, result: Result<SessionPage, SessionError>) {
        if generation != self.list.generation || !self.is_connected() {
            return;
        }
        let timed_out = matches!(
            &result,
            Err(SessionError::Transport(TransportError::Timeout { .. }))
        );
        if std::mem::take(&mut self.list.retry_initial_page) && timed_out {
            self.read_reload_page(None, self.list.reload_limit());
            return;
        }
        let mut more_requested = false;
        let result = match (self.list.reload_pages.take(), result) {
            (Some(mut reload), Ok(page)) => match reload.next_read(&page) {
                Ok(Some((cursor, limit))) => {
                    reload.pages.push(page);
                    self.list.reload_pages = Some(reload);
                    self.read_reload_page(Some(cursor), limit);
                    return;
                }
                Ok(None) => {
                    more_requested = reload.more_requested;
                    Ok(reload.finish(page, &self.sessions))
                }
                Err(error) => Err(error),
            },
            (_, result) => result,
        };
        self.schedule_list_reconcile();
        match result {
            Ok(page) if self.list.holds_for_saved => {
                self.list.held = Some(page);
                self.list.hold_timer = Some(self.host.post_after(
                    HELD_PAGE_MAX_MS,
                    &self.tx,
                    Msg::List(ListMsg::HoldElapsed(generation)),
                ));
                self.release_held_page(false);
            }
            Ok(page) => {
                self.show_page(page);
                if more_requested {
                    self.load_more_sessions();
                }
            }
            Err(error) => {
                if !timed_out {
                    self.leave_early();
                }
                self.fail_or_sign_in(ErrorScope::SessionList, error);
            }
        }
    }

    pub(crate) fn release_held_page(&mut self, force: bool) {
        let answered =
            (self.list.pins_answered || self.is_demo()) && self.list.folders.first_reads_answered();
        if !force && !answered {
            return;
        }
        let Some(page) = self.list.held.take() else {
            return;
        };
        abort_opt(&mut self.list.hold_timer);
        self.list.holds_for_saved = false;
        self.show_page(page);
    }

    fn show_page(&mut self, page: SessionPage) {
        self.list.rows = u32_of(page.selected_rows);
        self.list.next_cursor = page.next_cursor;
        self.list.page_shown = true;
        let mut shown = page.sessions;
        let mut kept: BTreeSet<_> = shown.iter().map(|r| r.id.clone()).collect();
        let early = self.list.early_pins.take();
        let pins = early.as_ref().map_or(&self.list.pins, |e| &e.sessions);
        let others: Vec<_> = pins
            .iter()
            .chain(self.list.folders.rows())
            .filter(|r| kept.insert(r.id.clone()))
            .map(|r| r.id.clone())
            .collect();
        shown.extend(self.sessions.shown_summaries(&others));
        self.emit_sessions_reset(&shown);
        self.leave_early();
        self.read_observe(&shown);
        self.emit(CoreEvent::SessionListLoaded);
        self.emit_list_paging();
        self.update_watch();
        self.saved_list_reset(page.rows);
        if let Some(early) = early {
            self.list.pins = early.sessions;
            self.saved_list_more(&early.rows);
        }
    }

    fn pins_loaded(&mut self, generation: u64, result: Result<Option<SessionPage>, SessionError>) {
        if generation != self.list.generation || !self.is_connected() {
            return;
        }
        self.list.pins_answered = true;
        match result {
            Ok(Some(page)) if !self.list.page_shown => self.list.early_pins = Some(page),
            Ok(Some(page)) => {
                if !page.sessions.is_empty() {
                    self.emit_sessions_upsert(&page.sessions);
                    self.read_observe(&page.sessions);
                    self.update_watch();
                    self.saved_list_more(&page.rows);
                }
                self.list.pins = page.sessions;
            }
            Ok(None) => self.list.pins.clear(),
            Err(error) => self.fail_or_sign_in(ErrorScope::SessionList, error),
        }
        self.release_held_page(false);
    }

    pub(crate) fn show_saved_list(
        &mut self,
        summaries: &[SessionSummary],
        projects: Option<&SavedProjects>,
    ) {
        self.reset_list_window();
        if let Some(saved) = projects {
            self.list.folders.know(&saved.projects);
            let viewer = self
                .saved
                .list
                .as_ref()
                .and_then(|l| l.viewer_id.as_deref());
            self.read.set_projects(&saved.projects, viewer);
            self.emit(CoreEvent::ProjectsLoaded {
                projects: saved.projects.clone(),
                sort_mode: saved.sort,
            });
        }
        self.emit_sessions_reset(summaries);
        self.observe_read_rows(summaries, false);
        self.emit(CoreEvent::SessionListLoaded);
        self.emit_list_paging();
    }

    fn load_more_sessions(&mut self) {
        if !self.is_connected() || self.list.loading_more {
            return;
        }
        if let Some(reload) = &mut self.list.reload_pages {
            reload.more_requested = true;
            return;
        }
        let Some(cursor) = self.list.next_cursor.clone() else {
            return;
        };
        self.list.loading_more = true;
        self.emit_list_paging();
        let (generation, listed) = (self.list.generation, self.list.listed);
        self.spawn_msg(move |sessions| async move {
            let res = sessions
                .listed_page(Some(&cursor), DEFAULT_PAGE_LIMIT, listed)
                .await;
            Msg::List(ListMsg::MoreLoaded(generation, res))
        });
    }

    fn more_loaded(&mut self, generation: u64, result: Result<SessionPage, SessionError>) {
        if generation != self.list.generation || !self.is_connected() {
            return;
        }
        self.list.loading_more = false;
        match result {
            Ok(page) => {
                self.list.rows = self.list.rows.saturating_add(u32_of(page.selected_rows));
                self.list.next_cursor = page.next_cursor;
                if !page.sessions.is_empty() {
                    self.emit_sessions_upsert(&page.sessions);
                    self.read_observe(&page.sessions);
                }
                self.emit_list_paging();
                self.update_watch();
                self.saved_list_more(&page.rows);
            }
            Err(error) => {
                self.emit_list_paging();
                self.fail_or_sign_in(ErrorScope::SessionList, error);
            }
        }
    }

    fn show_archived(&mut self, shown: bool) {
        let listed = if shown {
            ListedSessions::WithArchived
        } else {
            ListedSessions::Active
        };
        if listed != self.list.listed {
            self.list.listed = listed;
            self.list.rows = 0;
            self.list.next_cursor = None;
            self.refresh_list();
        }
    }

    fn emit_list_paging(&mut self) {
        let state = (self.list.next_cursor.is_some(), self.list.loading_more);
        if self.list.reported != Some(state) {
            self.list.reported = Some(state);
            self.emit(CoreEvent::SessionListPagingChanged {
                has_more: state.0,
                is_loading: state.1,
            });
        }
    }
}

#[cfg(test)]
#[path = "list_tests.rs"]
mod tests;
