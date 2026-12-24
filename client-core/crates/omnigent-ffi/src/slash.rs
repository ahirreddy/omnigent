//! The composer's slash commands: the session's skills, the `/` menu, and what sending a
//! command does. The rules are `omnigent_core::slash`'s.

use omnigent_core::events::SendPayload;
pub use omnigent_core::mentions::RecalledMessage;
pub use omnigent_core::rewind::{
    RestoredPrompt, RewindAttachment, RewindPrompt, RewindPrompts, Rewound, UnrestoredAttachment,
};
use omnigent_core::slash as core;
pub use omnigent_core::slash::{Skill, SkillCatalog, SlashAction, SlashCommand, SlashOptions};

use crate::client::{ClientCore, MessageSent};
use crate::configuration::SessionConfiguration;
use crate::macros::session_methods;

/// A draft the session would run as a shell command (a leading `!` in Claude Code and Codex
/// native sessions).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ShellInput {
    /// Why sending it is refused, shown as the composer's hint; `None` when it can go out.
    pub refusal: Option<String>,
}

/// Whether `text` is a shell command in a session of `harness`, sent by a viewer at
/// `permission_level` (`None` when unknown) with mentions, reply quotes or review comments, and
/// why such a send is refused.
#[must_use]
#[uniffi::export]
pub fn composer_shell_input(
    text: String,
    harness: Option<String>,
    permission_level: Option<i64>,
    mentions: bool,
    quotes: bool,
    review_comments: bool,
) -> Option<ShellInput> {
    let context = omnigent_core::shell_input::ShellSendContext {
        mentions,
        quotes,
        review_comments,
    };
    omnigent_core::shell_input::shell_input(&text, harness.as_deref(), permission_level, context)
        .map(|input| ShellInput {
            refusal: input.refusal.map(str::to_owned),
        })
}

/// Whether the model picker offers Smart Routing for the session.
#[must_use]
#[uniffi::export]
pub fn offers_smart_routing(configuration: SessionConfiguration, options: SlashOptions) -> bool {
    core::offers_smart_routing(&configuration.into(), &options)
}

/// The `/` menu for a session: its built-ins first, then its skills.
#[must_use]
#[uniffi::export]
pub fn slash_commands(
    configuration: SessionConfiguration,
    skills: Vec<Skill>,
    options: SlashOptions,
) -> Vec<SlashCommand> {
    core::slash_commands(&configuration.into(), &skills, &options)
}

/// `skills` as `/` menu rows for `harness` (`$` for Codex), for a composer with no session yet.
#[must_use]
#[uniffi::export]
pub fn skill_commands(harness: Option<String>, skills: Vec<Skill>) -> Vec<SlashCommand> {
    core::skill_commands(harness.as_deref(), &skills)
}

/// What sending `text` does; `None` sends it as an ordinary message.
#[must_use]
#[uniffi::export]
pub fn slash_action(
    text: String,
    has_attachments: bool,
    configuration: SessionConfiguration,
    skills: Vec<Skill>,
    options: SlashOptions,
) -> Option<SlashAction> {
    core::slash_action(
        &text,
        has_attachments,
        &configuration.into(),
        &skills,
        &options,
    )
}

/// The `/context` text: the model, tokens used against the window, and the item count.
#[must_use]
#[uniffi::export]
pub fn context_report(
    configuration: Option<SessionConfiguration>,
    tokens_used: Option<u64>,
    context_window: Option<u64>,
    items: u64,
) -> String {
    let configuration = configuration.map(Into::into);
    core::context_report(
        configuration.as_ref(),
        core::ContextUsage {
            tokens_used,
            context_window,
            items,
        },
    )
}

/// The marker lines `@`-tagged workspace `paths` put ahead of a message, worded for `harness`.
#[must_use]
#[uniffi::export]
pub fn mention_preamble(harness: Option<String>, paths: Vec<String>) -> String {
    omnigent_core::mentions::mention_preamble(harness.as_deref(), &paths)
}

/// The `/mcp` text for the agent's MCP servers; `None` while they are unknown.
#[must_use]
#[uniffi::export]
pub fn mcp_report(servers: Option<Vec<String>>) -> String {
    core::mcp_report(servers.as_deref())
}

session_methods! {
    /// The skills `session_id`'s host offers it.
    async fn session_skills(session_id: String) -> SkillCatalog
        => |s| s.session_skills(&session_id);
    /// The skills `harness` would see in `path` on `host_id`, before a session exists.
    async fn host_skills(
        host_id: String,
        harness: String,
        path: String,
        agent_id: Option<String>,
    ) -> SkillCatalog
        => |s| s.host_skills(&host_id, &harness, &path, agent_id.as_deref());
    /// Which server-backed commands the composer may offer.
    async fn slash_options() -> SlashOptions
        => |s| s.slash_options();
    /// Turns Smart Routing on or off for `session_id`.
    async fn set_smart_routing(
        session_id: String,
        enabled: bool,
    ) -> crate::sessions::SessionSummary
        => into |s| s.set_smart_routing(enabled, &session_id);
    /// Runs `/clear`. Returns the new session a claude-sdk clear continues in.
    async fn clear_context(session_id: String) -> Option<String>
        => |s| s.clear_context(&session_id);
    /// `session_id`'s prompts for the `/rewind` picker, newest first.
    async fn rewind_prompts(session_id: String, after: Option<String>) -> RewindPrompts
        => |s| s.rewind_prompts(&session_id, after.as_deref());
    /// Continues `session_id` from just before its prompt `item_id` in a new session.
    async fn rewind_session(session_id: String, item_id: String) -> Rewound
        => |s| s.rewind_session(&session_id, &item_id);
    /// Puts `rewound`'s prompt back in its new session's composer.
    async fn restore_rewound_prompt(rewound: Rewound) -> RestoredPrompt
        => |s| s.restore_rewound_prompt(&rewound);
    /// Turns the server's automatic session titles on or off for this device's requests.
    fn set_background_session_titles(enabled: bool) -> ()
        => |s| s.set_background_session_titles(enabled);
    /// Runs the skill the composer `text` invokes, through the same gate as `send_message`.
    async fn run_skill(
        session_id: String,
        text: String,
        name: String,
        arguments: String,
    ) -> MessageSent
        => publish into |_this, s| s.send_command(&session_id, &text, SendPayload::Skill { name, arguments });
    /// Compacts the context with the harness's compact control; `text` is the typed command.
    async fn compact(session_id: String, text: String) -> MessageSent
        => publish into |_this, s| s.send_command(&session_id, &text, SendPayload::Compact);
}
