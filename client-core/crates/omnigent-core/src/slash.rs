//! The composer's slash commands: the built-ins a session offers, its discovered skills, and what sending a `/command` does (the web composer's `buildSlashCommandMap` and submit routing).

use serde_json::Value;

use crate::client::json::{as_object, opt_array, opt_bool, opt_object, opt_str, req_str};
use crate::config::approval::approval_mode_menu;
use crate::config::session::{SessionConfiguration, canonical_harness};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs, table};

pub_consts! {
    const WORKFLOW_SKILLS: [&str; 2] = ["workflow", "save-workflow"];
    pub(crate) const ROUTED_NATIVE_HARNESSES: [&str; 2] = ["claude-native", "codex-native"];
    const RESET_WORDS: [&str; 3] = ["default", "off", "reset"];
    const CONTEXT_BAR_WIDTH: u64 = 20;
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct Skill { pub name: String, pub description: String, pub display_name: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SkillCatalog { pub skills: Vec<Skill>, pub warnings: Vec<String> }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Default)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[allow(clippy::struct_excessive_bools, reason = "independent server capability flags, mirrored one to one from /v1/info")] pub struct SlashOptions {
        pub server_clears: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub smart_routing: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub routes_native_panes: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub claude_sdk_clears: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub rewinds: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub goal: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub workflows: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SlashCommand { pub name: String, pub prefix: String, pub description: String, pub is_skill: bool }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Default)] pub struct ContextUsage { pub tokens_used: Option<u64>, pub context_window: Option<u64>, pub items: u64 }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SlashAction {
        SendText, RunSkill { name: String, arguments: String }, Compact,
        SetModel { model: Option<String> }, SetEffort { effort: Option<String> },
        NewSession, Clear, Rewind, Goal, SendGoal { message: String },
        SideChat { question: String }, Context, Mcp, Permissions, Show { text: String },
    }
}

impl SkillCatalog {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes a `GET /v1/skills` response.\n# Errors\nA description of the first field with the wrong shape." {
            let object = as_object(value, "skills response")?;
            let skills = opt_array(object, "skills")?.ok_or("`skills` is missing")?.iter().map(|s| {
                let s = as_object(s, "skill")?;
                Ok(Skill { name: req_str(s, "name")?, description: opt_str(s, "description")?.unwrap_or_default(), display_name: opt_str(s, "display_name")? })
            }).collect::<Result<Vec<_>, String>>()?;
            let mut warnings: Vec<String> = Vec::new();
            for w in opt_array(object, "warnings")?.into_iter().flatten() {
                if let Some(t) = w.as_str() && !warnings.iter().any(|s| s == t) { warnings.push(t.to_owned()); }
            }
            Ok(Self { skills, warnings })
        }
    }
}

impl SlashOptions {
    methods! {
        pub fn from_info(value: &Value) -> Result<Self, String> => "Decodes the command fields of a `/v1/info` body; missing fields mean unsupported.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "/v1/info")?;
            let server_clears = opt_array(o, "session_event_types")?.is_some_and(|ks| ks.iter().any(|k| k.as_str() == Some("clear")));
            let smart_routing = opt_bool(o, "smart_routing_enabled")?.unwrap_or(false);
            let routes_native_panes = opt_object(o, "smart_routing_sources")?.map_or(smart_routing, |s| ["external", "oss"].iter().any(|k| s.get(*k).and_then(Value::as_bool) == Some(true)));
            Ok(build! { Self {
                server_clears, smart_routing, routes_native_panes,
                claude_sdk_clears: opt_bool(o, "session_claude_sdk_clear")?.unwrap_or(false),
                rewinds: opt_bool(o, "session_rewind")?.unwrap_or(false), goal: false,
                workflows: opt_object(o, "features")?.and_then(|f| f.get("workflows")).and_then(Value::as_bool).unwrap_or(false),
            } })
        }
    }
}

/// Whether `name` is a workflow skill, which the menus leave out while workflows are off (the web's `filterWorkflowSkills`).
#[must_use]
#[cfg_attr(feature = "uniffi", uniffi::export)]
pub fn is_workflow_skill(name: &str) -> bool {
    WORKFLOW_SKILLS.contains(&name)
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
        .filter_map(|cmd| {
            let after = trimmed
                .strip_prefix(cmd.prefix.as_str())
                .or_else(|| trimmed.strip_prefix('/'))?;
            let rest = if cmd.is_skill {
                after.strip_prefix(cmd.name.as_str())?
            } else {
                if !after.get(..cmd.name.len())?.eq_ignore_ascii_case(&cmd.name) {
                    return None;
                }
                after.get(cmd.name.len()..)?
            };
            (rest.is_empty() || rest.starts_with(char::is_whitespace))
                .then(|| (cmd, rest.trim().to_owned()))
        })
        .max_by_key(|(cmd, _)| cmd.name.len())
}

methods! {
    #[must_use] pub fn offers_smart_routing(configuration: &SessionConfiguration, options: &SlashOptions) -> bool => "Whether the model picker offers Smart Routing for the session." {
        if !options.smart_routing || configuration.agent_id.is_none() || configuration.parent_id.is_some() { return false; }
        let harness = canonical_harness(configuration.harness.as_deref());
        !harness.ends_with("-native") || (ROUTED_NATIVE_HARNESSES.contains(&harness.as_str()) && options.routes_native_panes)
    }
    fn is_native(harness: &str) -> bool { harness.ends_with("-native") }
    fn compacts_by_control(harness: &str) -> bool { matches!(harness, "codex-native" | "claude-sdk" | "pi-native") }
    fn offers_compact(harness: &str) -> bool { is_native(harness) || harness == "claude-sdk" }
    fn offers_clear(harness: &str, options: SlashOptions) -> bool {
        lut! { harness; "claude-sdk" => options.claude_sdk_clears; "claude-native" | "codex-native" => options.server_clears; _ => false; }
    }
    fn offers_rewind(harness: &str, options: SlashOptions) -> bool { matches!(harness, "claude-native" | "claude-sdk") && options.rewinds }
    fn forks_side_chat_natively(harness: &str) -> bool { harness == "codex-native" }
    fn offers_permissions(harness: &str, config: &SessionConfiguration) -> bool { harness == "codex-native" && approval_mode_menu(config).is_some() }
    fn skill_prefix(harness: &str) -> &'static str { choose! { harness == "codex-native" => "$"; "/" } }
    #[must_use] pub fn skill_invocation_prefix(harness: Option<&str>) -> &'static str => "What a harness types before a skill's name: `$` for Codex's own CLI, else `/`." { skill_prefix(&canonical_harness(harness)) }
    #[must_use] pub fn slash_commands(configuration: &SessionConfiguration, skills: &[Skill], options: &SlashOptions) -> Vec<SlashCommand> => "The `/` menu for a session: the built-ins it supports first, then its skills." {
        let h = canonical_harness(configuration.harness.as_deref());
        let builtins = table! {
            (offers_compact(&h), "compact", "Compact conversation context to free up space"),
            (offers_clear(&h, *options), "clear", "Clear the context and continue in a new chat on the same machine"),
            (offers_rewind(&h, *options), "rewind", "Rewind the conversation to an earlier prompt and edit it"),
            (true, "context", "Show context window usage for this session"),
            (configuration.supports_effort(), "effort", "Set reasoning effort: /effort low | medium | high | default"),
            (configuration.supports_models(), "model", "Switch the model for this session: /model <name>"),
            (true, "mcp", "Show MCP servers enabled for this session"),
            (offers_permissions(&h, configuration), "permissions", "Change the approval mode for this session"),
            (options.goal, "goal", "View or set the goal for this session"),
            (true, "new", "Start a blank session in the same project"),
            (h == "claude-native", "btw", "Ask a side question \u{2014} answered in a dismissable overlay, not saved to the conversation"),
            (!h.is_empty(), "side", "Start a side chat: an ephemeral fork opened as its own sub-agent chat, kept out of this conversation"),
            (true, "help", "Show available slash commands"),
        };
        let mut commands: Vec<SlashCommand> = builtins.into_iter().filter(|(on, _, _)| *on)
            .map(|(_, name, desc)| SlashCommand { name: name.to_owned(), prefix: "/".to_owned(), description: desc.to_owned(), is_skill: false }).collect();
        let mut skill_rows = skill_commands(Some(&h), skills);
        if !options.workflows { skill_rows.retain(|r| !is_workflow_skill(&r.name)); }
        if options.goal { skill_rows.retain(|r| r.prefix != "/" || !r.name.eq_ignore_ascii_case("goal")); }
        commands.extend(skill_rows);
        commands
    }
    #[must_use] pub fn skill_commands(harness: Option<&str>, skills: &[Skill]) -> Vec<SlashCommand> => "`skills` as `/` menu rows for `harness` (`$` for Codex)." {
        let prefix = skill_prefix(&canonical_harness(harness));
        skills.iter().map(|s| SlashCommand { name: s.name.clone(), prefix: prefix.to_owned(), description: skill_description(s), is_skill: true }).collect()
    }
    fn skill_description(skill: &Skill) -> String {
        match &skill.display_name {
            Some(label) if !label.is_empty() && label != &skill.name => choose! { skill.description.is_empty() => label.clone(); format!("{label} \u{2014} {}", skill.description) },
            _ => skill.description.clone(),
        }
    }
    #[must_use] pub fn slash_action(text: &str, has_attachments: bool, configuration: &SessionConfiguration, skills: &[Skill], options: &SlashOptions) -> Option<SlashAction> => "What sending `text` does in this session; `None` sends it as an ordinary message." {
        if has_attachments { return None; }
        let commands = slash_commands(configuration, skills, options);
        let (command, arguments) = match_invocation(text, &commands)?;
        let harness = canonical_harness(configuration.harness.as_deref());
        if command.is_skill {
            return Some(choose! { is_native(&harness) => SlashAction::SendText; SlashAction::RunSkill { name: command.name.clone(), arguments } });
        }
        builtin_action(&command.name, arguments, &harness, &commands, configuration)
    }
    fn builtin_action(name: &str, arguments: String, harness: &str, commands: &[SlashCommand], configuration: &SessionConfiguration) -> Option<SlashAction> {
        let no_args = |n: &str, action: SlashAction| choose! { arguments.is_empty() => action; SlashAction::Show { text: format!("/{n} does not accept arguments") } };
        Some(match name {
            "compact" if compacts_by_control(harness) => no_args("compact", SlashAction::Compact),
            "compact" | "btw" => SlashAction::SendText,
            "new" => no_args("new", SlashAction::NewSession),
            "clear" => no_args("clear", SlashAction::Clear),
            "rewind" => no_args("rewind", SlashAction::Rewind),
            "goal" => crate::client::session_tools::goal_command(&arguments).map_or(SlashAction::Goal, |message| SlashAction::SendGoal { message }),
            "permissions" => no_args("permissions", SlashAction::Permissions),
            "context" => SlashAction::Context,
            "mcp" if arguments.is_empty() => SlashAction::Mcp,
            "mcp" => SlashAction::Show { text: "Usage: /mcp".to_owned() },
            "side" if forks_side_chat_natively(harness) => SlashAction::SendText,
            "side" => SlashAction::SideChat { question: arguments },
            "help" => SlashAction::Show { text: commands.iter().map(|c| format!("{}{} \u{2014} {}", c.prefix, c.name, c.description)).collect::<Vec<_>>().join("\n") },
            "model" => model_action(&arguments, configuration),
            "effort" => effort_action(&arguments, configuration),
            _ => return None,
        })
    }
    fn model_action(arguments: &str, config: &SessionConfiguration) -> SlashAction {
        if arguments.is_empty() {
            let current = config.model_override.as_ref().map_or_else(|| config.base_model.clone().unwrap_or_else(|| "agent default".to_owned()), |m| format!("{m} (override)"));
            return SlashAction::Show { text: format!("Model: {current}\nUsage: /model <name> | default") };
        }
        SlashAction::SetModel { model: (!RESET_WORDS.contains(&arguments.to_lowercase().as_str())).then(|| arguments.to_owned()) }
    }
    fn effort_action(arguments: &str, config: &SessionConfiguration) -> SlashAction {
        let mut valid = config.efforts(config.model_override.as_deref());
        valid.push("default".to_owned());
        let level = arguments.to_lowercase();
        choose! { !valid.contains(&level) => SlashAction::Show { text: format!("Usage: /effort {}", valid.join(" | ")) }; SlashAction::SetEffort { effort: (level != "default").then_some(level) } }
    }
    fn rounded_share(used: u64, window: u64, scale: u64) -> u64 {
        let w = u128::from(window);
        u64::try_from((u128::from(used) * u128::from(scale) + w / 2) / w).unwrap_or(scale)
    }
    pub(crate) fn grouped(count: u64) -> String {
        let digits = count.to_string();
        let mut out = String::with_capacity(digits.len() + digits.len() / 3);
        for (i, d) in digits.chars().enumerate() {
            if i > 0 && (digits.len() - i).is_multiple_of(3) { out.push(','); }
            out.push(d);
        }
        out
    }
    #[must_use] pub fn context_report(configuration: Option<&SessionConfiguration>, usage: ContextUsage) -> String => "The `/context` text: the model, the tokens used against the window with a bar, and the item count." {
        let mut lines = Vec::new();
        if let Some(cfg) = configuration {
            if let Some(m) = &cfg.model_override { lines.push(format!("Model: {m} (override)")); }
            else if let Some(m) = &cfg.base_model { lines.push(format!("Model: {m}")); }
        }
        match (usage.tokens_used, usage.context_window) {
            (Some(tokens), Some(window)) if window > 0 => {
                let used = tokens.min(window);
                let (filled, tenths) = (rounded_share(used, window, CONTEXT_BAR_WIDTH), rounded_share(used, window, 1000));
                lines.push(format!("{} / {} tokens ({}.{}%)", grouped(tokens), grouped(window), tenths / 10, tenths % 10));
                lines.push(format!("{}{}", "\u{2588}".repeat(usize::try_from(filled).unwrap_or(0)), "\u{2591}".repeat(usize::try_from(CONTEXT_BAR_WIDTH - filled).unwrap_or(0))));
            }
            (Some(tokens), _) => lines.extend([format!("{} tokens", grouped(tokens)), "(Context window size unknown)".to_owned()]),
            (None, _) => lines.push("No usage data yet \u{2014} send a message first.".to_owned()),
        }
        lines.push(format!("Items in context: {}", usage.items));
        lines.join("\n")
    }
    #[must_use] pub fn mcp_report(servers: Option<&[String]>) -> String => "The `/mcp` text for the agent's MCP servers; `None` while they are unknown." {
        match servers {
            None => "This session's MCP servers have not loaded yet. Try again in a moment.".to_owned(),
            Some([]) => "No MCP servers are enabled for this session.".to_owned(),
            Some(servers) => {
                let mut lines = vec!["MCP servers enabled for this session:".to_owned()];
                lines.extend(servers.iter().map(|n| format!("\u{2022} {n}")));
                lines.join("\n")
            }
        }
    }
}

#[cfg(test)]
#[path = "slash_tests.rs"]
mod tests;
