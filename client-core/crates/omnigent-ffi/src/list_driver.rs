//! Session list window, pagination, pins, and sidebar snapshot loading.

use std::collections::BTreeSet;

use futures::future::AbortHandle;
use omnigent_core::SessionError;
use omnigent_core::auth::mode::SidebarRead;
use omnigent_core::http::TransportError;
use omnigent_core::message_cache::SavedProjects;
use omnigent_core::project_settings::ProjectSortMode as CoreSortMode;
use omnigent_core::projects::ProjectSummary as CoreProject;
use omnigent_core::sessions::{DEFAULT_PAGE_LIMIT, ListedSessions, SessionPage, SessionSummary};
use omnigent_core::sidebar_snapshot::SidebarSnapshot;

use crate::engine::{Engine, Msg};
use crate::errors::CoreError;
use crate::events::{CoreEvent, ErrorScope};
use crate::macros::{impl_fns, u32_of};
use crate::project_driver::{FolderRead, Folders};
use crate::runtime::abort_opt;
use crate::sessions::SidebarVisibility;

pub(crate) enum ListMsg {
    Refresh,
    SnapshotLoaded(u64, u64, Box<Result<SidebarSnapshot, SessionError>>),
    Loaded(u64, Result<SessionPage, SessionError>),
    LoadMore,
    ShowArchived(bool),
    SetScope {
        visibility: SidebarVisibility,
        unfiled_only: bool,
    },
    MoreLoaded(u64, u8, Result<SessionPage, SessionError>),
    UnfiledLoaded(u64, bool, u8, Result<SessionPage, SessionError>),
    SharedLoaded(u64, bool, u8, Result<SessionPage, SessionError>),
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
const MAX_LIST_PAGE_LIMIT: u32 = 1_000;
const MAX_EMPTY_PAGE_HOPS: u8 = 3;

#[derive(Default)]
struct UnfiledWindow {
    enabled: bool,
    unfiled_checked: bool,
    unfiled_loading: bool,
    unfiled_rows: u32,
    unfiled_cursor: Option<String>,
    unfiled_sessions: Vec<SessionSummary>,
    shared_checked: bool,
    shared_loading: bool,
    shared_rows: u32,
    shared_cursor: Option<String>,
    shared_sessions: Vec<SessionSummary>,
    fallback_to_main: bool,
}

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
    unfiled: UnfiledWindow,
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
impl_fns! {
    ReloadPages {
        fn new(rows: u32) -> Option<Self> =>
            (rows > MAX_LIST_PAGE_LIMIT).then(|| Self { remaining: rows, pages: Vec::new(), cursors: BTreeSet::new(), more_requested: false });
        fn next_read(&mut self, page: &SessionPage) -> Result<Option<(String, u32)>, SessionError> => {
            self.remaining = self.remaining.saturating_sub(u32_of(page.selected_rows));
            match &page.next_cursor {
                Some(cursor) if !self.cursors.insert(cursor.clone()) => Err(SessionError::InvalidPagination),
                Some(cursor) if self.remaining > 0 => Ok(Some((cursor.clone(), self.remaining.min(MAX_LIST_PAGE_LIMIT)))),
                _ => Ok(None),
            }
        };
        fn finish(self, last: SessionPage, sessions: &crate::runtime::Sessions) -> SessionPage => {
            let mut pages = self.pages.into_iter();
            let Some(mut result) = pages.next() else { return last; };
            for page in pages.chain([last]) {
                result.selected_rows += page.selected_rows;
                result.sessions.extend(page.sessions);
                result.rows.extend(page.rows);
                result.next_cursor = page.next_cursor;
            }
            let mut seen = BTreeSet::new();
            let ids: Vec<_> = result.sessions.into_iter().map(|r| r.id).filter(|id| seen.insert(id.clone())).collect();
            result.sessions = sessions.shown_summaries(&ids);
            seen.clear();
            result.rows.reverse();
            result.rows.retain(|r| seen.insert(r.id.clone()));
            result.rows.reverse();
            result
        };
    }
    UnfiledWindow {
        fn for_new_connection(&self) -> Self => Self { enabled: self.enabled, ..Self::default() };
        fn clear_pages(&mut self) => *self = Self { enabled: self.enabled, ..Self::default() };
        fn reset_for_refresh(&mut self) => {
            (self.unfiled_checked, self.unfiled_loading, self.unfiled_cursor) = (false, false, None);
            (self.shared_checked, self.shared_loading, self.shared_cursor) = (false, false, None);
            self.fallback_to_main = false;
        };
        fn remove_sessions(&mut self, removed: &BTreeSet<&str>) => {
            self.unfiled_sessions.retain(|r| !removed.contains(r.id.as_str()));
            self.shared_sessions.retain(|r| !removed.contains(r.id.as_str()));
        };
        fn rows(&self) -> impl Iterator<Item = &SessionSummary> => self.unfiled_sessions.iter().chain(&self.shared_sessions);
        fn extend_unique(target: &mut Vec<SessionSummary>, incoming: &[SessionSummary]) => {
            let mut seen: BTreeSet<_> = target.iter().map(|r| r.id.clone()).collect();
            for row in incoming {
                if seen.insert(row.id.clone()) { target.push(row.clone()); }
            }
        };
    }
    ListWindow {
        pub(crate) fn remove_sessions(&mut self, ids: &[String]) => {
            let removed: BTreeSet<_> = ids.iter().map(String::as_str).collect();
            self.folders.remove_sessions(&removed);
            self.unfiled.remove_sessions(&removed);
            self.pins.retain(|r| !removed.contains(r.id.as_str()));
            for page in self.held.iter_mut().chain(&mut self.early_pins).chain(self.reload_pages.iter_mut().flat_map(|r| &mut r.pages)) {
                page.sessions.retain(|r| !removed.contains(r.id.as_str()));
                page.rows.retain(|r| !removed.contains(r.id.as_str()));
            }
        };
        pub(crate) fn reload_limit(&self) -> u32 => self.rows.clamp(DEFAULT_PAGE_LIMIT, MAX_LIST_PAGE_LIMIT);
    }
    Engine {
        pub(crate) fn list_message(&mut self, message: ListMsg) => match message {
            ListMsg::Refresh => self.refresh_list(),
            ListMsg::SnapshotLoaded(generation, pr, res) => self.sidebar_loaded(generation, pr, *res),
            ListMsg::Loaded(generation, res) => self.list_loaded(generation, res),
            ListMsg::LoadMore => self.load_more_sessions(),
            ListMsg::ShowArchived(shown) => self.show_archived(shown),
            ListMsg::SetScope { visibility, unfiled_only } => self.set_sidebar_scope(visibility, unfiled_only),
            ListMsg::MoreLoaded(generation, hops, res) => self.more_loaded(generation, hops, res),
            ListMsg::UnfiledLoaded(generation, is_more, hops, res) => self.unfiled_loaded(generation, is_more, hops, res),
            ListMsg::SharedLoaded(generation, is_more, hops, res) => self.shared_loaded(generation, is_more, hops, res),
            ListMsg::PinsLoaded(generation, res) => self.pins_loaded(generation, res),
            ListMsg::RefreshProjects => self.read_projects(),
            ListMsg::PollProjects(read) => self.poll_projects(read),
            ListMsg::ProjectsLoaded(read, periodic, res) => self.projects_loaded(read, periodic, res),
            ListMsg::OpenFolders(open) => self.set_open_folders(open),
            ListMsg::LoadFolder(project, next) => self.load_folder(project, next),
            ListMsg::FolderLoaded(f, tok, read, res) => self.folder_loaded(&f, tok, read, res),
            ListMsg::HoldElapsed(generation) if generation == self.list.generation => self.release_held_page(true),
            ListMsg::HoldElapsed(_) => {}
        };
        pub(crate) fn reset_list_window(&mut self) => {
            self.cancel_list_timers();
            let (generation, folders, listed, unfiled) = (
                self.list.generation, self.list.folders.for_new_connection(),
                self.list.listed, self.list.unfiled.for_new_connection(),
            );
            self.list = ListWindow { generation, folders, listed, unfiled, ..ListWindow::default() };
            self.report_folders();
        };
        pub(crate) fn cancel_list_timers(&mut self) => {
            abort_opt(&mut self.list.refresh);
            abort_opt(&mut self.list.reconcile);
            abort_opt(&mut self.list.hold_timer);
        };
        pub(crate) fn recheck_empty_watch(&mut self, now: u64) => {
            if self.list.last_empty_watch_read.is_some_and(|last| now.saturating_sub(last) < LIST_RECONCILE_INTERVAL_MS) { return; }
            self.list.last_empty_watch_read = Some(now);
            self.refresh_list();
        };
        fn schedule_list_reconcile(&mut self) => {
            abort_opt(&mut self.list.reconcile);
            self.list.reconcile = Some(self.host.post_after(LIST_RECONCILE_INTERVAL_MS, &self.tx, Msg::List(ListMsg::Refresh)));
        };
        fn needs_shared_probe(&self) -> bool =>
            self.list.listed == ListedSessions::Active && self.sessions.connected_server().is_some_and(|s| !s.single_user);
        fn uses_unfiled(&self) -> bool =>
            self.list.unfiled.enabled
                && matches!(self.list.listed, ListedSessions::Active | ListedSessions::Mine)
                && self.list.next_cursor.is_some()
                && !self.list.unfiled.fallback_to_main;
        pub(crate) fn first_sidebar_read(&mut self) => {
            self.list.retry_initial_page = true;
            let Some(server) = self.sessions.connected_server()
                .filter(|s| s.sidebar_read == SidebarRead::Snapshot && self.list.listed == ListedSessions::Active)
            else {
                self.refresh_list(); self.read_projects(); self.read_open_folders();
                return;
            };
            self.list.generation = self.list.generation.wrapping_add(1);
            let (generation, listed, limit) = (self.list.generation, self.list.listed, self.list.reload_limit());
            let (projects_read, ids) = self.list.folders.reserve_snapshot();
            self.spawn_msg(move |sessions| async move {
                let res = sessions.sidebar_snapshot(&server.scope, listed, limit, &ids).await;
                Msg::List(ListMsg::SnapshotLoaded(generation, projects_read, Box::new(res)))
            });
        };
        fn sidebar_loaded(&mut self, generation: u64, projects_read: u64, result: Result<SidebarSnapshot, SessionError>) => {
            if generation != self.list.generation || !self.is_connected() { return; }
            let snapshot = match result {
                Ok(s) => s,
                Err(error) => {
                    let reason = CoreError::from(error);
                    if reason.requires_sign_in() { self.sign_in_lost(reason); } else { self.refresh_list(); }
                    return;
                }
            };
            self.list.folders.accept_snapshot_folders(projects_read, &snapshot.projects, snapshot.folders);
            self.projects_loaded(projects_read, false, Ok((snapshot.projects, snapshot.sort_mode)));
            self.pins_loaded(generation, Ok(Some(snapshot.pinned)));
            self.list_loaded(generation, Ok(snapshot.sessions));
        };
        pub(crate) fn refresh_list(&mut self) => {
            self.cancel_list_timers();
            if !self.is_connected() { return; }
            if self.list.folders.snapshot_pending() { self.read_projects(); }
            self.list.generation = self.list.generation.wrapping_add(1);
            (self.list.loading_more, self.list.page_shown, self.list.early_pins, self.list.pins_answered, self.list.held) = (false, false, None, false, None);
            self.list.unfiled.reset_for_refresh();
            self.list.reload_pages = ReloadPages::new(self.list.rows);
            self.read_reload_page(None, self.list.reload_limit());
            if matches!(self.list.listed, ListedSessions::Archived | ListedSessions::WithArchived) {
                self.list.pins_answered = true;
            } else {
                let generation = self.list.generation;
                self.spawn_msg(move |sessions| async move { Msg::List(ListMsg::PinsLoaded(generation, sessions.pinned_session_page().await)) });
            }
            self.refresh_folders();
        };
        fn read_reload_page(&self, after: Option<String>, limit: u32) => {
            let (generation, listed) = (self.list.generation, self.list.listed);
            self.spawn_msg(move |sessions| async move { Msg::List(ListMsg::Loaded(generation, sessions.listed_page(after.as_deref(), limit, listed).await)) });
        };
        fn list_loaded(&mut self, generation: u64, result: Result<SessionPage, SessionError>) => {
            if generation != self.list.generation || !self.is_connected() { return; }
            let timed_out = matches!(&result, Err(SessionError::Transport(TransportError::Timeout { .. })));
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
                    Ok(None) => { more_requested = reload.more_requested; Ok(reload.finish(page, &self.sessions)) }
                    Err(error) => Err(error),
                },
                (_, result) => result,
            };
            self.schedule_list_reconcile();
            match result {
                Ok(page) if self.list.holds_for_saved => {
                    self.list.held = Some(page);
                    self.list.hold_timer = Some(self.host.post_after(HELD_PAGE_MAX_MS, &self.tx, Msg::List(ListMsg::HoldElapsed(generation))));
                    self.release_held_page(false);
                }
                Ok(page) => { self.show_page(page); if more_requested { self.load_more_sessions(); } }
                Err(error) => { if !timed_out { self.leave_early(); } self.fail_or_sign_in(ErrorScope::SessionList, error); }
            }
        };
        pub(crate) fn release_held_page(&mut self, force: bool) => {
            let answered = self.list.pins_answered && self.list.folders.first_reads_answered();
            if !force && !answered { return; }
            let Some(page) = self.list.held.take() else { return; };
            abort_opt(&mut self.list.hold_timer);
            self.list.holds_for_saved = false;
            self.show_page(page);
        };
        fn show_page(&mut self, page: SessionPage) => {
            (self.list.rows, self.list.next_cursor, self.list.page_shown) = (u32_of(page.selected_rows), page.next_cursor, true);
            if self.list.next_cursor.is_none() { self.list.unfiled.clear_pages(); }
            let mut shown = page.sessions;
            let mut kept: BTreeSet<_> = shown.iter().map(|r| r.id.clone()).collect();
            let early = self.list.early_pins.take();
            let pins = early.as_ref().map_or(&self.list.pins, |e| &e.sessions);
            let others: Vec<_> = pins.iter()
                .chain(self.list.folders.rows())
                .chain(self.list.unfiled.rows())
                .filter(|r| kept.insert(r.id.clone()))
                .map(|r| r.id.clone())
                .collect();
            shown.extend(self.sessions.shown_summaries(&others));
            self.emit_sessions_reset(&shown);
            self.leave_early();
            self.read_observe(&shown);
            self.emit(CoreEvent::SessionListLoaded);
            self.sync_unfiled_probes();
            self.emit_list_paging();
            self.update_watch();
            self.saved_list_reset(page.rows);
            if let Some(early) = early { self.list.pins = early.sessions; self.saved_list_more(&early.rows); }
        };
        fn sync_unfiled_probes(&mut self) => {
            if !self.is_connected() || !self.list.page_shown || !self.uses_unfiled() { return; }
            let needs_shared = self.needs_shared_probe();
            let mine_only = self.list.listed == ListedSessions::Mine || needs_shared;
            let generation = self.list.generation;
            if !self.list.unfiled.unfiled_checked && !self.list.unfiled.unfiled_loading {
                self.list.unfiled.unfiled_loading = true;
                let limit = self.list.unfiled.unfiled_rows.clamp(DEFAULT_PAGE_LIMIT, MAX_LIST_PAGE_LIMIT);
                self.spawn_msg(move |sessions| async move {
                    Msg::List(ListMsg::UnfiledLoaded(generation, false, 0, sessions.unfiled_page(None, limit, mine_only).await))
                });
            }
            if needs_shared {
                if !self.list.unfiled.shared_checked && !self.list.unfiled.shared_loading {
                    self.list.unfiled.shared_loading = true;
                    let limit = self.list.unfiled.shared_rows.clamp(DEFAULT_PAGE_LIMIT, MAX_LIST_PAGE_LIMIT);
                    self.spawn_msg(move |sessions| async move {
                        Msg::List(ListMsg::SharedLoaded(generation, false, 0, sessions.listed_page(None, limit, ListedSessions::Shared).await))
                    });
                }
            } else {
                (self.list.unfiled.shared_checked, self.list.unfiled.shared_loading, self.list.unfiled.shared_cursor) = (true, false, None);
            }
        };
        fn unfiled_loaded(&mut self, generation: u64, is_more: bool, hops: u8, result: Result<SessionPage, SessionError>) => {
            if generation != self.list.generation || !self.is_connected() { return; }
            self.list.unfiled.unfiled_loading = false;
            match result {
                Ok(page) => {
                    self.list.unfiled.unfiled_checked = true;
                    if is_more {
                        self.list.unfiled.unfiled_rows = self.list.unfiled.unfiled_rows.saturating_add(u32_of(page.selected_rows));
                        UnfiledWindow::extend_unique(&mut self.list.unfiled.unfiled_sessions, &page.sessions);
                    } else {
                        self.list.unfiled.unfiled_rows = u32_of(page.selected_rows);
                        self.list.unfiled.unfiled_sessions.clone_from(&page.sessions);
                    }
                    self.list.unfiled.unfiled_cursor.clone_from(&page.next_cursor);
                    if !page.sessions.is_empty() {
                        self.emit_sessions_upsert(&page.sessions);
                        self.read_observe(&page.sessions);
                        self.update_watch();
                        self.saved_list_more(&page.rows);
                    } else if is_more && hops < MAX_EMPTY_PAGE_HOPS && let Some(cursor) = page.next_cursor {
                        self.list.unfiled.unfiled_loading = true;
                        let mine_only = self.list.listed == ListedSessions::Mine || self.needs_shared_probe();
                        self.spawn_msg(move |sessions| async move {
                            Msg::List(ListMsg::UnfiledLoaded(generation, true, hops + 1, sessions.unfiled_page(Some(&cursor), DEFAULT_PAGE_LIMIT, mine_only).await))
                        });
                    }
                    self.emit_list_paging();
                }
                Err(error) => {
                    if is_more {
                        self.emit_list_paging();
                        self.fail_or_sign_in(ErrorScope::SessionList, error);
                    } else {
                        self.list.unfiled.fallback_to_main = true;
                        self.emit_list_paging();
                    }
                }
            }
        };
        fn shared_loaded(&mut self, generation: u64, is_more: bool, hops: u8, result: Result<SessionPage, SessionError>) => {
            if generation != self.list.generation || !self.is_connected() { return; }
            self.list.unfiled.shared_loading = false;
            match result {
                Ok(page) => {
                    self.list.unfiled.shared_checked = true;
                    if is_more {
                        self.list.unfiled.shared_rows = self.list.unfiled.shared_rows.saturating_add(u32_of(page.selected_rows));
                        UnfiledWindow::extend_unique(&mut self.list.unfiled.shared_sessions, &page.sessions);
                    } else {
                        self.list.unfiled.shared_rows = u32_of(page.selected_rows);
                        self.list.unfiled.shared_sessions.clone_from(&page.sessions);
                    }
                    self.list.unfiled.shared_cursor.clone_from(&page.next_cursor);
                    if !page.sessions.is_empty() {
                        self.emit_sessions_upsert(&page.sessions);
                        self.read_observe(&page.sessions);
                        self.update_watch();
                        self.saved_list_more(&page.rows);
                    } else if is_more && hops < MAX_EMPTY_PAGE_HOPS && let Some(cursor) = page.next_cursor {
                        self.list.unfiled.shared_loading = true;
                        self.spawn_msg(move |sessions| async move {
                            Msg::List(ListMsg::SharedLoaded(generation, true, hops + 1, sessions.listed_page(Some(&cursor), DEFAULT_PAGE_LIMIT, ListedSessions::Shared).await))
                        });
                    }
                    self.emit_list_paging();
                }
                Err(error) => {
                    if is_more {
                        self.emit_list_paging();
                        self.fail_or_sign_in(ErrorScope::SessionList, error);
                    } else {
                        self.list.unfiled.fallback_to_main = true;
                        self.emit_list_paging();
                    }
                }
            }
        };
        fn pins_loaded(&mut self, generation: u64, result: Result<Option<SessionPage>, SessionError>) => {
            if generation != self.list.generation || !self.is_connected() { return; }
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
        };
        pub(crate) fn show_saved_list(&mut self, summaries: &[SessionSummary], projects: Option<&SavedProjects>) => {
            self.reset_list_window();
            if let Some(saved) = projects {
                self.list.folders.know(&saved.projects);
                let viewer = self.saved.list.as_ref().and_then(|l| l.viewer_id.as_deref());
                self.read.set_projects(&saved.projects, viewer);
                self.emit(CoreEvent::ProjectsLoaded { projects: saved.projects.clone(), sort_mode: saved.sort });
            }
            self.emit_sessions_reset(summaries);
            self.observe_read_rows(summaries, false);
            self.emit(CoreEvent::SessionListLoaded);
            self.emit_list_paging();
        };
        fn load_more_sessions(&mut self) => {
            if !self.is_connected() { return; }
            if self.uses_unfiled() {
                let u = &self.list.unfiled;
                if u.unfiled_loading || u.shared_loading || !u.unfiled_checked || (self.needs_shared_probe() && !u.shared_checked) { return; }
                let (unfiled_cursor, shared_cursor) = (u.unfiled_cursor.clone(), u.shared_cursor.clone());
                if unfiled_cursor.is_none() && shared_cursor.is_none() { return; }
                let generation = self.list.generation;
                let mine_only = self.list.listed == ListedSessions::Mine || self.needs_shared_probe();
                if let Some(cursor) = unfiled_cursor {
                    self.list.unfiled.unfiled_loading = true;
                    self.spawn_msg(move |sessions| async move {
                        Msg::List(ListMsg::UnfiledLoaded(generation, true, 0, sessions.unfiled_page(Some(&cursor), DEFAULT_PAGE_LIMIT, mine_only).await))
                    });
                }
                if let Some(cursor) = shared_cursor {
                    self.list.unfiled.shared_loading = true;
                    self.spawn_msg(move |sessions| async move {
                        Msg::List(ListMsg::SharedLoaded(generation, true, 0, sessions.listed_page(Some(&cursor), DEFAULT_PAGE_LIMIT, ListedSessions::Shared).await))
                    });
                }
                self.emit_list_paging();
                return;
            }
            if self.list.loading_more { return; }
            if let Some(reload) = &mut self.list.reload_pages { reload.more_requested = true; return; }
            let Some(cursor) = self.list.next_cursor.clone() else { return; };
            self.list.loading_more = true;
            self.emit_list_paging();
            let (generation, listed) = (self.list.generation, self.list.listed);
            self.spawn_msg(move |sessions| async move {
                Msg::List(ListMsg::MoreLoaded(generation, 0, sessions.listed_page(Some(&cursor), DEFAULT_PAGE_LIMIT, listed).await))
            });
        };
        fn more_loaded(&mut self, generation: u64, hops: u8, result: Result<SessionPage, SessionError>) => {
            if generation != self.list.generation || !self.is_connected() { return; }
            self.list.loading_more = false;
            match result {
                Ok(page) => {
                    self.list.rows = self.list.rows.saturating_add(u32_of(page.selected_rows));
                    self.list.next_cursor.clone_from(&page.next_cursor);
                    if !page.sessions.is_empty() {
                        self.emit_sessions_upsert(&page.sessions);
                        self.read_observe(&page.sessions);
                        self.update_watch();
                        self.saved_list_more(&page.rows);
                    } else if hops < MAX_EMPTY_PAGE_HOPS && let Some(cursor) = page.next_cursor {
                        self.list.loading_more = true;
                        let listed = self.list.listed;
                        self.spawn_msg(move |sessions| async move {
                            Msg::List(ListMsg::MoreLoaded(generation, hops + 1, sessions.listed_page(Some(&cursor), DEFAULT_PAGE_LIMIT, listed).await))
                        });
                    }
                    self.emit_list_paging();
                }
                Err(error) => { self.emit_list_paging(); self.fail_or_sign_in(ErrorScope::SessionList, error); }
            }
        };
        fn show_archived(&mut self, shown: bool) => {
            let listed = if shown { ListedSessions::WithArchived } else { ListedSessions::Active };
            if listed != self.list.listed {
                (self.list.listed, self.list.rows, self.list.next_cursor) = (listed, 0, None);
                self.list.unfiled.clear_pages();
                self.emit_list_paging();
                self.refresh_list();
            }
        };
        fn set_sidebar_scope(&mut self, visibility: SidebarVisibility, unfiled_only: bool) => {
            let listed = match visibility {
                SidebarVisibility::All => ListedSessions::Active,
                SidebarVisibility::Mine => ListedSessions::Mine,
                SidebarVisibility::Shared => ListedSessions::Shared,
                SidebarVisibility::Archived => ListedSessions::Archived,
            };
            let listed_changed = listed != self.list.listed;
            let unfiled_changed = unfiled_only != self.list.unfiled.enabled;
            if !listed_changed && !unfiled_changed { return; }
            self.list.unfiled.enabled = unfiled_only;
            if listed_changed {
                (self.list.listed, self.list.rows, self.list.next_cursor) = (listed, 0, None);
                self.list.unfiled.clear_pages();
                self.emit_list_paging();
                self.refresh_list();
            } else {
                if unfiled_only && self.list.page_shown && self.list.next_cursor.is_some() {
                    self.sync_unfiled_probes();
                }
                self.emit_list_paging();
            }
        };
        fn emit_list_paging(&mut self) => {
            let state = if self.uses_unfiled() {
                let u = &self.list.unfiled;
                let pending = !u.unfiled_checked || (self.needs_shared_probe() && !u.shared_checked);
                if pending {
                    (false, false)
                } else {
                    (u.unfiled_cursor.is_some() || u.shared_cursor.is_some(), u.unfiled_loading || u.shared_loading)
                }
            } else {
                (self.list.next_cursor.is_some(), self.list.loading_more)
            };
            if self.list.reported != Some(state) {
                self.list.reported = Some(state);
                self.emit(CoreEvent::SessionListPagingChanged { has_more: state.0, is_loading: state.1 });
            }
        };
    }
}

#[cfg(test)]
#[path = "list_tests.rs"]
mod tests;
