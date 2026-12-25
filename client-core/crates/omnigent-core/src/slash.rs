//! The composer's slash commands: the built-ins a session offers, its discovered skills, and what sending a `/command` does (the web composer's `buildSlashCommandMap` and submit routing).

use serde_json::Value;

use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, req_str};
use crate::config::approval::approval_mode_menu;
use crate::config::session::{SessionConfiguration, canonical_harness};
use crate::macros::{pub_enums, pub_structs};

pub_structs! {
    /// A skill discovered on the session's host (`GET /v1/skills`).
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct Skill {
        pub name: String => "The invocation name, for example `triage-issues`.",
        pub description: String => "One line from the skill's frontmatter.",
        pub display_name: Option<String> => "A human-facing label, when the skill has one.",
    }
    /// A session's skills, and the sources the host could not read.
    #[derive(Debug, Clone, PartialEq, Eq, Default)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct SkillCatalog {
        pub skills: Vec<Skill> => "User-invocable skills.",
        pub warnings: Vec<String> => "Non-empty means `skills` is incomplete.",
    }
}

impl SkillCatalog {
    /// Decodes a `GET /v1/skills` response.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_value(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "skills response")?;
        let skills = opt_array(object, "skills")?
            .ok_or("`skills` is missing")?
            .iter()
            .map(|skill| {
                let skill = as_object(skill, "skill")?;
                Ok(Skill {
                    name: req_str(skill, "name")?,
                    description: opt_str(skill, "description")?.unwrap_or_default(),
                    display_name: opt_str(skill, "display_name")?,
                })
            })
            .collect::<Result<Vec<_>, String>>()?;
        let mut warnings: Vec<String> = Vec::new();
        for warning in opt_array(object, "warnings")?.into_iter().flatten() {
            if let Some(text) = warning.as_str()
                && !warnings.iter().any(|seen| seen == text)
            {
                warnings.push(text.to_owned());
            }
        }
        Ok(Self { skills, warnings })
    }
}

pub_structs! {
    /// What the server offers beyond the session's configuration.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    #[allow(clippy::struct_excessive_bools, reason = "independent server capability flags, mirrored one to one from /v1/info")]
    pub struct SlashOptions {
        pub server_clears: bool => "The server takes the `clear` control (`/v1/info.session_event_types` lists `clear`).",
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub smart_routing: bool => "`smart_routing_enabled`: sessions may turn Smart Routing (cost routing) on.",
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub routes_native_panes: bool => "A router can answer for a native Claude Code or Codex pane (`smart_routing_sources` reports the external or the built-in router; older servers imply both).",
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub claude_sdk_clears: bool => "`session_claude_sdk_clear`: a claude-sdk `/clear` continues in a new, empty session.",
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub rewinds: bool => "`session_rewind`: Claude sessions rewind to an earlier prompt (`POST .../rewind`).",
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub goal: bool => "The session has a Goal control (`goal_control`).",
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub workflows: bool => "The `workflows` feature: the workflow skills have their tools and routes.",
    }
}

impl SlashOptions {
    /// Decodes the command fields of a `/v1/info` body; missing fields mean unsupported.
    /// # Errors
    /// A description of the first field with the wrong shape.
    pub fn from_info(value: &Value) -> Result<Self, String> {
        let object = as_object(value, "/v1/info")?;
        let server_clears = opt_array(object, "session_event_types")?
            .is_some_and(|kinds| kinds.iter().any(|kind| kind.as_str() == Some("clear")));
        let smart_routing = opt_bool(object, "smart_routing_enabled")?.unwrap_or(false);
        let routes_native_panes =
            opt_object(object, "smart_routing_sources")?.map_or(smart_routing, |sources| {
                ["external", "oss"]
                    .iter()
                    .any(|source| sources.get(*source).and_then(Value::as_bool) == Some(true))
            });
        Ok(Self {
            server_clears,
            smart_routing,
            routes_native_panes,
            claude_sdk_clears: opt_bool(object, "session_claude_sdk_clear")?.unwrap_or(false),
            rewinds: opt_bool(object, "session_rewind")?.unwrap_or(false),
            goal: false,
            workflows: opt_object(object, "features")?
                .and_then(|features| features.get("workflows"))
                .and_then(Value::as_bool)
                .unwrap_or(false),
        })
    }
}

const WORKFLOW_SKILLS: [&str; 2] = ["workflow", "save-workflow"];

/// Whether `name` is a workflow skill, which the menus leave out while workflows are off (the web's `filterWorkflowSkills`).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn is_workflow_skill(name: &str) -> bool {
    WORKFLOW_SKILLS.contains(&name)
}

pub(crate) const ROUTED_NATIVE_HARNESSES: [&str; 2] = ["claude-native", "codex-native"];

/// Whether the model picker offers Smart Routing for the session (the web's `isCostRoutingEligible`).
#[must_use]
pub fn offers_smart_routing(configuration: &SessionConfiguration, options: &SlashOptions) -> bool {
    if !options.smart_routing || configuration.agent_id.is_none() {
        return false;
    }
    if configuration.parent_id.is_some() {
        return false;
    }
    let harness = canonical_harness(configuration.harness.as_deref());
    if !harness.ends_with("-native") {
        return true;
    }
    ROUTED_NATIVE_HARNESSES.contains(&harness.as_str()) && options.routes_native_panes
}

pub_structs! {
    /// One entry of the `/` menu.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
    pub struct SlashCommand {
        pub name: String => "The name without its prefix.",
        pub prefix: String => "The prefix typed before it: `/`, or `$` for Codex skills.",
        pub description: String => "One line.",
        pub is_skill: bool => "A skill rather than a built-in.",
    }
}

pub_enums! {
    /// What sending a command does.
    #[derive(Debug, Clone, PartialEq, Eq)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum SlashAction {
        SendText => "Send the text as an ordinary message: the native harness runs it.",
        RunSkill {
            name: String => "The skill name.",
            arguments: String => "Everything after the name.",
        } => "Run a skill through the server (`slash_command` event).",
        Compact => "Compact the context with the harness's compact control (`compact` event).",
        SetModel { model: Option<String> => "The model." } => "Change the model; `None` resets to the default.",
        SetEffort { effort: Option<String> => "The effort." } => "Change the reasoning effort; `None` resets to the model default.",
        NewSession => "Start a blank session in the same project.",
        Clear => "Run the harness's own `/clear`: the terminal moves to a fresh session the view follows.",
        Rewind => "Open the rewind picker: the session's prompts, to continue from just before one.",
        Goal => "Open the Goal sheet.",
        SendGoal { message: String => "The message to send in place of the draft." } => "Send `message`, the canonical `/goal <objective>`, as an ordinary message.",
        SideChat { question: String => "Everything after `/side`; may be empty." } => "Fork a side chat and open it with `question` as its draft.",
        Context => "Show the context window usage ([`context_report`]).",
        Mcp => "Show the session's MCP servers ([`mcp_report`]).",
        Permissions => "Open the approval-mode picker.",
        Show { text: String => "The text." } => "Show `text` to the user and send nothing (help, usage, a refusal).",
    }
}

const RESET_WORDS: [&str; 3] = ["default", "off", "reset"];

fn is_native(harness: &str) -> bool {
    harness.ends_with("-native")
}

fn compacts_by_control(harness: &str) -> bool {
    matches!(harness, "codex-native" | "claude-sdk" | "pi-native")
}

fn offers_compact(harness: &str) -> bool {
    is_native(harness) || harness == "claude-sdk"
}

fn offers_clear(harness: &str, options: SlashOptions) -> bool {
    match harness {
        "claude-sdk" => options.claude_sdk_clears,
        "claude-native" | "codex-native" => options.server_clears,
        _ => false,
    }
}

fn offers_rewind(harness: &str, options: SlashOptions) -> bool {
    matches!(harness, "claude-native" | "claude-sdk") && options.rewinds
}

fn forks_side_chat_natively(harness: &str) -> bool {
    harness == "codex-native"
}

fn offers_permissions(harness: &str, configuration: &SessionConfiguration) -> bool {
    harness == "codex-native" && approval_mode_menu(configuration).is_some()
}

fn skill_prefix(harness: &str) -> &'static str {
    if harness == "codex-native" { "$" } else { "/" }
}

/// What a harness types before a skill's name: `$` for Codex's own CLI, else `/` (`skillInvocationPrefix`).
#[must_use]
pub fn skill_invocation_prefix(harness: Option<&str>) -> &'static str {
    skill_prefix(&canonical_harness(harness))
}

/// The `/` menu for a session: the built-ins it supports first, then its skills.
#[must_use]
pub fn slash_commands(
    configuration: &SessionConfiguration,
    skills: &[Skill],
    options: &SlashOptions,
) -> Vec<SlashCommand> {
    macro_rules! builtins {
        ($(($on:expr, $name:literal, $desc:literal)),+ $(,)?) => {
            [$(($on, $name, $desc)),+]
        };
    }
    let harness = canonical_harness(configuration.harness.as_deref());
    let builtins = builtins! {
        (offers_compact(&harness), "compact", "Compact conversation context to free up space"),
        (offers_clear(&harness, *options), "clear", "Clear the context and continue in a new chat on the same machine"),
        (offers_rewind(&harness, *options), "rewind", "Rewind the conversation to an earlier prompt and edit it"),
        (true, "context", "Show context window usage for this session"),
        (configuration.supports_effort(), "effort", "Set reasoning effort: /effort low | medium | high | default"),
        (configuration.supports_models(), "model", "Switch the model for this session: /model <name>"),
        (true, "mcp", "Show MCP servers enabled for this session"),
        (offers_permissions(&harness, configuration), "permissions", "Change the approval mode for this session"),
        (options.goal, "goal", "View or set the goal for this session"),
        (true, "new", "Start a blank session in the same project"),
        (harness == "claude-native", "btw", "Ask a side question \u{2014} answered in a dismissable overlay, not saved to the conversation"),
        (!harness.is_empty(), "side", "Start a side chat: an ephemeral fork opened as its own sub-agent chat, kept out of this conversation"),
        (true, "help", "Show available slash commands"),
    };
    let mut commands: Vec<SlashCommand> = builtins
        .into_iter()
        .filter(|(on, _, _)| *on)
        .map(|(_, name, desc)| SlashCommand {
            name: name.to_owned(),
            prefix: "/".to_owned(),
            description: desc.to_owned(),
            is_skill: false,
        })
        .collect();
    let mut skill_rows = skill_commands(Some(&harness), skills);
    if !options.workflows {
        skill_rows.retain(|row| !is_workflow_skill(&row.name));
    }
    if options.goal {
        // `/goal` opens the Goal sheet, so a same-named `/` skill steps aside; Codex's `$goal`
        // stays.
        skill_rows.retain(|row| row.prefix != "/" || !row.name.eq_ignore_ascii_case("goal"));
    }
    commands.extend(skill_rows);
    commands
}

/// `skills` as `/` menu rows for `harness` (`$` for Codex), as the new-session composer offers them before a session exists; built-ins need a live session.
#[must_use]
pub fn skill_commands(harness: Option<&str>, skills: &[Skill]) -> Vec<SlashCommand> {
    let prefix = skill_prefix(&canonical_harness(harness));
    skills
        .iter()
        .map(|skill| SlashCommand {
            name: skill.name.clone(),
            prefix: prefix.to_owned(),
            description: skill_description(skill),
            is_skill: true,
        })
        .collect()
}

fn skill_description(skill: &Skill) -> String {
    match &skill.display_name {
        Some(label) if !label.is_empty() && label != &skill.name => {
            if skill.description.is_empty() {
                label.clone()
            } else {
                format!("{label} \u{2014} {}", skill.description)
            }
        }
        _ => skill.description.clone(),
    }
}

/// The command `text` invokes, split from its arguments.
#[must_use]
pub fn match_invocation<'a>(
    text: &str,
    commands: &'a [SlashCommand],
) -> Option<(&'a SlashCommand, String)> {
    let trimmed = text.trim();
    commands
        .iter()
        .filter_map(|command| {
            let after_prefix = trimmed
                .strip_prefix(command.prefix.as_str())
                .or_else(|| trimmed.strip_prefix('/'))?;
            let rest = if command.is_skill {
                after_prefix.strip_prefix(command.name.as_str())?
            } else {
                let head = after_prefix.get(..command.name.len())?;
                if !head.eq_ignore_ascii_case(&command.name) {
                    return None;
                }
                after_prefix.get(command.name.len()..)?
            };
            (rest.is_empty() || rest.starts_with(char::is_whitespace))
                .then(|| (command, rest.trim().to_owned()))
        })
        .max_by_key(|(command, _)| command.name.len())
}

/// What sending `text` does in this session; `None` sends it as an ordinary message.
#[must_use]
pub fn slash_action(
    text: &str,
    has_attachments: bool,
    configuration: &SessionConfiguration,
    skills: &[Skill],
    options: &SlashOptions,
) -> Option<SlashAction> {
    if has_attachments {
        return None;
    }
    let commands = slash_commands(configuration, skills, options);
    let (command, arguments) = match_invocation(text, &commands)?;
    let harness = canonical_harness(configuration.harness.as_deref());
    if command.is_skill {
        return Some(if is_native(&harness) {
            SlashAction::SendText
        } else {
            SlashAction::RunSkill {
                name: command.name.clone(),
                arguments,
            }
        });
    }
    builtin_action(&command.name, arguments, &harness, &commands, configuration)
}

fn builtin_action(
    name: &str,
    arguments: String,
    harness: &str,
    commands: &[SlashCommand],
    configuration: &SessionConfiguration,
) -> Option<SlashAction> {
    let no_arguments = |name: &str, action: SlashAction| {
        if arguments.is_empty() {
            action
        } else {
            SlashAction::Show {
                text: format!("/{name} does not accept arguments"),
            }
        }
    };
    Some(match name {
        "compact" if compacts_by_control(harness) => no_arguments("compact", SlashAction::Compact),
        "compact" | "btw" => SlashAction::SendText,
        "new" => no_arguments("new", SlashAction::NewSession),
        "clear" => no_arguments("clear", SlashAction::Clear),
        "rewind" => no_arguments("rewind", SlashAction::Rewind),
        // The objective goes out as a message in its canonical `/goal …` form.
        "goal" => crate::client::session_tools::goal_command(&arguments)
            .map_or(SlashAction::Goal, |message| SlashAction::SendGoal {
                message,
            }),
        "permissions" => no_arguments("permissions", SlashAction::Permissions),
        "context" => SlashAction::Context,
        "mcp" if arguments.is_empty() => SlashAction::Mcp,
        "mcp" => SlashAction::Show {
            text: "Usage: /mcp".to_owned(),
        },
        "side" if forks_side_chat_natively(harness) => SlashAction::SendText,
        "side" => SlashAction::SideChat {
            question: arguments,
        },
        "help" => SlashAction::Show {
            text: commands
                .iter()
                .map(|command| {
                    format!(
                        "{}{} \u{2014} {}",
                        command.prefix, command.name, command.description
                    )
                })
                .collect::<Vec<_>>()
                .join("\n"),
        },
        "model" => model_action(&arguments, configuration),
        "effort" => effort_action(&arguments, configuration),
        _ => return None,
    })
}

fn model_action(arguments: &str, configuration: &SessionConfiguration) -> SlashAction {
    if arguments.is_empty() {
        let current = configuration.model_override.as_ref().map_or_else(
            || {
                configuration
                    .base_model
                    .clone()
                    .unwrap_or_else(|| "agent default".to_owned())
            },
            |model| format!("{model} (override)"),
        );
        return SlashAction::Show {
            text: format!("Model: {current}\nUsage: /model <name> | default"),
        };
    }
    let reset = RESET_WORDS.contains(&arguments.to_lowercase().as_str());
    SlashAction::SetModel {
        model: (!reset).then(|| arguments.to_owned()),
    }
}

fn effort_action(arguments: &str, configuration: &SessionConfiguration) -> SlashAction {
    let mut valid = configuration.efforts(configuration.model_override.as_deref());
    valid.push("default".to_owned());
    let level = arguments.to_lowercase();
    if !valid.contains(&level) {
        return SlashAction::Show {
            text: format!("Usage: /effort {}", valid.join(" | ")),
        };
    }
    SlashAction::SetEffort {
        effort: (level != "default").then_some(level),
    }
}

pub_structs! {
    /// How full the context window is, as `/context` shows it.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
    pub struct ContextUsage {
        pub tokens_used: Option<u64> => "Tokens in context, once a turn reported them.",
        pub context_window: Option<u64> => "The model's context window, when known.",
        pub items: u64 => "Transcript items in the conversation.",
    }
}

const CONTEXT_BAR_WIDTH: u64 = 20;

fn rounded_share(used: u64, window: u64, scale: u64) -> u64 {
    let window = u128::from(window);
    let share = (u128::from(used) * u128::from(scale) + window / 2) / window;
    u64::try_from(share).unwrap_or(scale)
}

pub(crate) fn grouped(count: u64) -> String {
    let digits = count.to_string();
    let mut result = String::with_capacity(digits.len() + digits.len() / 3);
    for (index, digit) in digits.chars().enumerate() {
        if index > 0 && (digits.len() - index).is_multiple_of(3) {
            result.push(',');
        }
        result.push(digit);
    }
    result
}

/// The `/context` text: the model, the tokens used against the window with a bar, and the item count (the web composer's `/context`).
#[must_use]
pub fn context_report(configuration: Option<&SessionConfiguration>, usage: ContextUsage) -> String {
    let mut lines = Vec::new();
    if let Some(configuration) = configuration {
        if let Some(model) = &configuration.model_override {
            lines.push(format!("Model: {model} (override)"));
        } else if let Some(model) = &configuration.base_model {
            lines.push(format!("Model: {model}"));
        }
    }
    match (usage.tokens_used, usage.context_window) {
        (Some(tokens), Some(window)) if window > 0 => {
            let used = tokens.min(window);
            let filled = rounded_share(used, window, CONTEXT_BAR_WIDTH);
            // Tenths of a percent, rounded.
            let tenths = rounded_share(used, window, 1000);
            lines.push(format!(
                "{} / {} tokens ({}.{}%)",
                grouped(tokens),
                grouped(window),
                tenths / 10,
                tenths % 10
            ));
            lines.push(format!(
                "{}{}",
                "\u{2588}".repeat(usize::try_from(filled).unwrap_or(0)),
                "\u{2591}".repeat(usize::try_from(CONTEXT_BAR_WIDTH - filled).unwrap_or(0))
            ));
        }
        (Some(tokens), _) => {
            lines.push(format!("{} tokens", grouped(tokens)));
            lines.push("(Context window size unknown)".to_owned());
        }
        (None, _) => lines.push("No usage data yet \u{2014} send a message first.".to_owned()),
    }
    lines.push(format!("Items in context: {}", usage.items));
    lines.join("\n")
}

/// The `/mcp` text for the agent's MCP servers; `None` while they are unknown.
#[must_use]
pub fn mcp_report(servers: Option<&[String]>) -> String {
    match servers {
        None => "This session's MCP servers have not loaded yet. Try again in a moment.".to_owned(),
        Some([]) => "No MCP servers are enabled for this session.".to_owned(),
        Some(servers) => {
            let mut lines = vec!["MCP servers enabled for this session:".to_owned()];
            lines.extend(servers.iter().map(|name| format!("\u{2022} {name}")));
            lines.join("\n")
        }
    }
}

#[cfg(test)]
#[path = "slash_tests.rs"]
mod tests;
