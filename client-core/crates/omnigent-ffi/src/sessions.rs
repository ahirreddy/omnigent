//! Session summaries, filtering, sidebar ordering, kanban board, sharing, host switching, agent trees, queuing, slash commands, and canvas layout.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::sync::{Arc, Mutex};

use futures::channel::oneshot;
use omnigent_core::agent_tree as tree_core;
pub use omnigent_core::agent_tree::{AgentActivity, AgentRole};
use omnigent_core::attachments::{HoldId, UploadFile};
use omnigent_core::canvas as canvas_core;
pub use omnigent_core::canvas::{CanvasPosition, snap as snap_canvas_position};
use omnigent_core::creation as core_creation;
use omnigent_core::events::SendPayload;
pub use omnigent_core::events::{HarnessQueue, HarnessQueueItem};
use omnigent_core::host_switch as switch_core;
pub use omnigent_core::host_switch::SignInLink as SessionSignInLink;
pub use omnigent_core::mentions::RecalledMessage;
use omnigent_core::project_board as board_core;
pub use omnigent_core::project_board::{BoardCard, BoardColumn, BoardDropAction, BoardLane};
pub use omnigent_core::project_repository::{
    FolderProject as FolderProjectRequest, ProjectTarget as ProjectRunTarget,
    RepositoryProject as RepositoryProjectRequest,
};
use omnigent_core::project_settings as core_settings;
pub use omnigent_core::project_settings::{ProjectSettings, ProjectSortMode};
use omnigent_core::projects;
pub use omnigent_core::projects::ProjectSummary;
pub use omnigent_core::reply_draft::{ReplyDraft, ReplyQuote};
pub use omnigent_core::rewind::{
    RestoredPrompt, RewindAttachment, RewindPrompt, RewindPrompts, Rewound, UnrestoredAttachment,
};
pub use omnigent_core::session_attention::{AttentionState, AttentionTotals, SessionAttention};
use omnigent_core::session_environment as environment;
pub use omnigent_core::session_environment::SessionEnvironment;
use omnigent_core::session_families as families;
pub use omnigent_core::session_families::{
    SessionFamily, SiblingDestinations as SiblingSessionDestinations,
};
use omnigent_core::session_index::SessionIndex as CoreIndex;
pub use omnigent_core::session_index::{SessionAttentionChange, SessionIndexChange};
use omnigent_core::session_query;
pub use omnigent_core::session_query::SessionFilter;
use omnigent_core::session_search::SearchScope;
pub use omnigent_core::sessions::{RowPullRequest, SummaryStatus as SessionListStatus};
use omnigent_core::sessions::{SessionChange as CoreChange, SessionSummary as CoreSummary};
use omnigent_core::share as share_core;
pub use omnigent_core::share::{ManagingAutomation, WorkspaceSharing};
use omnigent_core::slash as slash_core;
pub use omnigent_core::slash::{Skill, SkillCatalog, SlashAction, SlashCommand, SlashOptions};

use crate::client::{ClientCore, DraftAttachment, MessageSent};
use crate::configuration::SessionConfiguration;
use crate::creation::{CreationGit, CreationHost, RunnerLaunch, SandboxProviderOption};
use crate::engine::{Msg, lock};
use crate::errors::CoreError;
use crate::macros::{export_fns, ffi_records, map_vec, session_methods, struct_from};
use crate::transcript::SessionGoalObservation;

ffi_records! {
    /// Pending requests mirrored from another session.
    pub struct MirroredRequestCount { session_id: String, count: u32 }
    /// One session row in the sidebar or search list.
    pub struct SessionSummary {
        #[uniffi(default)] goal_observation: Option<SessionGoalObservation>,
        id: String, title: String, preview: String, status: SessionListStatus,
        #[uniffi(default)] pending_requests: u32,
        #[uniffi(default)] pending_mirrors: Vec<MirroredRequestCount>,
        #[uniffi(default)] reported_unseen: bool,
        is_read_only: bool, updated_at: i64, workspace: String, agent_name: String,
        is_pinned: bool, is_archived: bool, permission_level: Option<i64>,
        failure_message: Option<String>, can_rename: bool, can_pin: bool, can_archive: bool,
        #[uniffi(default)] configuration: Option<SessionConfiguration>,
        #[uniffi(default)] terminal_first: bool,
        #[uniffi(default)] created_at: i64,
        #[uniffi(default)] owner: Option<String>,
        #[uniffi(default)] project_id: Option<String>,
        #[uniffi(default)] project_label: Option<String>,
        #[uniffi(default)] comments_count: u64,
        #[uniffi(default)] can_stop: bool,
        #[uniffi(default)] pin_stamp: Option<String>,
        #[uniffi(default)] is_muted: bool,
        #[uniffi(default)] created_by_session_id: Option<String>,
        #[uniffi(default)] client_create_token: Option<String>,
        #[uniffi(default)] automation_source_id: Option<String>,
        #[uniffi(default)] family: Option<SessionFamily>,
        #[uniffi(default)] is_nested_member: bool,
        #[uniffi(default)] background_work_running: bool,
        #[uniffi(default)] blocked_on: Option<String>,
        #[uniffi(default)] pull_request: Option<RowPullRequest>,
        #[uniffi(default)] pull_requests_synced: bool,
        #[uniffi(default)] is_automation_run: bool,
        #[uniffi(default)] archived_at: Option<i64>,
    }
    /// One session edit in a batch update.
    pub struct SessionEdit { session_id: String, change: SessionChange }
    /// One failed edit returned by `edit_sessions`.
    [Clone, PartialEq, Eq]
    pub struct SessionEditFailure { session_id: String, error: CoreError }
    /// One page of session search matches.
    pub struct SessionSearchPage { sessions: Vec<SessionSummary>, next_cursor: Option<String> }
    /// Resolved execution environment for one host.
    pub struct HostEnvironment { host_id: String, environment: SessionEnvironment }
    /// One permission grant on a session.
    pub struct SessionGrant { user_id: String, level: u8, is_owner: bool }
    /// Session grants and managing automation, if any.
    pub struct SessionPermissions {
        grants: Vec<SessionGrant>, managed_by: Option<ManagingAutomation>,
    }
    /// One agent node in a session's spawn tree.
    pub struct AgentNode {
        session_id: String, parent_id: Option<String>, depth: u32, name: String,
        role: AgentRole, activity: AgentActivity, status_label: String,
        status_detail: Option<String>, is_settled: bool, preview: Option<String>,
        routed_model: Option<String>, child_count: u32,
        #[uniffi(default)] is_side_chat: bool,
        #[uniffi(default = None)] harness: Option<String>,
    }
    /// Depth-first spawn tree for a session family.
    pub struct AgentTree { root_id: String, nodes: Vec<AgentNode> }
    /// Formatted cost tag for one agent in a tree.
    pub struct AgentCostTag { id: String, label: String }
    /// Composer attachments held for a queued message.
    [Clone, PartialEq]
    pub struct HeldAttachments { id: u64, items: Vec<DraftAttachment> }
    /// Submission timing modes supported by the running native harness.
    [Clone, Default, PartialEq, Eq]
    pub struct NativeSubmissionModes { can_queue: bool, can_steer: bool }
    /// File carried by an external message outside the composer.
    [Clone, PartialEq, Eq]
    pub struct ExternalAttachment { filename: String, media_type: Option<String>, data: Vec<u8> }
    /// Shell-command composer check result.
    [Clone, PartialEq, Eq]
    pub struct ShellInput { refusal: Option<String> }
}

/// A change to a session's organization metadata.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror session metadata edits")]
pub enum SessionChange {
    Title {
        title: String,
    },
    Pinned {
        pinned: bool,
    },
    Archived {
        archived: bool,
        delete_worktree: bool,
    },
    Project {
        project_id: Option<String>,
    },
    Muted {
        muted: bool,
    },
}

/// Incremental or full update to the session list.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(
    missing_docs,
    reason = "variants mirror session list update operations"
)]
pub enum SessionListChange {
    Reset { sessions: Vec<SessionSummary> },
    Upsert { sessions: Vec<SessionSummary> },
    Remove { ids: Vec<String> },
}

/// Outcome of moving a session into a newly provisioned sandbox.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(missing_docs, reason = "variants mirror sandbox move outcomes")]
pub enum SandboxMoveOutcome {
    Started,
    Unconfirmed { error: CoreError },
}

/// Receives intermediate Canvas pages before the full board completes.
#[uniffi::export(with_foreign)]
pub trait CanvasPageListener: Send + Sync {
    /// Delivers accumulated visible rows in server order.
    fn on_page(&self, sessions: Vec<SessionSummary>);
}

/// Incrementally maintained session index in display order.
#[derive(Debug, Default, uniffi::Object)]
pub struct SessionIndex {
    index: Mutex<CoreIndex>,
}

#[uniffi::export]
impl SessionIndex {
    /// Creates an empty session index.
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    /// Replaces every session and unread id set.
    pub fn reset(
        &self,
        sessions: Vec<SessionSummary>,
        unread_ids: Vec<String>,
    ) -> SessionIndexChange {
        let sessions = sessions.iter().map(CoreSummary::from).collect();
        lock(&self.index).reset(sessions, unread_ids.into_iter().collect())
    }

    /// Applies upserted sessions and removed session ids.
    pub fn update(
        &self,
        upserted: Vec<SessionSummary>,
        removed: Vec<String>,
    ) -> SessionIndexChange {
        let upserted = upserted.iter().map(CoreSummary::from).collect();
        lock(&self.index).update(upserted, &removed)
    }

    /// Replaces the unread session ids.
    pub fn set_unread(&self, unread_ids: Vec<String>) -> SessionIndexChange {
        lock(&self.index).set_unread(unread_ids.into_iter().collect())
    }

    /// Updates the search text and filter.
    pub fn set_query(&self, text: String, filter: SessionFilter) -> SessionIndexChange {
        lock(&self.index).set_query(&text, filter)
    }
}

struct_from!(CoreSummary => SessionSummary {
    same: [
        id, title, preview, status, pending_requests, background_work_running, blocked_on,
        is_read_only, updated_at, workspace, agent_name, is_pinned, pin_stamp, is_muted,
        is_archived, permission_level, failure_message, terminal_first, created_at, owner,
        project_id, project_label, comments_count, created_by_session_id,
        client_create_token, automation_source_id, family, pull_request,
        pull_requests_synced, is_automation_run, archived_at,
    ],
    opt_into: [goal_observation, configuration],
    pre(summary): {
        reported_unseen: omnigent_core::read_state::reported_unseen(summary),
        can_rename: summary.can_rename(),
        is_nested_member: summary.is_nested_member(),
        can_pin: summary.can_pin() && !summary.is_nested_member(),
        can_archive: summary.can_archive(),
        can_stop: summary.is_stoppable(),
    },
    set(summary): {
        pending_mirrors: summary
            .pending_mirrors
            .into_iter()
            .map(|(session_id, count)| MirroredRequestCount { session_id, count })
            .collect(),
    },
});

struct_from!(omnigent_core::session_search::SessionSearchPage => SessionSearchPage {
    same: [next_cursor], vec_into: [sessions],
});
struct_from!(share_core::SessionGrant => SessionGrant {
    same: [user_id, level], pre(grant): { is_owner: grant.is_owner() },
});
struct_from!(share_core::SessionPermissions => SessionPermissions {
    same: [managed_by], vec_into: [grants],
});
struct_from!(tree_core::AgentNode => AgentNode {
    same: [
        session_id, parent_id, depth, name, role, preview, routed_model, child_count,
        is_side_chat, harness,
    ],
    pre(node): { is_settled: node.status.activity.is_settled() },
    set(node): {
        activity: node.status.activity,
        status_label: node.status.label,
        status_detail: node.status.detail,
    },
});
struct_from!(tree_core::AgentTree => AgentTree { same: [root_id], vec_into: [nodes] });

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

fn core_canvas_inputs(
    sessions: &[SessionSummary],
    projects: Vec<ProjectSummary>,
    saved: HashMap<String, CanvasPosition>,
) -> (
    Vec<CoreSummary>,
    Vec<ProjectSummary>,
    BTreeMap<String, CanvasPosition>,
) {
    (
        sessions.iter().map(Into::into).collect(),
        projects,
        saved.into_iter().collect(),
    )
}

export_fns! {
    /// Filters and orders `sessions` matching `text` and `filter`.
    fn filter_sessions(
        sessions: Vec<SessionSummary>,
        text: String,
        filter: SessionFilter,
    ) -> Vec<SessionSummary> => {
        let core: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
        let matched = session_query::matching(&core, &text, filter);
        let mut by_id: HashMap<String, SessionSummary> = sessions
            .into_iter()
            .map(|summary| (summary.id.clone(), summary))
            .collect();
        matched.into_iter().filter_map(|summary| by_id.remove(&summary.id)).collect()
    };
    /// Returns session ids belonging to each project in `sessions`' order.
    fn project_members(
        projects: Vec<ProjectSummary>,
        sessions: Vec<SessionSummary>,
        viewer_id: Option<String>,
    ) -> Vec<Vec<String>> => {
        let sessions: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
        projects::project_members(&projects, &sessions, viewer_id.as_deref())
    };
    /// Returns whether `viewer_id` owns `session`.
    fn session_is_owned_by(session: SessionSummary, viewer_id: Option<String>) -> bool
        => CoreSummary::from(&session).is_owned_by(viewer_id.as_deref());
    /// Returns whether `session` is a nested family member.
    fn session_is_nested_member(session: SessionSummary) -> bool
        => CoreSummary::from(&session).is_nested_member();
    /// Returns whether `session` displays as pinned.
    fn session_shows_pinned(session: SessionSummary, representative: Option<SessionSummary>) -> bool
        => families::shows_pinned(
            &CoreSummary::from(&session),
            representative.as_ref().map(CoreSummary::from).as_ref(),
        );
    /// Returns whether `session` consumes a pin slot when pinned.
    fn session_is_pin_unit(session: SessionSummary) -> bool
        => families::is_pin_unit(&CoreSummary::from(&session));
    /// Returns whether `sessions` can move to a project together.
    fn sessions_can_move_together(sessions: Vec<SessionSummary>) -> bool => {
        let core: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
        families::can_move_together(&core)
    };
    /// Counts pin slots occupied by `sessions`.
    fn pinned_unit_count(sessions: Vec<SessionSummary>) -> u32 => {
        let core: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
        u32::try_from(families::pinned_units(&core).len()).unwrap_or(u32::MAX)
    };
    /// Returns the display title of `filter`.
    fn session_filter_title(filter: SessionFilter) -> String => filter.title().to_owned();
    /// Computes attention state for `session`.
    fn session_attention(session: SessionSummary, is_unread: bool) -> SessionAttention
        => SessionAttention::of(&CoreSummary::from(&session), is_unread);
    /// Computes attention totals across `sessions`.
    fn attention_totals(sessions: Vec<SessionSummary>, unread_ids: Vec<String>) -> AttentionTotals => {
        let unread: HashSet<String> = unread_ids.into_iter().collect();
        let core: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
        AttentionTotals::of(&core, |id| unread.contains(id))
    };
}

export_fns! {
    /// Computes each host's execution environment relative to `server_url`.
    fn host_environments(
        hosts: Vec<CreationHost>,
        server_url: String,
        this_machine_host_id: Option<String>,
    ) -> Vec<HostEnvironment> => {
        let hosts: Vec<core_creation::CreationHost> = map_vec(hosts);
        let this_machine = environment::this_machine_host_id(
            this_machine_host_id.as_deref(),
            environment::server_is_local(&server_url),
            &hosts,
        );
        hosts
            .iter()
            .map(|host| HostEnvironment {
                host_id: host.host_id.clone(),
                environment: environment::session_environment(Some(&host.host_id), &hosts, this_machine),
            })
            .collect()
    };
    /// Returns the host-choice token for managed sandboxes in project settings.
    fn project_sandbox_host_choice() -> String => core_settings::SANDBOX_HOST_CHOICE.to_owned();
    /// Builds kanban board columns for `project`.
    fn project_board(
        project: ProjectSummary,
        sessions: Vec<SessionSummary>,
        unread_ids: Vec<String>,
        draft_ids: Vec<String>,
        viewer_id: Option<String>,
        query: String,
    ) -> Vec<BoardColumn> => {
        let unread: HashSet<String> = unread_ids.into_iter().collect();
        let drafts: HashSet<String> = draft_ids.into_iter().collect();
        let summaries: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
        let rows = board_core::board_sessions(&project, &summaries, viewer_id.as_deref());
        let columns = board_core::board_columns(&rows, |session| {
            board_core::lane_of(session, unread.contains(&session.id), drafts.contains(&session.id))
        });
        let by_id: HashMap<&str, &CoreSummary> = rows.iter().map(|s| (s.id.as_str(), *s)).collect();
        board_core::filter_columns(columns, &query, |id| by_id.get(id).map(|row| (*row).clone()))
    };
    /// Returns the display title of a kanban lane.
    fn board_lane_title(lane: BoardLane) -> String => lane.title().to_owned();
    /// Returns session ids whose read marks change for a board drag action.
    fn board_read_marks(
        card: BoardCard,
        action: BoardDropAction,
        unread_ids: Vec<String>,
    ) -> Vec<String> => {
        let unread: HashSet<String> = unread_ids.into_iter().collect();
        board_core::read_marks(&card, action, |id| unread.contains(id))
    };
    /// Returns ids of sessions that newly arrived on the board.
    fn board_arrivals(sessions: Vec<SessionSummary>, known_ids: Vec<String>, now: i64) -> Vec<String> => {
        let known: BTreeSet<String> = known_ids.into_iter().collect();
        let summaries: Vec<CoreSummary> = sessions.iter().map(Into::into).collect();
        board_core::arrivals(&summaries, &known, now)
    };
    /// Returns the grantee identifier meaning anyone with the link.
    fn public_grantee() -> String => share_core::PUBLIC_GRANTEE.to_owned();
    /// Formats a reply draft's message with quoted blocks.
    fn reply_draft_message(draft: ReplyDraft) -> String => draft.message();
    /// Returns `draft` quoting `selection`.
    fn reply_draft_quoting(draft: ReplyDraft, selection: String) -> ReplyDraft
        => draft.quoting(&selection);
    /// Returns `draft` with quote `index` removed.
    fn reply_draft_removing(draft: ReplyDraft, index: u32) -> ReplyDraft
        => draft.removing(usize::try_from(index).unwrap_or(usize::MAX));
}

export_fns! {
    /// Checks whether composer `text` is a shell command and why it may be refused.
    fn composer_shell_input(
        text: String,
        harness: Option<String>,
        permission_level: Option<i64>,
        mentions: bool,
        quotes: bool,
        review_comments: bool,
    ) -> Option<ShellInput> => {
        let context = omnigent_core::shell_input::ShellSendContext {
            mentions, quotes, review_comments,
        };
        omnigent_core::shell_input::shell_input(&text, harness.as_deref(), permission_level, context)
            .map(|input| ShellInput { refusal: input.refusal.map(str::to_owned) })
    };
    /// Returns whether the model picker offers Smart Routing for the session.
    fn offers_smart_routing(configuration: SessionConfiguration, options: SlashOptions) -> bool
        => slash_core::offers_smart_routing(&configuration.into(), &options);
    /// Builds the slash menu for a session.
    fn slash_commands(
        configuration: SessionConfiguration,
        skills: Vec<Skill>,
        options: SlashOptions,
    ) -> Vec<SlashCommand> => slash_core::slash_commands(&configuration.into(), &skills, &options);
    /// Formats `skills` as slash menu entries for `harness`.
    fn skill_commands(harness: Option<String>, skills: Vec<Skill>) -> Vec<SlashCommand>
        => slash_core::skill_commands(harness.as_deref(), &skills);
    /// Resolves what sending `text` triggers in the slash command system.
    fn slash_action(
        text: String,
        has_attachments: bool,
        configuration: SessionConfiguration,
        skills: Vec<Skill>,
        options: SlashOptions,
    ) -> Option<SlashAction> => slash_core::slash_action(
        &text,
        has_attachments,
        &configuration.into(),
        &skills,
        &options,
    );
    /// Formats `/context` usage text.
    fn context_report(
        configuration: Option<SessionConfiguration>,
        tokens_used: Option<u64>,
        context_window: Option<u64>,
        items: u64,
    ) -> String => {
        let configuration = configuration.map(Into::into);
        slash_core::context_report(
            configuration.as_ref(),
            slash_core::ContextUsage { tokens_used, context_window, items },
        )
    };
    /// Formats `@`-mentioned workspace path markers for `harness`.
    fn mention_preamble(harness: Option<String>, paths: Vec<String>) -> String
        => omnigent_core::mentions::mention_preamble(harness.as_deref(), &paths);
    /// Formats `/mcp` text for the session's MCP servers.
    fn mcp_report(servers: Option<Vec<String>>) -> String
        => slash_core::mcp_report(servers.as_deref());
    /// Returns the board id for sessions outside any project.
    fn main_canvas_id() -> String => canvas_core::MAIN_CANVAS_ID.to_owned();
    /// Returns the canvas board id for `session`.
    fn canvas_id_for(
        session: SessionSummary,
        projects: Vec<ProjectSummary>,
        viewer_id: Option<String>,
    ) -> String => canvas_core::canvas_id_for(&(&session).into(), &projects, viewer_id.as_deref());
    /// Returns whether `session` appears on the Canvas page.
    fn is_canvas_session(session: SessionSummary, viewer_id: Option<String>) -> bool
        => canvas_core::is_canvas_session(&(&session).into(), viewer_id.as_deref());
    /// Computes merged card positions for the Canvas page.
    #[allow(
        clippy::implicit_hasher,
        reason = "UniFFI maps records to HashMap with the default hasher"
    )]
    fn canvas_positions(
        sessions: Vec<SessionSummary>,
        projects: Vec<ProjectSummary>,
        saved: HashMap<String, CanvasPosition>,
        viewer_id: Option<String>,
    ) -> HashMap<String, CanvasPosition> => {
        let (sessions, projects, saved) = core_canvas_inputs(&sessions, projects, saved);
        canvas_core::merge_canvas_positions(&sessions, &projects, &saved, viewer_id.as_deref())
            .into_iter()
            .collect()
    };
    /// Lays out `canvas_id`'s cards afresh.
    #[allow(
        clippy::implicit_hasher,
        reason = "UniFFI maps records to HashMap with the default hasher"
    )]
    fn reset_canvas_positions(
        sessions: Vec<SessionSummary>,
        projects: Vec<ProjectSummary>,
        saved: HashMap<String, CanvasPosition>,
        viewer_id: Option<String>,
        canvas_id: String,
    ) -> HashMap<String, CanvasPosition> => {
        let (sessions, projects, saved) = core_canvas_inputs(&sessions, projects, saved);
        canvas_core::reset_canvas_positions(
            &sessions,
            &projects,
            &saved,
            viewer_id.as_deref(),
            &canvas_id,
        )
        .into_iter()
        .collect()
    };
}

impl ClientCore {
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

    pub(crate) async fn events_published(&self) {
        let (reply, published) = oneshot::channel();
        self.post(Msg::EventsPublished(reply));
        published.await.unwrap_or(());
    }
}

session_methods! {
    /// Renames, pins, archives, moves, or mutes `session_id`.
    async fn edit_session(session_id: String, change: SessionChange) -> SessionSummary
        => publish into |this, s| s.edit_session(&session_id, this.core_change(change));
    /// Stops `session_id`'s live process while keeping its transcript.
    fwd stop_session(session_id: String = r) -> ();
    /// Deletes `session_id` and its history.
    fwd delete_session(session_id: String = r) -> () => publish;
    /// Deletes `session_id` and optionally its worktree and branch.
    fwd delete_session_with_branch(session_id: String = r, delete_branch: bool) -> () => publish;
    /// Leaves a shared session.
    fwd leave_session(session_id: String = r) -> () => publish;
    /// Lists the caller's projects in display order.
    fwd projects() -> Vec<ProjectSummary>;
    /// Creates an empty project.
    fwd create_project(name: String = r) -> ProjectSummary;
    /// Renames `project` and refiles its members.
    fwd rename_project(project: ProjectSummary = r, name: String = r) -> ProjectSummary => publish;
    /// Deletes `project` after archiving and unfiling its members.
    fwd delete_project(project: ProjectSummary = r) -> () => publish;
    /// Counts sessions in `project` that have a working agent.
    fwd project_working_sessions(project: ProjectSummary = r) -> u32;
    /// Searches sessions by title or message content.
    async fn search_sessions(query: String, in_messages: bool, limit: u32) -> Vec<SessionSummary>
        => vec |s| s.search_sessions(
            &query,
            if in_messages { SearchScope::Content } else { SearchScope::Title },
            limit,
        );
    /// Lists recent updated sessions for the command palette.
    fwd recent_palette_sessions(limit: u32) -> Vec<SessionSummary> => vec;
    /// Searches a page of unarchived session titles.
    async fn search_session_titles(
        query: String,
        after: Option<String>,
        limit: u32,
    ) -> SessionSearchPage
        => into |s| s.search_session_page(&query, SearchScope::Title, false, after.as_deref(), limit);
    /// Reads stored new-session defaults for `project`.
    fwd project_settings(project: ProjectSummary = r) -> ProjectSettings;
    /// Saves new-session defaults for `project`.
    fwd save_project_settings(
        project: ProjectSummary = r,
        settings: ProjectSettings = r,
        always_use_worktree: bool,
    ) -> ProjectSummary;
    /// Sets or clears `project`'s emoji icon.
    fwd set_project_icon(project: ProjectSummary = r, icon: Option<String> = d) -> ProjectSummary;
    /// Reads the current project sort mode.
    fwd project_sort_mode() -> ProjectSortMode;
    /// Resets project ordering to alphabetical.
    fwd sort_projects_alphabetically() -> ();
    /// Moves `session_id` into `target_id`'s pin slot.
    async fn move_pin(session_id: String, target_id: String) -> ()
        => publish |this, s| s.move_pin(&session_id, &target_id, this.unix_ms());
    /// Moves `session_id` into or out of a nest.
    fwd move_to_nest(session_id: String = r, destination_id: Option<String> = d) -> () => publish unit;
    /// Persists the explicit pin order.
    async fn set_pin_order(session_ids: Vec<String>) -> ()
        => publish |this, s| s.set_pin_order(&session_ids, this.unix_ms());
    /// Saves manual project order.
    fwd save_project_order(projects: Vec<ProjectSummary> = r) -> Vec<ProjectSummary> => publish;
    /// Lists the server's hosts.
    fwd hosts() -> Vec<CreationHost> => vec;
    /// Creates a project from a repository.
    fwd create_repository_project(request: RepositoryProjectRequest = r) -> ProjectSummary => publish;
    /// Creates a project folder on `host_id`.
    fwd create_project_folder(host_id: String = r, name: String = r) -> String;
    /// Creates a folder-backed project.
    fwd create_folder_project(request: FolderProjectRequest = r) -> ProjectSummary => publish;
}

session_methods! {
    /// Reads workspace file sharing status for `session_id`.
    fwd workspace_sharing(session_id: String = r) -> WorkspaceSharing;
    /// Enables or disables workspace file sharing for `session_id`.
    fwd set_workspace_sharing(session_id: String = r, enabled: bool) -> WorkspaceSharing;
    /// Lists grants and managing automation for `session_id`.
    fwd session_permissions(session_id: String = r) -> SessionPermissions => into;
    /// Lists grants for `session_id`.
    fwd session_grants(session_id: String = r) -> Vec<SessionGrant> => vec;
    /// Grants `user_id` access `level` on `session_id`.
    fwd grant_session_access(session_id: String = r, user_id: String = r, level: u8) -> SessionGrant => into;
    /// Revokes `user_id`'s access on `session_id`.
    fwd revoke_session_access(session_id: String = r, user_id: String = r) -> ();
    /// Moves `session_id` to `host_id` in `workspace`.
    fwd switch_session_host(
        session_id: String = r,
        host_id: String = r,
        workspace: String = r,
    ) -> RunnerLaunch => into;
    /// Resumes an unbound session on `host_id`.
    async fn resume_session_on_host(
        session_id: String,
        host_id: String,
        workspace: String,
        git: Option<CreationGit>,
    ) -> String => |s| async move {
        let git = git.map(|mut git| {
            git.base_branch = git.base_branch.filter(|base| !base.trim().is_empty());
            git
        });
        s.resume_session_on_host(&session_id, &host_id, &workspace, git.as_ref()).await
    };
    /// Reads the live sign-in link for `session_id`'s terminal.
    fwd session_sign_in_link(session_id: String = r) -> SessionSignInLink;
    /// Reads the spawn tree containing `session_id`.
    fwd agent_tree(session_id: String = r) -> AgentTree => into;
    /// Restores held queued attachments back to `session_id`'s composer.
    fn restore_held_attachments(session_id: String, hold: u64) -> Result<()>
        => |s| s.restore_held_attachments(&session_id, HoldId::new(hold));
    /// Discards held queued attachments for `session_id`.
    fn discard_held_attachments(session_id: String, hold: u64) -> Result<()>
        => |s| s.discard_held_attachments(&session_id, HoldId::new(hold));
    /// Confirms an uncertain send if its receipt already arrived.
    fn confirm_received_send(session_id: String) -> bool => |s| s.confirm_received_send(&session_id);
    /// Reads messages queued by the running harness.
    fwd harness_queue(session_id: String = r) -> Option<HarnessQueue>;
    /// Starts or promotes a queued harness item.
    fwd start_harness_queue(session_id: String = r, action: String = r) -> ();
    /// Submits held composer content to the native harness queue or live turn.
    async fn submit_native_message(
        session_id: String,
        text: String,
        hold: Option<u64>,
        harness: Option<String>,
        paths: Vec<String>,
        queue_after_turn: bool,
    ) -> MessageSent => publish into |_this, s| s.submit_native_message(
        &session_id, &text, hold.map(HoldId::new), harness.as_deref(), &paths, queue_after_turn,
    );
    /// Reads skills available to `session_id`.
    fwd session_skills(session_id: String = r) -> SkillCatalog;
    /// Reads skills visible to `harness` at `path` on `host_id`.
    fwd host_skills(
        host_id: String = r,
        harness: String = r,
        path: String = r,
        agent_id: Option<String> = d,
    ) -> SkillCatalog;
    /// Reads server-backed slash command options.
    fwd slash_options() -> SlashOptions;
    /// Enables or disables Smart Routing for `session_id`.
    async fn set_smart_routing(session_id: String, enabled: bool) -> SessionSummary
        => into |s| s.set_smart_routing(enabled, &session_id);
    /// Runs `/clear` on `session_id`.
    fwd clear_context(session_id: String = r) -> Option<String>;
    /// Lists prompts eligible for `/rewind`.
    fwd rewind_prompts(session_id: String = r, after: Option<String> = d) -> RewindPrompts;
    /// Rewinds `session_id` to before `item_id`.
    fwd rewind_session(session_id: String = r, item_id: String = r) -> Rewound;
    /// Restores a rewound prompt into its new session's composer.
    fwd restore_rewound_prompt(rewound: Rewound = r) -> RestoredPrompt;
    /// Enables or disables background session title generation.
    fn set_background_session_titles(enabled: bool) -> ()
        => |s| s.set_background_session_titles(enabled);
    /// Invokes a skill command through the send gate.
    async fn run_skill(
        session_id: String,
        text: String,
        name: String,
        arguments: String,
    ) -> MessageSent
        => publish into |_this, s| s.send_command(&session_id, &text, SendPayload::Skill { name, arguments });
    /// Compacts conversation context through the send gate.
    async fn compact(session_id: String, text: String) -> MessageSent
        => publish into |_this, s| s.send_command(&session_id, &text, SendPayload::Compact);
    /// Reads the full Canvas board while reporting intermediate pages.
    async fn canvas_sessions_with_progress(
        viewer_id: Option<String>,
        listener: Arc<dyn CanvasPageListener>,
    ) -> Vec<SessionSummary> => vec |s| s.canvas_sessions_with_progress(viewer_id.as_deref(), move |rows| {
        listener.on_page(map_vec(rows.to_vec()));
    });
    /// Reads all Canvas sessions for `viewer_id`.
    fwd canvas_sessions(viewer_id: Option<String> = d) -> Vec<SessionSummary> => vec;
}

#[uniffi::export]
impl ClientCore {
    /// Applies multiple session edits concurrently and returns any failures in input order.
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

    /// Saves the viewer's project mute state.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn set_project_muted(
        &self,
        project: ProjectSummary,
        muted: bool,
    ) -> Result<ProjectSummary, CoreError> {
        let project = self.sessions().set_project_muted(&project, muted).await?;
        self.post(Msg::List(crate::list_driver::ListMsg::RefreshProjects));
        Ok(project)
    }

    /// Returns a prose preview of `session_id`'s latest agent reply for its board card.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn board_reply_preview(
        &self,
        session_id: String,
    ) -> Result<Option<String>, CoreError> {
        let reply = self
            .sessions()
            .last_reply(&session_id)
            .await
            .map_err(CoreError::from)?;
        Ok(reply
            .map(|text| board_core::leading_sentences(&text, board_core::REPLY_PREVIEW_SENTENCES))
            .filter(|preview| !preview.is_empty()))
    }

    /// Lists sandbox providers that accept a moved session.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn sandbox_move_options(&self) -> Result<Vec<SandboxProviderOption>, CoreError> {
        let providers = self
            .sessions()
            .sandbox_move_options()
            .await
            .map_err(CoreError::from)?;
        Ok(providers
            .into_iter()
            .map(|provider| SandboxProviderOption {
                label: omnigent_core::sandbox::sandbox_option_label(Some(&provider)),
                max_repos: 1,
                provider: Some(provider),
            })
            .collect())
    }

    /// Moves `session_id` into a newly provisioned sandbox.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`] or [`CoreError::Entropy`].
    pub async fn move_session_to_sandbox(
        &self,
        session_id: String,
        provider: Option<String>,
        repository: String,
        branch: String,
    ) -> Result<SandboxMoveOutcome, CoreError> {
        let target = switch_core::SandboxMoveTarget {
            provider,
            repository,
            branch,
            host_id: Some(self.random_host_id()?),
        };
        let moved = self
            .sessions()
            .move_session_to_sandbox(&session_id, &target)
            .await
            .map_err(CoreError::from)?;
        Ok(match moved {
            switch_core::SandboxMove::Started => SandboxMoveOutcome::Started,
            switch_core::SandboxMove::Unconfirmed(error) => SandboxMoveOutcome::Unconfirmed {
                error: error.into(),
            },
        })
    }

    /// Reads cost tags for `session_id` and its descendants in tree order.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn agent_cost_tags(
        &self,
        session_id: String,
    ) -> Result<Option<Vec<AgentCostTag>>, CoreError> {
        let costs = self
            .sessions()
            .agent_costs(&session_id)
            .await
            .map_err(CoreError::from)?;
        Ok(costs.map(|costs| {
            costs
                .into_iter()
                .filter_map(|cost| {
                    cost.label()
                        .map(|label| AgentCostTag { id: cost.id, label })
                })
                .collect()
        }))
    }

    /// Uploads `files` and sends `text` to `session_id` without touching its composer draft.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Attachment`] or [`CoreError::Session`].
    pub async fn send_external_message(
        &self,
        session_id: String,
        text: String,
        files: Vec<ExternalAttachment>,
    ) -> Result<(), CoreError> {
        let policy = self.sessions().attachment_policy();
        let files = files
            .into_iter()
            .map(|file| {
                UploadFile::under(
                    &file.filename,
                    file.media_type.as_deref(),
                    file.data,
                    &policy,
                )
            })
            .collect::<Result<Vec<_>, _>>()
            .map_err(CoreError::from)?;
        let boundary = self.inner.upload_boundary(0)?;
        self.sessions()
            .send_external_message(&session_id, &text, &files, &boundary)
            .await
            .map(|_| ())
            .map_err(CoreError::from)
    }

    /// Moves uploaded composer attachments out of `session_id`'s draft into a queue hold.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub fn hold_attachments(
        &self,
        session_id: String,
    ) -> Result<Option<HeldAttachments>, CoreError> {
        let held = self
            .sessions()
            .hold_attachments(&session_id)
            .map_err(CoreError::from)?;
        Ok(held.map(|(id, items)| HeldAttachments {
            id: id.get(),
            items: items.iter().map(Into::into).collect(),
        }))
    }

    /// Reads the live terminal's supported submission modes.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn native_submission_modes(
        &self,
        session_id: String,
    ) -> Result<NativeSubmissionModes, CoreError> {
        let (can_queue, can_steer) = self.sessions().native_submission_modes(&session_id).await?;
        Ok(NativeSubmissionModes {
            can_queue,
            can_steer,
        })
    }

    /// Sends a queued message with its held attachments and `@`-mentioned paths.
    ///
    /// # Errors
    ///
    /// Returns [`CoreError::Session`].
    pub async fn send_queued_message(
        &self,
        session_id: String,
        text: String,
        hold: Option<u64>,
        harness: Option<String>,
        paths: Vec<String>,
    ) -> Result<MessageSent, CoreError> {
        let sent = self
            .sessions()
            .send_queued_message(
                &session_id,
                &text,
                hold.map(HoldId::new),
                harness.as_deref(),
                &paths,
            )
            .await;
        self.finish_send(sent).await
    }
}
