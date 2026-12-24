//! Session-list records and queries. The summaries come from the core's REST session client
//! and the `/v1/sessions/updates` socket; ordering and filtering are the core's
//! (`omnigent_core::session_query`).

use futures::channel::oneshot;
use omnigent_core::projects;
pub use omnigent_core::projects::ProjectSummary;
use omnigent_core::session_families as families;
pub use omnigent_core::session_families::{
    SessionFamily, SiblingDestinations as SiblingSessionDestinations,
};
use omnigent_core::session_query;
pub use omnigent_core::session_query::SessionFilter;
use omnigent_core::session_search::SearchScope;
pub use omnigent_core::sessions::{RowPullRequest, SummaryStatus as SessionListStatus};
use omnigent_core::sessions::{SessionChange as CoreChange, SessionSummary as CoreSummary};

use crate::client::ClientCore;
use crate::configuration::SessionConfiguration;
use crate::engine::Msg;
use crate::errors::CoreError;
use crate::macros::{map_struct, map_vec, session_methods};

/// Pending requests carried by another session on behalf of this one.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct MirroredRequestCount {
    /// Session that receives the answer.
    pub session_id: String,
    /// Pending requests from that session.
    pub count: u32,
}

/// One session as the list shows it.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SessionSummary {
    /// Latest confirmed native goal state for this session.
    #[uniffi(default)]
    pub goal_observation: Option<crate::session_tools::SessionGoalObservation>,
    /// Session id.
    pub id: String,
    /// Title, or "Untitled session".
    pub title: String,
    /// The secondary line.
    pub preview: String,
    /// List status.
    pub status: SessionListStatus,
    /// Pending decisions the server reports (see `session_attention` for the ones the caller can
    /// answer).
    #[uniffi(default)]
    pub pending_requests: u32,
    /// Known origins of mirrored requests included in the count.
    #[uniffi(default)]
    pub pending_mirrors: Vec<MirroredRequestCount>,
    /// Unseen activity reported on this remote row, including rows outside the live list.
    #[uniffi(default)]
    pub reported_unseen: bool,
    /// Below edit permission, or unknown permission.
    pub is_read_only: bool,
    /// Last activity, Unix seconds.
    pub updated_at: i64,
    /// Workspace path or label.
    pub workspace: String,
    /// Agent display name.
    pub agent_name: String,
    /// Pinned.
    pub is_pinned: bool,
    /// Archived.
    pub is_archived: bool,
    /// The caller's permission level, when known.
    pub permission_level: Option<i64>,
    /// For a failed session: the last error, or a generic message.
    pub failure_message: Option<String>,
    /// Whether the caller may rename it.
    pub can_rename: bool,
    /// Whether the caller may pin it. A nested family member never may: it shows its family's
    /// pin, which its representative carries.
    pub can_pin: bool,
    /// Whether the caller may archive it.
    pub can_archive: bool,
    /// How the session runs, when a list row or snapshot reported it.
    #[uniffi(default)]
    pub configuration: Option<SessionConfiguration>,
    /// Its harness TUI is the primary view (`omnigent.ui = terminal`).
    #[uniffi(default)]
    pub terminal_first: bool,
    /// Created, Unix seconds.
    #[uniffi(default)]
    pub created_at: i64,
    /// The owner's user id; `None` when unreported (the caller then owns it).
    #[uniffi(default)]
    pub owner: Option<String>,
    /// The first-class project it is filed in.
    #[uniffi(default)]
    pub project_id: Option<String>,
    /// The legacy label project it is filed in (`omni_project`).
    #[uniffi(default)]
    pub project_label: Option<String>,
    /// File review comments on it, for the Inbox.
    #[uniffi(default)]
    pub comments_count: u64,
    /// Stop can end its live process (host-spawned, or a wrapper that kills its own harness).
    #[uniffi(default)]
    pub can_stop: bool,
    /// The Pinned section's sort key (the `omnigent.pinned` label); `None` when unpinned.
    #[uniffi(default)]
    pub pin_stamp: Option<String>,
    /// The caller muted it: no unread, badge or notifications for them; its pending decisions
    /// still show.
    #[uniffi(default)]
    pub is_muted: bool,
    /// The session that started this independent worker, when one did.
    #[uniffi(default)]
    pub created_by_session_id: Option<String>,
    /// The token of the nested create that made it, which its provisional row carries.
    #[uniffi(default)]
    pub client_create_token: Option<String>,
    /// The automation that starts each run from a copy of this session.
    #[uniffi(default)]
    pub automation_source_id: Option<String>,
    /// The session family it belongs to; `None` for a standalone session or a shared one.
    #[uniffi(default)]
    pub family: Option<SessionFamily>,
    /// A family member nested under another representative: it is never pinned or moved on its
    /// own, and the sidebar indents it under its family.
    #[uniffi(default)]
    pub is_nested_member: bool,
    /// Work outlives its ended turn: a background shell, or a goal between turns.
    #[uniffi(default)]
    pub background_work_running: bool,
    /// What its agent is parked on in its terminal, e.g. `permission prompt`.
    #[uniffi(default)]
    pub blocked_on: Option<String>,
    /// The first PR the server stores for it, for its row's tooltip.
    #[uniffi(default)]
    pub pull_request: Option<RowPullRequest>,
    /// The server has finished importing pull requests for this session.
    #[uniffi(default)]
    pub pull_requests_synced: bool,
    /// An automation's run made it, or a run's session tree launched it.
    #[uniffi(default)]
    pub is_automation_run: bool,
    /// When it was archived, Unix seconds (`omnigent.archived_at`); `None` when unlabelled.
    #[uniffi(default)]
    pub archived_at: Option<i64>,
}

/// A change to a session's organisation (`PATCH /v1/sessions/{id}`).
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum SessionChange {
    /// Rename; the title is trimmed and must be 1 to 120 characters (edit permission).
    Title {
        /// The new title.
        title: String,
    },
    /// Pin or unpin (view permission). A pin is stamped with the host clock's time.
    Pinned {
        /// Pin or unpin.
        pinned: bool,
    },
    /// Archive or restore (owner permission).
    Archived {
        /// Archive or restore.
        archived: bool,
        /// With `archived`, also remove its git worktree (`ServerPages::archive_worktree_cleanup`).
        delete_worktree: bool,
    },
    /// File into a first-class project, or `None` to remove it from its project (owner).
    Project {
        /// The project id.
        project_id: Option<String>,
    },
    /// Mute or unmute for the caller alone (view permission; `ServerPages::session_mute`).
    Muted {
        /// Mute or unmute.
        muted: bool,
    },
}

/// One session's edit in [`ClientCore::edit_sessions`].
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SessionEdit {
    /// The session.
    pub session_id: String,
    /// What to change.
    pub change: SessionChange,
}

/// An edit of [`ClientCore::edit_sessions`] that was not saved.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SessionEditFailure {
    /// The session, whose row shows what it did before the edit.
    pub session_id: String,
    /// Why, as `edit_session` reports it.
    pub error: CoreError,
}

/// How the session list changed. Apply in order.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SessionListChange {
    /// Replace the whole list (after a connect or a full refresh).
    Reset {
        /// Every known session.
        sessions: Vec<SessionSummary>,
    },
    /// These sessions are new or changed.
    Upsert {
        /// The summaries.
        sessions: Vec<SessionSummary>,
    },
    /// These sessions were deleted or lost access.
    Remove {
        /// Their ids.
        ids: Vec<String>,
    },
}

impl From<CoreSummary> for SessionSummary {
    fn from(summary: CoreSummary) -> Self {
        let reported_unseen = omnigent_core::read_state::reported_unseen(&summary);
        let can_rename = summary.can_rename();
        let is_nested_member = summary.is_nested_member();
        let can_pin = summary.can_pin() && !is_nested_member;
        let can_archive = summary.can_archive();
        let can_stop = summary.is_stoppable();
        map_struct!(summary => Self {
            same: [
                id, title, preview, status, pending_requests, background_work_running, blocked_on,
                is_read_only, updated_at, workspace, agent_name, is_pinned, pin_stamp, is_muted,
                is_archived, permission_level, failure_message, terminal_first, created_at, owner,
                project_id, project_label, comments_count, created_by_session_id,
                client_create_token, automation_source_id, family, pull_request,
                pull_requests_synced, is_automation_run, archived_at,
            ],
            opt_into: [goal_observation, configuration],
            set: {
                reported_unseen: reported_unseen,
                can_rename: can_rename,
                can_pin: can_pin,
                is_nested_member: is_nested_member,
                can_archive: can_archive,
                can_stop: can_stop,
                pending_mirrors: summary
                    .pending_mirrors
                    .into_iter()
                    .map(|(session_id, count)| MirroredRequestCount { session_id, count })
                    .collect(),
            },
        })
    }
}

impl From<omnigent_core::session_search::SessionSearchPage> for SessionSearchPage {
    fn from(page: omnigent_core::session_search::SessionSearchPage) -> Self {
        Self {
            sessions: map_vec(page.sessions),
            next_cursor: page.next_cursor,
        }
    }
}

impl From<&SessionSummary> for CoreSummary {
    fn from(summary: &SessionSummary) -> Self {
        Self {
            goal_observation: summary.goal_observation.as_ref().map(Into::into),
            status: summary.status,
            pending_requests: summary.pending_requests,
            pending_mirrors: summary
                .pending_mirrors
                .iter()
                .map(|origin| (origin.session_id.clone(), origin.count))
                .collect(),
            background_work_running: summary.background_work_running,
            blocked_on: summary.blocked_on.clone(),
            is_read_only: summary.is_read_only,
            updated_at: summary.updated_at,
            workspace: summary.workspace.clone(),
            agent_name: summary.agent_name.clone(),
            is_pinned: summary.is_pinned,
            pin_stamp: summary.pin_stamp.clone(),
            is_muted: summary.is_muted,
            is_archived: summary.is_archived,
            permission_level: summary.permission_level,
            failure_message: summary.failure_message.clone(),
            configuration: summary.configuration.clone().map(Into::into),
            terminal_first: summary.terminal_first,
            created_at: summary.created_at,
            owner: summary.owner.clone(),
            project_id: summary.project_id.clone(),
            project_label: summary.project_label.clone(),
            comments_count: summary.comments_count,
            created_by_session_id: summary.created_by_session_id.clone(),
            client_create_token: summary.client_create_token.clone(),
            automation_source_id: summary.automation_source_id.clone(),
            family: summary.family.clone(),
            pull_request: summary.pull_request.clone(),
            pull_requests_synced: summary.pull_requests_synced,
            is_automation_run: summary.is_automation_run,
            archived_at: summary.archived_at,
            ..Self::new(
                summary.id.clone(),
                summary.title.clone(),
                summary.preview.clone(),
            )
        }
    }
}

/// The sessions matching `text` and `filter`: pinned first, then most recently updated, then by
/// id, so the list never reshuffles.
#[must_use]
#[uniffi::export]
pub fn filter_sessions(
    sessions: Vec<SessionSummary>,
    text: String,
    filter: SessionFilter,
) -> Vec<SessionSummary> {
    let core: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
    let matched = session_query::matching(&core, &text, filter);
    let mut by_id: std::collections::HashMap<String, SessionSummary> = sessions
        .into_iter()
        .map(|summary| (summary.id.clone(), summary))
        .collect();
    matched
        .into_iter()
        .filter_map(|summary| by_id.remove(&summary.id))
        .collect()
}

/// The session ids in each of `projects`, in `sessions`' order: sessions the viewer owns that
/// carry the project's id or its legacy label (the web's `sessionBelongsToProject`).
#[must_use]
#[uniffi::export]
pub fn project_members(
    projects: Vec<ProjectSummary>,
    sessions: Vec<SessionSummary>,
    viewer_id: Option<String>,
) -> Vec<Vec<String>> {
    let sessions: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
    projects::project_members(&projects, &sessions, viewer_id.as_deref())
}

/// Whether `viewer_id` owns `session`; an unreported owner counts as the viewer's (the web's
/// `isOwnedByViewer`).
#[must_use]
#[uniffi::export]
pub fn session_is_owned_by(session: SessionSummary, viewer_id: Option<String>) -> bool {
    CoreSummary::from(&session).is_owned_by(viewer_id.as_deref())
}

/// Whether `session` is a family member nested under another representative: it cannot be
/// pinned or moved on its own, and the sidebar indents it under its family.
#[must_use]
#[uniffi::export]
pub fn session_is_nested_member(session: SessionSummary) -> bool {
    CoreSummary::from(&session).is_nested_member()
}

/// Whether `session` shows pinned: a nested member shows its family's pin (its loaded
/// `representative`'s row, else the family's `pinned`); any other row shows its own pin.
#[must_use]
#[uniffi::export]
pub fn session_shows_pinned(
    session: SessionSummary,
    representative: Option<SessionSummary>,
) -> bool {
    families::shows_pinned(
        &CoreSummary::from(&session),
        representative.as_ref().map(CoreSummary::from).as_ref(),
    )
}

/// Whether `session` takes a pin slot when pinned: a standalone session or its family's
/// representative. The pin limit counts these, and pin order moves them.
#[must_use]
#[uniffi::export]
pub fn session_is_pin_unit(session: SessionSummary) -> bool {
    families::is_pin_unit(&CoreSummary::from(&session))
}

/// Whether `sessions` can move to a project together.
///
/// Every nested family member among them needs its representative selected too: only
/// representatives are written, and each moves its family. `edit_sessions` refuses every move of
/// a selection that cannot.
#[must_use]
#[uniffi::export]
pub fn sessions_can_move_together(sessions: Vec<SessionSummary>) -> bool {
    let core: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
    families::can_move_together(&core)
}

/// How many pin slots `sessions` use: their pinned, unarchived standalone sessions and family
/// representatives. Nested members never use a slot.
#[must_use]
#[uniffi::export]
pub fn pinned_unit_count(sessions: Vec<SessionSummary>) -> u32 {
    let core: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
    u32::try_from(families::pinned_units(&core).len()).unwrap_or(u32::MAX)
}

/// The display title of a list filter.
#[must_use]
#[uniffi::export]
pub fn session_filter_title(filter: SessionFilter) -> String {
    filter.title().to_owned()
}

impl ClientCore {
    /// The core's form of `change`, a pin stamped with the host clock.
    fn core_change(&self, change: SessionChange) -> CoreChange {
        match change {
            SessionChange::Title { title } => CoreChange::Title(title),
            SessionChange::Pinned { pinned } => CoreChange::Pinned {
                pinned,
                at_ms: self.unix_ms(),
            },
            SessionChange::Archived {
                archived,
                delete_worktree,
            } => CoreChange::Archived {
                archived,
                delete_worktree,
            },
            SessionChange::Project { project_id } => CoreChange::Project(project_id),
            SessionChange::Muted { muted } => CoreChange::Muted(muted),
        }
    }

    /// Returns once the engine has published what the calls so far caused. A row edit and a
    /// connect answer through this, so the host holds the changed rows, or the phases passed
    /// through, before it reads the answer.
    pub(crate) async fn events_published(&self) {
        let (reply, published) = oneshot::channel();
        self.post(Msg::EventsPublished(reply));
        // The engine drops the reply only once it has shut down and publishes nothing more.
        published.await.unwrap_or(());
    }
}

session_methods! {
    /// Renames, pins or archives `session_id` after a fresh permission check.
    async fn edit_session(session_id: String, change: SessionChange) -> SessionSummary
        => publish into |this, s| s.edit_session(&session_id, this.core_change(change));
    /// Ends the session's live process (`stop_session`); the transcript stays.
    async fn stop_session(session_id: String) -> () => |s| s.stop_session(&session_id);
    /// Deletes the session and its history (owner); it leaves the list.
    async fn delete_session(session_id: String) -> () => publish |_this, s| s.delete_session(&session_id);
    /// Deletes the session and, with `delete_branch`, its worktree and local git branch.
    async fn delete_session_with_branch(session_id: String, delete_branch: bool) -> ()
        => publish |_this, s| s.delete_session_with_branch(&session_id, delete_branch);
    /// Leaves a session shared with the caller; it leaves the list.
    async fn leave_session(session_id: String) -> () => publish |_this, s| s.leave_session(&session_id);
    /// The caller's projects in display order.
    async fn projects() -> Vec<ProjectSummary> => |s| s.projects();
    /// Creates an empty project.
    async fn create_project(name: String) -> ProjectSummary => |s| s.create_project(&name);
    /// Renames a project (promoting a label-only one) and re-files its members.
    async fn rename_project(project: ProjectSummary, name: String) -> ProjectSummary
        => publish |_this, s| s.rename_project(&project, &name);
    /// Deletes a project after archiving and unfiling its members.
    async fn delete_project(project: ProjectSummary) -> ()
        => publish |_this, s| s.delete_project(&project);
    /// How many of a project's sessions, archived included, have an agent still working.
    async fn project_working_sessions(project: ProjectSummary) -> u32
        => |s| s.project_working_sessions(&project);
    /// Up to `limit` sessions whose title or message content matches `query`.
    async fn search_sessions(
        query: String,
        in_messages: bool,
        limit: u32,
    ) -> Vec<SessionSummary> => vec |s| s.search_sessions(
        &query,
        if in_messages { SearchScope::Content } else { SearchScope::Title },
        limit,
    );
    /// Recent updated sessions for the command palette, including archived ones.
    async fn recent_palette_sessions(limit: u32) -> Vec<SessionSummary>
        => vec |s| s.recent_palette_sessions(limit);
    /// The page after `after` of up to `limit` unarchived sessions whose title matches `query`.
    async fn search_session_titles(
        query: String,
        after: Option<String>,
        limit: u32,
    ) -> SessionSearchPage
        => into |s| s.search_session_page(&query, SearchScope::Title, false, after.as_deref(), limit);
}

#[uniffi::export]
impl ClientCore {
    /// Edits several sessions at once (archiving a selection): every row changes in one
    /// `SessionListChanged` upsert before any request, then the writes run side by side.
    /// Returns the edits that were not saved, in the order given; each put its own row back.
    pub async fn edit_sessions(&self, edits: Vec<SessionEdit>) -> Vec<SessionEditFailure> {
        let (ids, edits): (Vec<String>, Vec<_>) = edits
            .into_iter()
            .map(|edit| {
                let change = self.core_change(edit.change);
                (edit.session_id.clone(), (edit.session_id, change))
            })
            .unzip();
        let results = self.sessions().edit_sessions(edits).await;
        self.events_published().await;
        ids.into_iter()
            .zip(results)
            .filter_map(|(session_id, result)| {
                result.err().map(|error| SessionEditFailure {
                    session_id,
                    error: CoreError::from(error),
                })
            })
            .collect()
    }
}

/// One page of a session search.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SessionSearchPage {
    /// The matches, most recent first.
    pub sessions: Vec<SessionSummary>,
    /// The `after` cursor of the next page; `None` on the last.
    pub next_cursor: Option<String>,
}

pub use omnigent_core::session_attention::{AttentionState, AttentionTotals, SessionAttention};

/// The attention of `session`; `is_unread` is the host's read state.
#[uniffi::export]
pub fn session_attention(session: SessionSummary, is_unread: bool) -> SessionAttention {
    SessionAttention::of(&CoreSummary::from(&session), is_unread)
}

/// The totals over `sessions`; `unread_ids` are the sessions the host considers unread.
#[uniffi::export]
pub fn attention_totals(sessions: Vec<SessionSummary>, unread_ids: Vec<String>) -> AttentionTotals {
    let unread: std::collections::HashSet<String> = unread_ids.into_iter().collect();
    let core: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
    AttentionTotals::of(&core, |id| unread.contains(id))
}
