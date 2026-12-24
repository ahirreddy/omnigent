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
use crate::errors::CoreError;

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

#[uniffi::export]
impl ClientCore {
    /// The skills `session_id`'s host offers it.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors (HTTP 409 while the host is not ready, 503 while
    /// it is offline) and `MalformedResponse`.
    pub async fn session_skills(&self, session_id: String) -> Result<SkillCatalog, CoreError> {
        self.sessions()
            .session_skills(&session_id)
            .await
            .map_err(CoreError::from)
    }

    /// The skills `harness` would see in `path` on `host_id`, before a session exists (the
    /// new-session composer's `/` menu).
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, the read errors (503 while the host is
    /// offline) and `MalformedResponse`.
    pub async fn host_skills(
        &self,
        host_id: String,
        harness: String,
        path: String,
        agent_id: Option<String>,
    ) -> Result<SkillCatalog, CoreError> {
        self.sessions()
            .host_skills(&host_id, &harness, &path, agent_id.as_deref())
            .await
            .map_err(CoreError::from)
    }

    /// Which server-backed commands the composer may offer.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the read errors and `MalformedResponse`.
    pub async fn slash_options(&self) -> Result<SlashOptions, CoreError> {
        self.sessions()
            .slash_options()
            .await
            .map_err(CoreError::from)
    }

    /// Turns Smart Routing on or off for `session_id`; the router then picks the model and
    /// effort each turn.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `Busy`, the configuration guards, `DeliveryUncertain` when the
    /// acknowledgement does not show the mode, and the read and write errors.
    pub async fn set_smart_routing(
        &self,
        session_id: String,
        enabled: bool,
    ) -> Result<crate::sessions::SessionSummary, CoreError> {
        self.sessions()
            .set_smart_routing(enabled, &session_id)
            .await
            .map(Into::into)
            .map_err(CoreError::from)
    }

    /// Runs `/clear`. Returns the new session a claude-sdk clear continues in, for the view to
    /// open; a native clear returns `None` and its terminal's successor arrives on the stream.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `ReadOnly` and the read and write errors.
    pub async fn clear_context(&self, session_id: String) -> Result<Option<String>, CoreError> {
        self.sessions()
            .clear_context(&session_id)
            .await
            .map_err(CoreError::from)
    }

    /// `session_id`'s prompts for the `/rewind` picker, newest first, from `after` (an earlier
    /// batch's `older_cursor`) or the newest.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, `InvalidPagination`, `SessionNotFound`, the
    /// read errors and `MalformedResponse`.
    pub async fn rewind_prompts(
        &self,
        session_id: String,
        after: Option<String>,
    ) -> Result<RewindPrompts, CoreError> {
        self.sessions()
            .rewind_prompts(&session_id, after.as_deref())
            .await
            .map_err(CoreError::from)
    }

    /// Continues `session_id` from just before its prompt `item_id` in a new session, which
    /// the caller opens with the prompt in its composer.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: `InvalidIdentifier`, `ReadOnly`, `SessionNotFound`, the write
    /// errors (`Rejected` while a turn runs), and `DeliveryUncertain` for an unreadable answer.
    pub async fn rewind_session(
        &self,
        session_id: String,
        item_id: String,
    ) -> Result<Rewound, CoreError> {
        self.sessions()
            .rewind_session(&session_id, &item_id)
            .await
            .map_err(CoreError::from)
    }

    /// Puts `rewound`'s prompt back in its new session's composer: the text, then each
    /// attachment that can be read back, staged to upload on send. A draft already there wins.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`] when not connected; files that cannot be restored are listed in
    /// the result instead.
    pub async fn restore_rewound_prompt(
        &self,
        rewound: Rewound,
    ) -> Result<RestoredPrompt, CoreError> {
        self.sessions()
            .restore_rewound_prompt(&rewound)
            .await
            .map_err(CoreError::from)
    }

    /// Turns the server's automatic session titles on or off for this device's requests.
    pub fn set_background_session_titles(&self, enabled: bool) {
        self.sessions().set_background_session_titles(enabled);
    }

    /// Runs the skill the composer `text` invokes, through the same gate as `send_message`.
    ///
    /// # Errors
    ///
    /// As `send_message`; staged attachments are refused.
    pub async fn run_skill(
        &self,
        session_id: String,
        text: String,
        name: String,
        arguments: String,
    ) -> Result<MessageSent, CoreError> {
        self.send_command(session_id, text, SendPayload::Skill { name, arguments })
            .await
    }

    /// Compacts the context with the harness's compact control; `text` is the typed command.
    ///
    /// # Errors
    ///
    /// As `send_message`; staged attachments are refused.
    pub async fn compact(
        &self,
        session_id: String,
        text: String,
    ) -> Result<MessageSent, CoreError> {
        self.send_command(session_id, text, SendPayload::Compact)
            .await
    }
}

impl ClientCore {
    async fn send_command(
        &self,
        session_id: String,
        text: String,
        payload: SendPayload,
    ) -> Result<MessageSent, CoreError> {
        let sent = self
            .sessions()
            .send_command(&session_id, &text, payload)
            .await;
        // A refused send's working state is gone by the time it answers.
        self.events_published().await;
        let sent = sent.map_err(CoreError::from)?;
        Ok(MessageSent {
            queued: sent.submission.queued,
            item_id: sent.submission.item_id,
            pending_id: sent.submission.pending_id,
            draft: sent.draft,
        })
    }
}
