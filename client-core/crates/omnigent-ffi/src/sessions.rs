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
use crate::macros::{
    export_fns, export_impl, ffi_enums, ffi_records, map_vec, session_methods, struct_from,
};
use crate::transcript::SessionGoalObservation;

ffi_records! {
    pub struct MirroredRequestCount { session_id: String, count: u32 }
    pub struct SessionSummary {
        ?goal_observation: Option<SessionGoalObservation>,
        id: String, title: String, preview: String, status: SessionListStatus,
        ?pending_requests: u32, ?pending_mirrors: Vec<MirroredRequestCount>, ?reported_unseen: bool,
        is_read_only: bool, updated_at: i64, workspace: String, agent_name: String,
        is_pinned: bool, is_archived: bool, permission_level: Option<i64>,
        failure_message: Option<String>, can_rename: bool, can_pin: bool, can_archive: bool,
        ?configuration: Option<SessionConfiguration>, ?terminal_first: bool, ?created_at: i64,
        ?owner: Option<String>, ?project_id: Option<String>, ?project_label: Option<String>,
        ?comments_count: u64, ?can_stop: bool, ?pin_stamp: Option<String>, ?is_muted: bool,
        ?created_by_session_id: Option<String>, ?client_create_token: Option<String>,
        ?automation_source_id: Option<String>, ?family: Option<SessionFamily>,
        ?is_nested_member: bool, ?background_work_running: bool, ?blocked_on: Option<String>,
        ?pull_request: Option<RowPullRequest>, ?pull_requests_synced: bool,
        ?is_automation_run: bool, ?archived_at: Option<i64>,
    }
    pub struct SessionEdit { session_id: String, change: SessionChange }
    [Clone, PartialEq, Eq]
    pub struct SessionEditFailure { session_id: String, error: CoreError }
    pub struct SessionSearchPage { sessions: Vec<SessionSummary>, next_cursor: Option<String> }
    pub struct HostEnvironment { host_id: String, environment: SessionEnvironment }
    pub struct SessionGrant { user_id: String, level: u8, is_owner: bool }
    pub struct SessionPermissions { grants: Vec<SessionGrant>, managed_by: Option<ManagingAutomation> }
    pub struct AgentNode {
        session_id: String, parent_id: Option<String>, depth: u32, name: String,
        role: AgentRole, activity: AgentActivity, status_label: String,
        status_detail: Option<String>, is_settled: bool, preview: Option<String>,
        routed_model: Option<String>, child_count: u32, ?is_side_chat: bool,
        #[uniffi(default = None)] harness: Option<String>,
    }
    pub struct AgentTree { root_id: String, nodes: Vec<AgentNode> }
    pub struct AgentCostTag { id: String, label: String }
    [Clone, PartialEq]
    pub struct HeldAttachments { id: u64, items: Vec<DraftAttachment> }
    [Clone, Default, PartialEq, Eq]
    pub struct NativeSubmissionModes { can_queue: bool, can_steer: bool }
    [Clone, PartialEq, Eq]
    pub struct ExternalAttachment { filename: String, media_type: Option<String>, data: Vec<u8> }
    [Clone, PartialEq, Eq]
    pub struct ShellInput { refusal: Option<String> }
}

ffi_enums! {
    [Clone, PartialEq, Eq, Hash]
    pub enum SessionChange {
        Title { title: String },
        Pinned { pinned: bool },
        Archived { archived: bool, delete_worktree: bool },
        Project { project_id: Option<String> },
        Muted { muted: bool },
    }
    pub enum SessionListChange {
        Reset { sessions: Vec<SessionSummary> },
        Upsert { sessions: Vec<SessionSummary> },
        Remove { ids: Vec<String> },
    }
    pub enum SandboxMoveOutcome { Started, Unconfirmed { error: CoreError } }
}

#[uniffi::export(with_foreign)]
pub trait CanvasPageListener: Send + Sync {
    fn on_page(&self, sessions: Vec<SessionSummary>);
}

#[derive(Debug, Default, uniffi::Object)]
pub struct SessionIndex {
    index: Mutex<CoreIndex>,
}

export_impl!(SessionIndex {
    new fn new() -> Arc<Self> => Arc::new(Self::default());
    fn reset(sessions: Vec<SessionSummary>, unread_ids: Vec<String>) -> SessionIndexChange => |this|
        lock(&this.index).reset(core_summaries(&sessions), unread_ids.into_iter().collect());
    fn update(upserted: Vec<SessionSummary>, removed: Vec<String>) -> SessionIndexChange => |this|
        lock(&this.index).update(core_summaries(&upserted), &removed);
    fn set_unread(unread_ids: Vec<String>) -> SessionIndexChange => |this|
        lock(&this.index).set_unread(unread_ids.into_iter().collect());
    fn set_query(text: String, filter: SessionFilter) -> SessionIndexChange => |this|
        lock(&this.index).set_query(&text, filter);
});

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
    pre(s): {
        reported_unseen: omnigent_core::read_state::reported_unseen(s),
        can_rename: s.can_rename(),
        is_nested_member: s.is_nested_member(),
        can_pin: s.can_pin() && !s.is_nested_member(),
        can_archive: s.can_archive(),
        can_stop: s.is_stoppable(),
    },
    set(s): {
        pending_mirrors: s.pending_mirrors.into_iter()
            .map(|(session_id, count)| MirroredRequestCount { session_id, count })
            .collect(),
    },
});
struct_from!(&SessionSummary => CoreSummary {
    same: [
        status, pending_requests, background_work_running, is_read_only, updated_at, is_pinned,
        is_muted, is_archived, permission_level, terminal_first, created_at, comments_count,
        pull_requests_synced, is_automation_run, archived_at,
    ],
    clone: [
        blocked_on, workspace, agent_name, pin_stamp, failure_message, owner, project_id,
        project_label, created_by_session_id, client_create_token, automation_source_id,
        family, pull_request,
    ],
    set(s): {
        goal_observation: s.goal_observation.as_ref().map(Into::into),
        pending_mirrors: s.pending_mirrors.iter().map(|o| (o.session_id.clone(), o.count)).collect(),
        configuration: s.configuration.clone().map(Into::into),
    },
    rest: Self::new(s.id.clone(), s.title.clone(), s.preview.clone()),
});
struct_from!(omnigent_core::session_search::SessionSearchPage => SessionSearchPage {
    same: [next_cursor], vec_into: [sessions],
});
struct_from!(share_core::SessionGrant => SessionGrant {
    same: [user_id, level], pre(g): { is_owner: g.is_owner() },
});
struct_from!(share_core::SessionPermissions => SessionPermissions {
    same: [managed_by], vec_into: [grants],
});
struct_from!(tree_core::AgentNode => AgentNode {
    same: [
        session_id, parent_id, depth, name, role, preview, routed_model, child_count,
        is_side_chat, harness,
    ],
    pre(n): { is_settled: n.status.activity.is_settled() },
    set(n): {
        activity: n.status.activity, status_label: n.status.label, status_detail: n.status.detail,
    },
});
struct_from!(tree_core::AgentTree => AgentTree { same: [root_id], vec_into: [nodes] });

fn core_summaries(sessions: &[SessionSummary]) -> Vec<CoreSummary> {
    sessions.iter().map(Into::into).collect()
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
        core_summaries(sessions),
        projects,
        saved.into_iter().collect(),
    )
}

export_fns! {
    fn filter_sessions(sessions: Vec<SessionSummary>, text: String, filter: SessionFilter) -> Vec<SessionSummary> => {
        let matched = session_query::matching(&core_summaries(&sessions), &text, filter);
        let mut by_id: HashMap<_, _> = sessions.into_iter().map(|s| (s.id.clone(), s)).collect();
        matched.into_iter().filter_map(|s| by_id.remove(&s.id)).collect()
    };
    fn project_members(projects: Vec<ProjectSummary>, sessions: Vec<SessionSummary>, viewer_id: Option<String>) -> Vec<Vec<String>> =>
        projects::project_members(&projects, &core_summaries(&sessions), viewer_id.as_deref());
    fn session_is_owned_by(session: SessionSummary, viewer_id: Option<String>) -> bool
        => CoreSummary::from(&session).is_owned_by(viewer_id.as_deref());
    fn session_shows_pinned(session: SessionSummary, representative: Option<SessionSummary>) -> bool
        => families::shows_pinned(&CoreSummary::from(&session), representative.as_ref().map(CoreSummary::from).as_ref());
    fn sessions_can_move_together(sessions: Vec<SessionSummary>) -> bool
        => families::can_move_together(&core_summaries(&sessions));
    fn session_attention(session: SessionSummary, is_unread: bool) -> SessionAttention
        => SessionAttention::of(&CoreSummary::from(&session), is_unread);
    fn attention_totals(sessions: Vec<SessionSummary>, unread_ids: Vec<String>) -> AttentionTotals => {
        let unread: HashSet<_> = unread_ids.into_iter().collect();
        AttentionTotals::of(&core_summaries(&sessions), |id| unread.contains(id))
    };
    fn host_environments(hosts: Vec<CreationHost>, server_url: String, this_machine_host_id: Option<String>) -> Vec<HostEnvironment> => {
        let hosts: Vec<core_creation::CreationHost> = map_vec(hosts);
        let this = environment::this_machine_host_id(
            this_machine_host_id.as_deref(), environment::server_is_local(&server_url), &hosts,
        );
        hosts.iter().map(|h| HostEnvironment {
            host_id: h.host_id.clone(),
            environment: environment::session_environment(Some(&h.host_id), &hosts, this),
        }).collect()
    };
    fn project_sandbox_host_choice() -> String => core_settings::SANDBOX_HOST_CHOICE.to_owned();
    fn project_board(
        project: ProjectSummary, sessions: Vec<SessionSummary>, unread_ids: Vec<String>,
        draft_ids: Vec<String>, viewer_id: Option<String>, query: String,
    ) -> Vec<BoardColumn> => {
        let (unread, drafts): (HashSet<_>, HashSet<_>) = (unread_ids.into_iter().collect(), draft_ids.into_iter().collect());
        let summaries = core_summaries(&sessions);
        let rows = board_core::board_sessions(&project, &summaries, viewer_id.as_deref());
        let columns = board_core::board_columns(&rows, |s| board_core::lane_of(s, unread.contains(&s.id), drafts.contains(&s.id)));
        let by_id: HashMap<&str, &CoreSummary> = rows.iter().map(|s| (s.id.as_str(), *s)).collect();
        board_core::filter_columns(columns, &query, |id| by_id.get(id).map(|r| (*r).clone()))
    };
    fn board_lane_title(lane: BoardLane) -> String => lane.title().to_owned();
    fn board_read_marks(card: BoardCard, action: BoardDropAction, unread_ids: Vec<String>) -> Vec<String> => {
        let unread: HashSet<_> = unread_ids.into_iter().collect();
        board_core::read_marks(&card, action, |id| unread.contains(id))
    };
    fn board_arrivals(sessions: Vec<SessionSummary>, known_ids: Vec<String>, now: i64) -> Vec<String> => {
        let known: BTreeSet<_> = known_ids.into_iter().collect();
        board_core::arrivals(&core_summaries(&sessions), &known, now)
    };
    fn public_grantee() -> String => share_core::PUBLIC_GRANTEE.to_owned();
    fn reply_draft_message(draft: ReplyDraft) -> String => draft.message();
    fn reply_draft_quoting(draft: ReplyDraft, selection: String) -> ReplyDraft => draft.quoting(&selection);
    fn reply_draft_removing(draft: ReplyDraft, index: u32) -> ReplyDraft
        => draft.removing(usize::try_from(index).unwrap_or(usize::MAX));
}

export_fns! {
    fn composer_shell_input(
        text: String, harness: Option<String>, permission_level: Option<i64>,
        mentions: bool, quotes: bool, review_comments: bool,
    ) -> Option<ShellInput> => {
        let ctx = omnigent_core::shell_input::ShellSendContext { mentions, quotes, review_comments };
        omnigent_core::shell_input::shell_input(&text, harness.as_deref(), permission_level, ctx)
            .map(|i| ShellInput { refusal: i.refusal.map(str::to_owned) })
    };
    fn offers_smart_routing(configuration: SessionConfiguration, options: SlashOptions) -> bool
        => slash_core::offers_smart_routing(&configuration.into(), &options);
    fn slash_commands(configuration: SessionConfiguration, skills: Vec<Skill>, options: SlashOptions) -> Vec<SlashCommand>
        => slash_core::slash_commands(&configuration.into(), &skills, &options);
    fn skill_commands(harness: Option<String>, skills: Vec<Skill>) -> Vec<SlashCommand>
        => slash_core::skill_commands(harness.as_deref(), &skills);
    fn slash_action(
        text: String, has_attachments: bool, configuration: SessionConfiguration,
        skills: Vec<Skill>, options: SlashOptions,
    ) -> Option<SlashAction>
        => slash_core::slash_action(&text, has_attachments, &configuration.into(), &skills, &options);
    fn context_report(configuration: Option<SessionConfiguration>, tokens_used: Option<u64>, context_window: Option<u64>, items: u64) -> String => {
        let cfg = configuration.map(Into::into);
        slash_core::context_report(cfg.as_ref(), slash_core::ContextUsage { tokens_used, context_window, items })
    };
    fn mention_preamble(harness: Option<String>, paths: Vec<String>) -> String
        => omnigent_core::mentions::mention_preamble(harness.as_deref(), &paths);
    fn main_canvas_id() -> String => canvas_core::MAIN_CANVAS_ID.to_owned();
    fn canvas_id_for(session: SessionSummary, projects: Vec<ProjectSummary>, viewer_id: Option<String>) -> String
        => canvas_core::canvas_id_for(&(&session).into(), &projects, viewer_id.as_deref());
    fn is_canvas_session(session: SessionSummary, viewer_id: Option<String>) -> bool
        => canvas_core::is_canvas_session(&(&session).into(), viewer_id.as_deref());
    #[allow(clippy::implicit_hasher, reason = "UniFFI maps records to HashMap with the default hasher")]
    fn canvas_positions(
        sessions: Vec<SessionSummary>, projects: Vec<ProjectSummary>,
        saved: HashMap<String, CanvasPosition>, viewer_id: Option<String>,
    ) -> HashMap<String, CanvasPosition> => {
        let (s, p, m) = core_canvas_inputs(&sessions, projects, saved);
        canvas_core::merge_canvas_positions(&s, &p, &m, viewer_id.as_deref()).into_iter().collect()
    };
    #[allow(clippy::implicit_hasher, reason = "UniFFI maps records to HashMap with the default hasher")]
    fn reset_canvas_positions(
        sessions: Vec<SessionSummary>, projects: Vec<ProjectSummary>,
        saved: HashMap<String, CanvasPosition>, viewer_id: Option<String>, canvas_id: String,
    ) -> HashMap<String, CanvasPosition> => {
        let (s, p, m) = core_canvas_inputs(&sessions, projects, saved);
        canvas_core::reset_canvas_positions(&s, &p, &m, viewer_id.as_deref(), &canvas_id).into_iter().collect()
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
    async fn edit_session(session_id: String, change: SessionChange) -> SessionSummary
        => publish into |this, s| s.edit_session(&session_id, this.core_change(change));
    fwd stop_session(session_id: String = r) -> ();
    fwd delete_session(session_id: String = r) -> () => publish;
    fwd delete_session_with_branch(session_id: String = r, delete_branch: bool) -> () => publish;
    fwd leave_session(session_id: String = r) -> () => publish;
    fwd projects() -> Vec<ProjectSummary>;
    fwd create_project(name: String = r) -> ProjectSummary;
    fwd rename_project(project: ProjectSummary = r, name: String = r) -> ProjectSummary => publish;
    fwd delete_project(project: ProjectSummary = r) -> () => publish;
    fwd project_working_sessions(project: ProjectSummary = r) -> u32;
    async fn search_sessions(query: String, in_messages: bool, limit: u32) -> Vec<SessionSummary>
        => vec |s| s.search_sessions(&query, if in_messages { SearchScope::Content } else { SearchScope::Title }, limit);
    fwd recent_palette_sessions(limit: u32) -> Vec<SessionSummary> => vec;
    async fn search_session_titles(query: String, after: Option<String>, limit: u32) -> SessionSearchPage
        => into |s| s.search_session_page(&query, SearchScope::Title, false, after.as_deref(), limit);
    fwd project_settings(project: ProjectSummary = r) -> ProjectSettings;
    fwd save_project_settings(project: ProjectSummary = r, settings: ProjectSettings = r, always_use_worktree: bool) -> ProjectSummary;
    fwd set_project_icon(project: ProjectSummary = r, icon: Option<String> = d) -> ProjectSummary;
    fwd project_sort_mode() -> ProjectSortMode;
    fwd sort_projects_alphabetically() -> ();
    async fn move_pin(session_id: String, target_id: String) -> ()
        => publish |this, s| s.move_pin(&session_id, &target_id, this.unix_ms());
    fwd move_to_nest(session_id: String = r, destination_id: Option<String> = d) -> () => publish unit;
    async fn set_pin_order(session_ids: Vec<String>) -> ()
        => publish |this, s| s.set_pin_order(&session_ids, this.unix_ms());
    fwd save_project_order(projects: Vec<ProjectSummary> = r) -> Vec<ProjectSummary> => publish;
    fwd hosts() -> Vec<CreationHost> => vec;
    fwd create_repository_project(request: RepositoryProjectRequest = r) -> ProjectSummary => publish;
    fwd create_project_folder(host_id: String = r, name: String = r) -> String;
    fwd create_folder_project(request: FolderProjectRequest = r) -> ProjectSummary => publish;
}

session_methods! {
    fwd workspace_sharing(session_id: String = r) -> WorkspaceSharing;
    fwd set_workspace_sharing(session_id: String = r, enabled: bool) -> WorkspaceSharing;
    fwd session_permissions(session_id: String = r) -> SessionPermissions => into;
    fwd grant_session_access(session_id: String = r, user_id: String = r, level: u8) -> SessionGrant => into;
    fwd revoke_session_access(session_id: String = r, user_id: String = r) -> ();
    fwd switch_session_host(session_id: String = r, host_id: String = r, workspace: String = r) -> RunnerLaunch => into;
    async fn resume_session_on_host(session_id: String, host_id: String, workspace: String, git: Option<CreationGit>) -> String => |s| async move {
        let git = git.map(|mut g| { g.base_branch = g.base_branch.filter(|b| !b.trim().is_empty()); g });
        s.resume_session_on_host(&session_id, &host_id, &workspace, git.as_ref()).await
    };
    fwd session_sign_in_link(session_id: String = r) -> SessionSignInLink;
    fwd agent_tree(session_id: String = r) -> AgentTree => into;
    fn restore_held_attachments(session_id: String, hold: u64) -> Result<()> => |s| s.restore_held_attachments(&session_id, HoldId::new(hold));
    fn discard_held_attachments(session_id: String, hold: u64) -> Result<()> => |s| s.discard_held_attachments(&session_id, HoldId::new(hold));
    fn confirm_received_send(session_id: String) -> bool => |s| s.confirm_received_send(&session_id);
    fwd harness_queue(session_id: String = r) -> Option<HarnessQueue>;
    fwd start_harness_queue(session_id: String = r, action: String = r) -> ();
    async fn submit_native_message(
        session_id: String, text: String, hold: Option<u64>,
        harness: Option<String>, paths: Vec<String>, queue_after_turn: bool,
    ) -> MessageSent => publish into |_this, s| s.submit_native_message(
        &session_id, &text, hold.map(HoldId::new), harness.as_deref(), &paths, queue_after_turn,
    );
    fwd session_skills(session_id: String = r) -> SkillCatalog;
    fwd host_skills(host_id: String = r, harness: String = r, path: String = r, agent_id: Option<String> = d) -> SkillCatalog;
    fwd slash_options() -> SlashOptions;
    async fn set_smart_routing(session_id: String, enabled: bool) -> SessionSummary
        => into |s| s.set_smart_routing(enabled, &session_id);
    fwd clear_context(session_id: String = r) -> Option<String>;
    fwd rewind_prompts(session_id: String = r, after: Option<String> = d) -> RewindPrompts;
    fwd rewind_session(session_id: String = r, item_id: String = r) -> Rewound;
    fwd restore_rewound_prompt(rewound: Rewound = r) -> RestoredPrompt;
    fn set_background_session_titles(enabled: bool) -> () => |s| s.set_background_session_titles(enabled);
    async fn run_skill(session_id: String, text: String, name: String, arguments: String) -> MessageSent
        => publish into |_this, s| s.send_command(&session_id, &text, SendPayload::Skill { name, arguments });
    async fn compact(session_id: String, text: String) -> MessageSent
        => publish into |_this, s| s.send_command(&session_id, &text, SendPayload::Compact);
    async fn canvas_sessions_with_progress(viewer_id: Option<String>, listener: Arc<dyn CanvasPageListener>) -> Vec<SessionSummary>
        => vec |s| s.canvas_sessions_with_progress(viewer_id.as_deref(), move |rows| listener.on_page(map_vec(rows.to_vec())));
    fwd canvas_sessions(viewer_id: Option<String> = d) -> Vec<SessionSummary> => vec;
}

session_methods! {
    async fn edit_sessions(edits: Vec<SessionEdit>) -> plain Vec<SessionEditFailure> => raw |this| {
        let (ids, edits): (Vec<_>, Vec<_>) = edits
            .into_iter()
            .map(|e| { let c = this.core_change(e.change); (e.session_id.clone(), (e.session_id, c)) })
            .unzip();
        let results = this.sessions().edit_sessions(edits).await;
        this.events_published().await;
        ids.into_iter().zip(results)
            .filter_map(|(session_id, r)| r.err().map(|e| SessionEditFailure { session_id, error: e.into() }))
            .collect()
    };
    async fn set_project_muted(project: ProjectSummary, muted: bool) -> ProjectSummary => raw |this| {
        let project = this.sessions().set_project_muted(&project, muted).await?;
        this.post(Msg::List(crate::list_driver::ListMsg::RefreshProjects));
        Ok(project)
    };
    async fn board_reply_preview(session_id: String) -> Option<String> => raw |this| Ok(
        this.sessions().last_reply(&session_id).await?
            .map(|t| board_core::leading_sentences(&t, board_core::REPLY_PREVIEW_SENTENCES))
            .filter(|p| !p.is_empty()),
    );
    async fn sandbox_move_options() -> Vec<SandboxProviderOption> => raw |this| Ok(
        this.sessions().sandbox_move_options().await?.into_iter().map(|provider| SandboxProviderOption {
            label: omnigent_core::sandbox::sandbox_option_label(Some(&provider)),
            max_repos: 1,
            provider: Some(provider),
        }).collect(),
    );
    async fn move_session_to_sandbox(
        session_id: String, provider: Option<String>, repository: String, branch: String,
    ) -> SandboxMoveOutcome => raw |this| {
        let target = switch_core::SandboxMoveTarget {
            provider, repository, branch, host_id: Some(this.random_host_id()?),
        };
        Ok(match this.sessions().move_session_to_sandbox(&session_id, &target).await? {
            switch_core::SandboxMove::Started => SandboxMoveOutcome::Started,
            switch_core::SandboxMove::Unconfirmed(e) => SandboxMoveOutcome::Unconfirmed { error: e.into() },
        })
    };
    async fn agent_cost_tags(session_id: String) -> Option<Vec<AgentCostTag>> => raw |this| Ok(
        this.sessions().agent_costs(&session_id).await?.map(|costs| {
            costs.into_iter().filter_map(|c| c.label().map(|label| AgentCostTag { id: c.id, label })).collect()
        }),
    );
    async fn send_external_message(session_id: String, text: String, files: Vec<ExternalAttachment>) -> () => raw |this| {
        let policy = this.sessions().attachment_policy();
        let files = files.into_iter()
            .map(|f| UploadFile::under(&f.filename, f.media_type.as_deref(), f.data, &policy))
            .collect::<Result<Vec<_>, _>>()?;
        let boundary = this.inner.upload_boundary(0)?;
        this.sessions().send_external_message(&session_id, &text, &files, &boundary).await.map(|_| ()).map_err(CoreError::from)
    };
    fn hold_attachments(session_id: String) -> Result<Option<HeldAttachments>> => raw |this| Ok(
        this.sessions().hold_attachments(&session_id)?
            .map(|(id, items)| HeldAttachments { id: id.get(), items: items.iter().map(Into::into).collect() }),
    );
    async fn native_submission_modes(session_id: String) -> NativeSubmissionModes => raw |this| {
        let (can_queue, can_steer) = this.sessions().native_submission_modes(&session_id).await?;
        Ok(NativeSubmissionModes { can_queue, can_steer })
    };
    async fn send_queued_message(
        session_id: String, text: String, hold: Option<u64>, harness: Option<String>, paths: Vec<String>,
    ) -> MessageSent => raw |this| {
        let sent = this.sessions().send_queued_message(
            &session_id, &text, hold.map(HoldId::new), harness.as_deref(), &paths,
        ).await;
        this.finish_send(sent).await
    };
}
