//! Permission updates a request offers to apply with an approval: Claude's `permission_suggestions` (rules, a mode switch, directories), and the modes a plan approval may switch to (`plan_modes`).

use crate::macros::{enum_table, pub_enums};
use serde_json::{Map, Value};

pub_enums! {
    /// A permission mode Claude can run in (`PermissionMode` in the Agent SDK).
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
    #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))]
    pub enum PermissionMode {
        Default => "`default`: asks before edits and commands.",
        AcceptEdits => "`acceptEdits`: edits run without asking.",
        Plan => "`plan`: plans without changing anything.",
        BypassPermissions => "`bypassPermissions`: nothing asks.",
        DontAsk => "`dontAsk`: denies what would ask.",
        Auto => "`auto`: a classifier decides.",
    }
}

enum_table! {
    impl PermissionMode;
    /// The wire value.
    #[must_use] pub const fn as_str;
    /// How a label names the mode.
    #[must_use] pub const fn label;
    /// The mode named by `value`, if it is one.
    #[must_use] pub fn parse;
    {
        Default => ("default", "default mode"),
        AcceptEdits => ("acceptEdits", "accept-edits mode"),
        Plan => ("plan", "plan mode"),
        BypassPermissions => ("bypassPermissions", "bypass-permissions mode"),
        DontAsk => ("dontAsk", "don't-ask mode"),
        Auto => ("auto", "auto mode"),
    }
}

pub_enums! {
    /// Where an update applies and is kept.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
    pub enum UpdateDestination {
        Session => "`session`: until the session ends.",
        LocalSettings => "`localSettings`: this project, for this user.",
        ProjectSettings => "`projectSettings`: this project, shared with everyone who uses it.",
        UserSettings => "`userSettings`: every project of this user.",
        CliArg => "`cliArg`: this launch of Claude.",
    }
}

enum_table! {
    impl UpdateDestination;
    const fn label;
    fn parse;
    {
        Session => ("session", "for this session"),
        LocalSettings => ("localSettings", "in this project"),
        ProjectSettings => ("projectSettings", "in this project, for everyone"),
        UserSettings => ("userSettings", "in all your projects"),
        CliArg => ("cliArg", "until Claude restarts"),
    }
}

impl UpdateDestination {
    /// Whether the update outlives this session.
    #[must_use]
    pub const fn persists(self) -> bool {
        matches!(
            self,
            Self::LocalSettings | Self::ProjectSettings | Self::UserSettings
        )
    }
}

pub_enums! {
    /// What a rule does to a matching call.
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
    pub enum RuleBehavior {
        Allow => "Runs without asking.",
        Deny => "Refused.",
        Ask => "Always asks.",
    }
}

enum_table! {
    impl RuleBehavior;
    const fn noun;
    fn parse;
    { Allow => "allow", Deny => "deny", Ask => "ask" }
}

/// One rule: a tool, and what of it the rule covers (`None`: every use).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct PermissionRule {
    /// The tool, as Claude names it (`Bash`, `mcp__server__tool`).
    pub tool_name: String,
    /// What the rule matches within the tool (`npm test:*`, `domain:example.com`).
    pub rule_content: Option<String>,
}

impl PermissionRule {
    /// `Tool(content)`, or `Tool` for a rule covering every use.
    #[must_use]
    pub fn label(&self) -> String {
        self.rule_content.as_ref().map_or_else(
            || self.tool_name.clone(),
            |content| format!("{}({content})", self.tool_name),
        )
    }
}

pub_enums! {
    /// What one update changes.
    #[derive(Debug, Clone, PartialEq, Eq, Hash)]
    pub enum UpdateChange {
        AddRules { rules: Vec<PermissionRule> => "The rules.", behavior: RuleBehavior => "What they do." } => "`addRules`.",
        ReplaceRules {
            rules: Vec<PermissionRule> => "The rules.",
            behavior: RuleBehavior => "Which rules are replaced.",
        } => "`replaceRules`: the destination's rules of this behavior become these.",
        RemoveRules {
            rules: Vec<PermissionRule> => "The rules.",
            behavior: RuleBehavior => "Which rules they are.",
        } => "`removeRules`.",
        SetMode { mode: PermissionMode => "The new mode." } => "`setMode`.",
        AddDirectories { directories: Vec<String> => "The directories, as Claude spelled them." } => "`addDirectories`: the directories become readable and writable.",
        RemoveDirectories { directories: Vec<String> => "The directories." } => "`removeDirectories`.",
    }
}

/// One update Claude offers (`PermissionUpdate` in the Agent SDK).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct PermissionUpdate {
    /// What it changes.
    pub change: UpdateChange,
    /// Where it applies.
    pub destination: UpdateDestination,
}

impl PermissionUpdate {
    /// What the update does, in one sentence: "Allow Bash(npm test:*) in this project".
    #[must_use]
    pub fn label(&self) -> String {
        let place = self.destination.label();
        match &self.change {
            UpdateChange::AddRules { rules, behavior } => {
                let verb = match behavior {
                    RuleBehavior::Allow => "Allow",
                    RuleBehavior::Deny => "Deny",
                    RuleBehavior::Ask => "Always ask before",
                };
                format!("{verb} {} {place}", rule_list(rules))
            }
            UpdateChange::ReplaceRules { rules, behavior } => format!(
                "Replace the {} rules with {} {place}",
                behavior.noun(),
                rule_list(rules)
            ),
            UpdateChange::RemoveRules { rules, behavior } => format!(
                "Remove the {} rules for {} {place}",
                behavior.noun(),
                rule_list(rules)
            ),
            UpdateChange::SetMode { mode } => format!("Switch to {} {place}", mode.label()),
            UpdateChange::AddDirectories { directories } => {
                format!("Allow access to {} {place}", directories.join(", "))
            }
            UpdateChange::RemoveDirectories { directories } => {
                format!("Remove access to {} {place}", directories.join(", "))
            }
        }
    }

    fn parse(value: &Value) -> Option<Self> {
        let update = value.as_object()?;
        let destination = UpdateDestination::parse(update.get("destination")?.as_str()?)?;
        let behavior = || RuleBehavior::parse(update.get("behavior")?.as_str()?);
        let change = match update.get("type")?.as_str()? {
            "addRules" => UpdateChange::AddRules {
                rules: rules(update)?,
                behavior: behavior()?,
            },
            "replaceRules" => UpdateChange::ReplaceRules {
                rules: rules(update)?,
                behavior: behavior()?,
            },
            "removeRules" => UpdateChange::RemoveRules {
                rules: rules(update)?,
                behavior: behavior()?,
            },
            "setMode" => UpdateChange::SetMode {
                mode: PermissionMode::parse(update.get("mode")?.as_str()?)?,
            },
            "addDirectories" => UpdateChange::AddDirectories {
                directories: directories(update)?,
            },
            "removeDirectories" => UpdateChange::RemoveDirectories {
                directories: directories(update)?,
            },
            _ => return None,
        };
        Some(Self {
            change,
            destination,
        })
    }
}

fn rule_list(rules: &[PermissionRule]) -> String {
    rules
        .iter()
        .map(PermissionRule::label)
        .collect::<Vec<_>>()
        .join(", ")
}

fn rules(update: &Map<String, Value>) -> Option<Vec<PermissionRule>> {
    let rules = update
        .get("rules")?
        .as_array()
        .filter(|rules| !rules.is_empty())?;
    rules
        .iter()
        .map(|rule| {
            let rule = rule.as_object()?;
            let tool_name = rule
                .get("toolName")?
                .as_str()
                .filter(|name| !name.is_empty())?;
            // Empty content, like none, covers every use of the tool.
            let rule_content = match rule.get("ruleContent") {
                None => None,
                Some(Value::String(content)) => (!content.is_empty()).then(|| content.clone()),
                Some(_) => return None,
            };
            Some(PermissionRule {
                tool_name: tool_name.to_owned(),
                rule_content,
            })
        })
        .collect()
}

fn directories(update: &Map<String, Value>) -> Option<Vec<String>> {
    let directories = update
        .get("directories")?
        .as_array()
        .filter(|directories| !directories.is_empty())?;
    directories
        .iter()
        .map(|directory| {
            directory
                .as_str()
                .filter(|directory| !directory.trim().is_empty())
                .map(str::to_owned)
        })
        .collect()
}

pub(super) fn permission_updates(value: Option<&Value>) -> Vec<PermissionUpdate> {
    value
        .and_then(Value::as_array)
        .and_then(|updates| updates.iter().map(PermissionUpdate::parse).collect())
        .unwrap_or_default()
}

pub(super) fn plan_modes(value: Option<&Value>) -> Vec<PermissionMode> {
    let mut modes: Vec<PermissionMode> = Vec::new();
    for mode in value
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|mode| PermissionMode::parse(mode.as_str()?))
    {
        if !modes.contains(&mode) {
            modes.push(mode);
        }
    }
    modes
}
