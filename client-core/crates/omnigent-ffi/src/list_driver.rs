//! Session list window, pagination, pins, and sidebar snapshot loading.

use std::collections::BTreeSet;
use std::sync::Arc;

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
use crate::project_driver::{FolderRead, Folders};
use crate::runtime::post;
use crate::sessions::SessionListChange;

pub(crate) enum ListMsg {
    Refresh,
    SnapshotLoaded {
        generation: u64,
        projects_read: u64,
        result: Box<Result<SidebarSnapshot, SessionError>>,
    },
    Loaded {
        generation: u64,
        result: Result<SessionPage, SessionError>,
    },
    LoadMore,
    ShowArchived(bool),
    MoreLoaded {
        generation: u64,
        result: Result<SessionPage, SessionError>,
    },
    PinsLoaded {
        generation: u64,
        result: Result<Option<SessionPage>, SessionError>,
    },
    RefreshProjects,
    PollProjects {
        read: u64,
    },
    ProjectsLoaded {
        read: u64,
        periodic: bool,
        result: Result<(Vec<CoreProject>, CoreSortMode), SessionError>,
    },
    OpenFolders(BTreeSet<String>),
    LoadFolder(CoreProject, bool),
    FolderLoaded {
        folder: String,
        token: u64,
        read: FolderRead,
        result: Result<SessionPage, SessionError>,
    },
    HoldElapsed {
        generation: u64,
    },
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
        self.remaining = self
            .remaining
            .saturating_sub(u32::try_from(page.selected_rows).unwrap_or(u32::MAX));
        let next = match &page.next_cursor {
            Some(cursor) if !self.cursors.insert(cursor.clone()) => {
                return Err(SessionError::InvalidPagination);
            }
            Some(cursor) if self.remaining > 0 => {
                Some((cursor.clone(), self.remaining.min(CANVAS_PAGE_LIMIT)))
            }
            _ => None,
        };
        Ok(next)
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
            .map(|row| row.id)
            .filter(|id| seen.insert(id.clone()))
            .collect();
        result.sessions = sessions.shown_summaries(&ids);
        seen.clear();
        result.rows.reverse();
        result.rows.retain(|row| seen.insert(row.id.clone()));
        result.rows.reverse();
        result
    }
}

impl ListWindow {
    pub(crate) fn remove_sessions(&mut self, ids: &[String]) {
        let removed: BTreeSet<_> = ids.iter().map(String::as_str).collect();
        self.folders.remove_sessions(&removed);
        self.pins.retain(|row| !removed.contains(row.id.as_str()));
        for page in self.held.iter_mut().chain(&mut self.early_pins).chain(
            self.reload_pages
                .iter_mut()
                .flat_map(|reload| &mut reload.pages),
        ) {
            page.sessions
                .retain(|row| !removed.contains(row.id.as_str()));
            page.rows.retain(|row| !removed.contains(row.id.as_str()));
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
            ListMsg::SnapshotLoaded {
                generation,
                projects_read,
                result,
            } => self.sidebar_loaded(generation, projects_read, *result),
            ListMsg::Loaded { generation, result } => self.list_loaded(generation, result),
            ListMsg::LoadMore => self.load_more_sessions(),
            ListMsg::ShowArchived(shown) => self.show_archived(shown),
            ListMsg::MoreLoaded { generation, result } => self.more_loaded(generation, result),
            ListMsg::PinsLoaded { generation, result } => self.pins_loaded(generation, result),
            ListMsg::RefreshProjects => self.read_projects(),
            ListMsg::PollProjects { read } => self.poll_projects(read),
            ListMsg::ProjectsLoaded {
                read,
                periodic,
                result,
            } => self.projects_loaded(read, periodic, result),
            ListMsg::OpenFolders(open) => self.set_open_folders(open),
            ListMsg::LoadFolder(project, next) => self.load_folder(project, next),
            ListMsg::FolderLoaded {
                folder,
                token,
                read,
                result,
            } => self.folder_loaded(&folder, token, read, result),
            ListMsg::HoldElapsed { generation } => {
                if generation == self.list.generation {
                    self.release_held_page(true);
                }
            }
        }
    }

    pub(crate) fn reset_list_window(&mut self) {
        self.cancel_list_timers();
        let generation = self.list.generation;
        let folders = self.list.folders.for_new_connection();
        let listed = self.list.listed;
        self.list = ListWindow {
            generation,
            folders,
            listed,
            ..ListWindow::default()
        };
        self.report_folders();
    }

    pub(crate) fn cancel_list_timers(&mut self) {
        for timer in [
            self.list.refresh.take(),
            self.list.reconcile.take(),
            self.list.hold_timer.take(),
        ]
        .into_iter()
        .flatten()
        {
            timer.abort();
        }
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
        if let Some(timer) = self.list.reconcile.take() {
            timer.abort();
        }
        if self.is_demo() {
            return;
        }
        let tx = self.sender();
        self.list.reconcile = Some(self.host.after(LIST_RECONCILE_INTERVAL_MS, move || {
            post(&tx, Msg::List(ListMsg::Refresh));
        }));
    }

    pub(crate) fn first_sidebar_read(&mut self) {
        self.list.retry_initial_page = true;
        let server = self
            .sessions
            .connected_server()
            .filter(|server| server.sidebar_read == SidebarRead::Snapshot);
        let Some(server) = server else {
            self.refresh_list();
            self.read_projects();
            self.read_open_folders();
            return;
        };
        self.list.generation = self.list.generation.wrapping_add(1);
        let generation = self.list.generation;
        let (projects_read, ids) = self.list.folders.reserve_snapshot();
        let listed = self.list.listed;
        let limit = self.list.reload_limit();
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        self.host.spawn(async move {
            let result = sessions
                .sidebar_snapshot(&server.scope, listed, limit, &ids)
                .await;
            post(
                &tx,
                Msg::List(ListMsg::SnapshotLoaded {
                    generation,
                    projects_read,
                    result: Box::new(result),
                }),
            );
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
            Ok(snapshot) => snapshot,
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
        let generation = self.list.generation;
        if self.is_demo() {
            return;
        }
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        self.host.spawn(async move {
            let result = sessions.pinned_session_page().await;
            post(&tx, Msg::List(ListMsg::PinsLoaded { generation, result }));
        });
        self.refresh_folders();
    }

    fn read_reload_page(&self, after: Option<String>, limit: u32) {
        let generation = self.list.generation;
        let listed = self.list.listed;
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        self.host.spawn(async move {
            let result = sessions.listed_page(after.as_deref(), limit, listed).await;
            post(&tx, Msg::List(ListMsg::Loaded { generation, result }));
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
                let tx = self.sender();
                self.list.hold_timer = Some(self.host.after(HELD_PAGE_MAX_MS, move || {
                    post(&tx, Msg::List(ListMsg::HoldElapsed { generation }));
                }));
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
                self.list_failed(error);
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
        if let Some(timer) = self.list.hold_timer.take() {
            timer.abort();
        }
        self.list.holds_for_saved = false;
        self.show_page(page);
    }

    fn show_page(&mut self, page: SessionPage) {
        self.list.rows = u32::try_from(page.selected_rows).unwrap_or(u32::MAX);
        self.list.next_cursor = page.next_cursor;
        self.list.page_shown = true;
        let mut shown = page.sessions;
        let mut kept: BTreeSet<String> = shown.iter().map(|row| row.id.clone()).collect();
        let early = self.list.early_pins.take();
        let pins = early
            .as_ref()
            .map_or(&self.list.pins, |early| &early.sessions);
        let others: Vec<String> = pins
            .iter()
            .chain(self.list.folders.rows())
            .filter(|row| kept.insert(row.id.clone()))
            .map(|row| row.id.clone())
            .collect();
        shown.extend(self.sessions.shown_summaries(&others));
        self.emit(CoreEvent::SessionListChanged {
            change: SessionListChange::Reset {
                sessions: shown.iter().cloned().map(Into::into).collect(),
            },
        });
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
        self.apply_pins(result);
        self.release_held_page(false);
    }

    fn apply_pins(&mut self, result: Result<Option<SessionPage>, SessionError>) {
        let page = match result {
            Ok(Some(page)) => page,
            Ok(None) => {
                self.list.pins.clear();
                return;
            }
            Err(error) => return self.list_failed(error),
        };
        if !self.list.page_shown {
            self.list.early_pins = Some(page);
            return;
        }
        if !page.sessions.is_empty() {
            self.emit(CoreEvent::SessionListChanged {
                change: SessionListChange::Upsert {
                    sessions: page.sessions.iter().cloned().map(Into::into).collect(),
                },
            });
            self.read_observe(&page.sessions);
            self.update_watch();
            self.saved_list_more(&page.rows);
        }
        self.list.pins = page.sessions;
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
                .and_then(|list| list.viewer_id.as_deref());
            self.read.set_projects(&saved.projects, viewer);
            self.emit(CoreEvent::ProjectsLoaded {
                projects: saved.projects.clone(),
                sort_mode: saved.sort,
            });
        }
        self.emit(CoreEvent::SessionListChanged {
            change: SessionListChange::Reset {
                sessions: summaries.iter().cloned().map(Into::into).collect(),
            },
        });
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
        let generation = self.list.generation;
        let listed = self.list.listed;
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        self.host.spawn(async move {
            let result = sessions
                .listed_page(Some(&cursor), DEFAULT_PAGE_LIMIT, listed)
                .await;
            post(&tx, Msg::List(ListMsg::MoreLoaded { generation, result }));
        });
    }

    fn more_loaded(&mut self, generation: u64, result: Result<SessionPage, SessionError>) {
        if generation != self.list.generation || !self.is_connected() {
            return;
        }
        self.list.loading_more = false;
        match result {
            Ok(page) => {
                let added = u32::try_from(page.selected_rows).unwrap_or(u32::MAX);
                self.list.rows = self.list.rows.saturating_add(added);
                self.list.next_cursor = page.next_cursor;
                if !page.sessions.is_empty() {
                    self.emit(CoreEvent::SessionListChanged {
                        change: SessionListChange::Upsert {
                            sessions: page.sessions.iter().cloned().map(Into::into).collect(),
                        },
                    });
                    self.read_observe(&page.sessions);
                }
                self.emit_list_paging();
                self.update_watch();
                self.saved_list_more(&page.rows);
            }
            Err(error) => {
                self.emit_list_paging();
                self.list_failed(error);
            }
        }
    }

    fn show_archived(&mut self, shown: bool) {
        let listed = if shown {
            ListedSessions::WithArchived
        } else {
            ListedSessions::Active
        };
        if listed == self.list.listed {
            return;
        }
        self.list.listed = listed;
        self.list.rows = 0;
        self.list.next_cursor = None;
        self.refresh_list();
    }

    fn list_failed(&mut self, error: SessionError) {
        let error = CoreError::from(error);
        if error.requires_sign_in() {
            self.sign_in_lost(error);
        } else {
            self.error(ErrorScope::SessionList, error);
        }
    }

    fn emit_list_paging(&mut self) {
        let state = (self.list.next_cursor.is_some(), self.list.loading_more);
        if self.list.reported == Some(state) {
            return;
        }
        self.list.reported = Some(state);
        self.emit(CoreEvent::SessionListPagingChanged {
            has_more: state.0,
            is_loading: state.1,
        });
    }
}

#[cfg(test)]
#[path = "list_tests.rs"]
mod tests;
