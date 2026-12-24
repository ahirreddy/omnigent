//! Sidebar projects and open folder pagination.

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;

use futures::future::AbortHandle;
use omnigent_core::SessionError;
use omnigent_core::message_cache::{CacheScope, SavedProjects};
use omnigent_core::project_settings::ProjectSortMode as CoreSortMode;
use omnigent_core::sessions::{SessionPage, SessionSummary};
use omnigent_core::sidebar_snapshot::MAX_SIDEBAR_FOLDERS;
use omnigent_protocol::SessionListItem;

use crate::engine::{Engine, Msg};
use crate::errors::CoreError;
use crate::events::CoreEvent;
use crate::list_driver::ListMsg;
use crate::macros::{export_fns, ffi_records};
use crate::runtime::post;
use crate::sessions::ProjectSummary;

const PROJECT_PAGE_LIMIT: u32 = 20;
const PROJECT_POLL_INTERVAL_MS: u64 = 60_000;
const PROJECT_NEXT_PAGE_LIMIT: u32 = 100;

export_fns! {
    /// The id of `project`'s sidebar folder (its id, else `label:<name>`).
    fn project_folder_id(project: ProjectSummary) -> String => folder_id(&project);
}

fn folder_id(project: &ProjectSummary) -> String {
    project
        .id
        .clone()
        .unwrap_or_else(|| format!("label:{}", project.name))
}

ffi_records! {
    /// One folder's pages, as the app is told them.
    [Clone, PartialEq, Eq]
    pub struct ProjectFolderPaging {
        folder_id: String,
        is_loaded: bool,
        has_more_after: bool,
        is_loading: bool,
    }
}

#[derive(Default)]
pub(crate) struct Folders {
    projects: Option<Vec<ProjectSummary>>,
    known: Vec<ProjectSummary>,
    known_scope: Option<CacheScope>,
    changed_scope: bool,
    snapshot_ids: Option<BTreeSet<String>>,
    projects_answered: bool,
    projects_read: u64,
    poll: Option<AbortHandle>,
    reported_sort: Option<CoreSortMode>,
    open: BTreeSet<String>,
    pages: BTreeMap<String, FolderPages>,
    next_read: u64,
    reported: Vec<ProjectFolderPaging>,
}

#[derive(Default)]
struct FolderPages {
    project: Option<ProjectSummary>,
    loaded: bool,
    next_cursor: Option<String>,
    reading: Option<(u64, bool)>,
    rows: Vec<SessionSummary>,
    saved: Vec<SessionListItem>,
}

impl Folders {
    pub(crate) fn for_new_connection(&mut self) -> Self {
        self.cancel_poll();
        Self {
            open: std::mem::take(&mut self.open),
            known: std::mem::take(&mut self.known),
            known_scope: self.known_scope.take(),
            changed_scope: self.changed_scope,
            projects_read: self.projects_read.wrapping_add(1),
            next_read: self.next_read,
            reported: std::mem::take(&mut self.reported),
            ..Self::default()
        }
    }

    pub(crate) fn cancel_poll(&mut self) {
        if let Some(timer) = self.poll.take() {
            timer.abort();
        }
    }

    pub(crate) fn rows(&self) -> impl Iterator<Item = &SessionSummary> {
        self.pages.values().flat_map(|pages| pages.rows.iter())
    }

    pub(crate) fn saved_rows(&self) -> impl Iterator<Item = &SessionListItem> {
        self.pages.values().flat_map(|pages| pages.saved.iter())
    }

    pub(crate) fn remove_sessions(&mut self, removed: &BTreeSet<&str>) {
        for page in self.pages.values_mut() {
            page.rows.retain(|row| !removed.contains(row.id.as_str()));
            page.saved.retain(|row| !removed.contains(row.id.as_str()));
        }
    }

    pub(crate) fn use_scope(&mut self, scope: Option<&CacheScope>) {
        if self.known_scope.as_ref() != scope {
            self.changed_scope = self.known_scope.is_some();
            self.known.clear();
            self.known_scope = scope.cloned();
        }
    }

    pub(crate) fn reserve_snapshot(&mut self) -> (u64, Vec<String>) {
        self.projects_read = self.projects_read.wrapping_add(1);
        let ids: Vec<_> = self
            .open
            .iter()
            .filter(|id| {
                id.len() <= 128
                    && ((!self.changed_scope && !id.starts_with("label:"))
                        || self.project(id).is_some())
            })
            .take(MAX_SIDEBAR_FOLDERS)
            .cloned()
            .collect();
        self.snapshot_ids = Some(ids.iter().cloned().collect());
        (self.projects_read, ids)
    }

    pub(crate) const fn snapshot_pending(&self) -> bool {
        self.snapshot_ids.is_some()
    }

    fn snapshot_includes(&self, id: &str) -> bool {
        self.snapshot_ids
            .as_ref()
            .is_some_and(|folders| folders.contains(id))
    }

    pub(crate) fn accept_snapshot_folders(
        &mut self,
        read: u64,
        projects: &[ProjectSummary],
        mut pages: BTreeMap<String, SessionPage>,
    ) {
        if self.projects_read != read || self.snapshot_ids.take().is_none() {
            return;
        }
        for project in projects {
            let id = folder_id(project);
            if self.open.contains(&id)
                && let Some(page) = pages.remove(&id)
            {
                self.pages.insert(
                    id,
                    FolderPages {
                        project: Some(project.clone()),
                        loaded: true,
                        next_cursor: page.next_cursor,
                        rows: page.sessions,
                        saved: page.rows,
                        reading: None,
                    },
                );
            }
        }
    }

    pub(crate) fn know(&mut self, saved: &[ProjectSummary]) {
        if self.known.is_empty() {
            self.known = saved.to_vec();
        }
    }

    pub(crate) fn forget_known(&mut self) {
        self.known.clear();
    }

    pub(crate) fn first_reads_answered(&self) -> bool {
        self.projects_answered
            && self.open.iter().all(|folder| {
                self.pages
                    .get(folder)
                    .is_none_or(|pages| pages.reading.is_none())
            })
    }

    fn project(&self, folder: &str) -> Option<ProjectSummary> {
        self.projects
            .as_ref()
            .unwrap_or(&self.known)
            .iter()
            .find(|project| folder_id(project) == folder)
            .cloned()
    }

    fn paging(&self) -> Vec<ProjectFolderPaging> {
        self.pages
            .iter()
            .map(|(folder, pages)| ProjectFolderPaging {
                folder_id: folder.clone(),
                is_loaded: pages.loaded,
                has_more_after: pages.next_cursor.is_some(),
                is_loading: pages.reading.is_some_and(|(_, shown)| shown),
            })
            .collect()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum FolderRead {
    First,
    Next,
    Again,
}

impl Engine {
    pub(crate) fn read_projects(&mut self) {
        self.start_project_read(false);
    }

    pub(crate) fn poll_projects(&mut self, read: u64) {
        let folders = &self.list.folders;
        if folders.poll.is_some() && folders.projects_read == read {
            self.start_project_read(true);
        }
    }

    fn start_project_read(&mut self, periodic: bool) {
        if !self.is_connected() {
            return;
        }
        let folders = &mut self.list.folders;
        folders.snapshot_ids = None;
        folders.cancel_poll();
        folders.projects_read = folders.projects_read.wrapping_add(1);
        let read = folders.projects_read;
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        self.host.spawn(async move {
            let (projects, mode) =
                futures::future::join(sessions.projects(), sessions.project_sort_mode()).await;
            let result = projects.and_then(|projects| mode.map(|mode| (projects, mode)));
            post(
                &tx,
                Msg::List(ListMsg::ProjectsLoaded {
                    read,
                    periodic,
                    result,
                }),
            );
        });
    }

    pub(crate) fn projects_loaded(
        &mut self,
        read: u64,
        periodic: bool,
        result: Result<(Vec<ProjectSummary>, CoreSortMode), SessionError>,
    ) {
        if read != self.list.folders.projects_read || !self.is_connected() {
            return;
        }
        if !self.is_demo() {
            let tx = self.sender();
            self.list.folders.poll = Some(self.host.after(PROJECT_POLL_INTERVAL_MS, move || {
                post(&tx, Msg::List(ListMsg::PollProjects { read }));
            }));
        }
        self.list.folders.projects_answered = true;
        match result {
            Ok((projects, mode)) => {
                let folders = &mut self.list.folders;
                if periodic
                    && folders.projects.as_ref() == Some(&projects)
                    && folders.reported_sort == Some(mode)
                {
                    return;
                }
                folders.reported_sort = Some(mode);
                let viewer = match &self.phase {
                    crate::events::ConnectionPhase::Connected { server } => {
                        Some(server.user_id.as_str())
                    }
                    _ => None,
                };
                self.read.set_projects(&projects, viewer);
                self.publish_unread();
                self.observe_attention();
                self.emit(CoreEvent::ProjectsLoaded {
                    projects: projects.clone(),
                    sort_mode: mode,
                });
                let known: BTreeSet<String> = projects.iter().map(folder_id).collect();
                let folders = &mut self.list.folders;
                folders.pages.retain(|folder, _| known.contains(folder));
                for (folder, pages) in &mut folders.pages {
                    let fresh = projects
                        .iter()
                        .find(|project| folder_id(project) == *folder);
                    if let (Some(fresh), Some(read)) = (fresh, pages.project.as_ref())
                        && fresh.name != read.name
                    {
                        pages.project = Some(fresh.clone());
                        pages.loaded = false;
                        pages.reading = None;
                        pages.next_cursor = None;
                    }
                }
                folders.known.clone_from(&projects);
                folders.projects = Some(projects.clone());
                self.saved_projects(SavedProjects {
                    projects,
                    sort: mode,
                });
                self.read_open_folders();
                self.report_folders();
            }
            Err(error) => {
                let error = CoreError::from(error);
                if error.requires_sign_in() {
                    self.sign_in_lost(error);
                    return;
                }
                if !periodic {
                    self.list.folders.reported_sort = None;
                    self.emit(CoreEvent::ProjectsFailed { error });
                }
            }
        }
        self.release_held_page(false);
    }

    pub(crate) fn set_open_folders(&mut self, open: BTreeSet<String>) {
        self.list.folders.open = open;
        self.read_open_folders();
        self.report_folders();
    }

    pub(crate) fn load_folder(&mut self, project: ProjectSummary, next: bool) {
        let folder = folder_id(&project);
        if self.list.folders.snapshot_includes(&folder) {
            return;
        }
        let pages = self.list.folders.pages.entry(folder.clone()).or_default();
        pages.project = Some(project);
        let read = match (pages.loaded, pages.reading, &pages.next_cursor) {
            (_, Some((_, true)), _) | (true, _, None) => return,
            (false, _, _) => FolderRead::First,
            (true, _, Some(_)) if next => FolderRead::Next,
            (true, _, Some(_)) => return,
        };
        self.read_folder(&folder, read);
        self.report_folders();
    }

    pub(crate) fn read_open_folders(&mut self) {
        let open: Vec<String> = self.list.folders.open.iter().cloned().collect();
        for folder in open {
            let pages = self.list.folders.pages.get(&folder);
            if self.list.folders.snapshot_includes(&folder)
                || pages.is_some_and(|pages| pages.loaded || pages.reading.is_some())
            {
                continue;
            }
            if self.list.folders.project(&folder).is_some() {
                self.read_folder(&folder, FolderRead::First);
            }
        }
    }

    pub(crate) fn refresh_folders(&mut self) {
        let folders = &mut self.list.folders;
        let open = &folders.open;
        folders
            .pages
            .retain(|folder, pages| open.contains(folder) && pages.loaded);
        let loaded: Vec<String> = folders.pages.keys().cloned().collect();
        for folder in loaded {
            self.read_folder(&folder, FolderRead::Again);
        }
        self.report_folders();
    }

    fn read_folder(&mut self, folder: &str, read: FolderRead) {
        if !self.is_connected() {
            return;
        }
        let folders = &mut self.list.folders;
        let Some(project) = folders
            .pages
            .get(folder)
            .and_then(|pages| pages.project.clone())
            .or_else(|| folders.project(folder))
        else {
            return;
        };
        folders.next_read = folders.next_read.wrapping_add(1);
        let token = folders.next_read;
        let pages = folders.pages.entry(folder.to_owned()).or_default();
        pages.project = Some(project.clone());
        let after = (read == FolderRead::Next)
            .then(|| pages.next_cursor.clone())
            .flatten();
        pages.reading = Some((token, read != FolderRead::Again));
        let limit = if read == FolderRead::Next {
            PROJECT_NEXT_PAGE_LIMIT
        } else {
            PROJECT_PAGE_LIMIT
        };
        let sessions = Arc::clone(&self.sessions);
        let tx = self.sender();
        let folder = folder.to_owned();
        self.host.spawn(async move {
            let result = sessions
                .project_session_page(&project.name, after.as_deref(), limit)
                .await;
            post(
                &tx,
                Msg::List(ListMsg::FolderLoaded {
                    folder,
                    token,
                    read,
                    result,
                }),
            );
        });
    }

    pub(crate) fn folder_loaded(
        &mut self,
        folder: &str,
        token: u64,
        read: FolderRead,
        result: Result<SessionPage, SessionError>,
    ) {
        let connected = self.is_connected();
        let Some(pages) = self.list.folders.pages.get_mut(folder) else {
            return;
        };
        if pages.reading.is_none_or(|(current, _)| current != token) || !connected {
            return;
        }
        pages.reading = None;
        match result {
            Ok(page) => {
                pages.loaded = true;
                pages.next_cursor = page.next_cursor;
                if read == FolderRead::Next {
                    pages.rows.extend(page.sessions);
                    pages.saved.extend(page.rows.iter().cloned());
                } else {
                    pages.rows = page.sessions;
                    pages.saved.clone_from(&page.rows);
                }
                self.update_watch();
                self.saved_list_more(&page.rows);
            }
            Err(error) => {
                let error = CoreError::from(error);
                if error.requires_sign_in() {
                    self.sign_in_lost(error);
                    return;
                }
                self.emit(CoreEvent::ProjectFolderFailed {
                    folder_id: folder.to_owned(),
                    error,
                });
            }
        }
        self.report_folders();
        self.release_held_page(false);
    }

    pub(crate) fn report_folders(&mut self) {
        let paging = self.list.folders.paging();
        if paging == self.list.folders.reported {
            return;
        }
        self.list.folders.reported.clone_from(&paging);
        self.emit(CoreEvent::ProjectFoldersChanged { folders: paging });
    }
}
