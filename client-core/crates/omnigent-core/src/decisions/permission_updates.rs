//! Permission updates offered with an approval: Claude's `permission_suggestions` and `plan_modes`.

use crate::macros::{build, enum_table, fmt, lut, methods, pub_enums, pub_structs};
use serde_json::{Map, Value};

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum PermissionMode { Default, AcceptEdits, Plan, BypassPermissions, DontAsk, Auto }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum UpdateDestination { Session, LocalSettings, ProjectSettings, UserSettings, CliArg }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] pub enum RuleBehavior { Allow, Deny, Ask }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub enum UpdateChange {
        AddRules { rules: Vec<PermissionRule>, behavior: RuleBehavior },
        ReplaceRules { rules: Vec<PermissionRule>, behavior: RuleBehavior },
        RemoveRules { rules: Vec<PermissionRule>, behavior: RuleBehavior },
        SetMode { mode: PermissionMode },
        AddDirectories { directories: Vec<String> },
        RemoveDirectories { directories: Vec<String> },
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct PermissionRule { pub tool_name: String, pub rule_content: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] pub struct PermissionUpdate { pub change: UpdateChange, pub destination: UpdateDestination }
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
        Default => ("default", "default mode"), AcceptEdits => ("acceptEdits", "accept-edits mode"),
        Plan => ("plan", "plan mode"), BypassPermissions => ("bypassPermissions", "bypass-permissions mode"),
        DontAsk => ("dontAsk", "don't-ask mode"), Auto => ("auto", "auto mode"),
    }
}

enum_table! {
    impl UpdateDestination;
    const fn label;
    fn parse;
    {
        Session => ("session", "for this session"), LocalSettings => ("localSettings", "in this project"),
        ProjectSettings => ("projectSettings", "in this project, for everyone"),
        UserSettings => ("userSettings", "in all your projects"), CliArg => ("cliArg", "until Claude restarts"),
    }
}

enum_table! {
    impl RuleBehavior;
    const fn noun;
    fn parse;
    { Allow => "allow", Deny => "deny", Ask => "ask" }
}

impl UpdateDestination {
    methods! {
        #[must_use] pub const fn persists(self) -> bool => "Whether the update outlives this session." {
            matches!(self, Self::LocalSettings | Self::ProjectSettings | Self::UserSettings)
        }
    }
}

impl PermissionRule {
    methods! {
        #[must_use] pub fn label(&self) -> String => "`Tool(content)` or `Tool`." {
            self.rule_content.as_ref().map_or_else(|| self.tool_name.clone(), |c| fmt! { "{}({c})", self.tool_name })
        }
    }
}

impl PermissionUpdate {
    methods! {
        #[must_use] pub fn label(&self) -> String => "One-sentence description of the update." {
            let place = self.destination.label();
            lut! { &self.change;
                UpdateChange::AddRules { rules, behavior } => {
                    let verb = lut! { behavior; RuleBehavior::Allow => "Allow"; RuleBehavior::Deny => "Deny"; RuleBehavior::Ask => "Always ask before"; };
                    fmt! { "{verb} {} {place}", rule_list(rules) }
                };
                UpdateChange::ReplaceRules { rules, behavior } => fmt! { "Replace the {} rules with {} {place}", behavior.noun(), rule_list(rules) };
                UpdateChange::RemoveRules { rules, behavior } => fmt! { "Remove the {} rules for {} {place}", behavior.noun(), rule_list(rules) };
                UpdateChange::SetMode { mode } => fmt! { "Switch to {} {place}", mode.label() };
                UpdateChange::AddDirectories { directories } => fmt! { "Allow access to {} {place}", directories.join(", ") };
                UpdateChange::RemoveDirectories { directories } => fmt! { "Remove access to {} {place}", directories.join(", ") };
            }
        }
        fn parse(value: &Value) -> Option<Self> {
            let update = value.as_object()?;
            let destination = UpdateDestination::parse(update.get("destination")?.as_str()?)?;
            let behavior = || RuleBehavior::parse(update.get("behavior")?.as_str()?);
            let change = lut! { update.get("type")?.as_str()?;
                "addRules" => build! { UpdateChange::AddRules { rules: rules(update)?, behavior: behavior()? } };
                "replaceRules" => build! { UpdateChange::ReplaceRules { rules: rules(update)?, behavior: behavior()? } };
                "removeRules" => build! { UpdateChange::RemoveRules { rules: rules(update)?, behavior: behavior()? } };
                "setMode" => UpdateChange::SetMode { mode: PermissionMode::parse(update.get("mode")?.as_str()?)? };
                "addDirectories" => UpdateChange::AddDirectories { directories: directories(update)? };
                "removeDirectories" => UpdateChange::RemoveDirectories { directories: directories(update)? };
                _ => return None;
            };
            Some(build! { Self { change, destination } })
        }
    }
}

methods! {
    fn rule_list(rules: &[PermissionRule]) -> String { rules.iter().map(PermissionRule::label).collect::<Vec<_>>().join(", ") }
    fn rules(update: &Map<String, Value>) -> Option<Vec<PermissionRule>> {
        update.get("rules")?.as_array().filter(|r| !r.is_empty())?.iter().map(|rule| {
            let r = rule.as_object()?;
            let tool_name = r.get("toolName")?.as_str().filter(|n| !n.is_empty())?.to_owned();
            let rule_content = lut! { r.get("ruleContent"); None => None; Some(Value::String(c)) => (!c.is_empty()).then(|| c.clone()); Some(_) => return None; };
            Some(build! { PermissionRule { tool_name, rule_content } })
        }).collect()
    }
    fn directories(update: &Map<String, Value>) -> Option<Vec<String>> {
        update.get("directories")?.as_array().filter(|d| !d.is_empty())?.iter()
            .map(|d| d.as_str().filter(|s| !s.trim().is_empty()).map(str::to_owned)).collect()
    }
    pub(super) fn permission_updates(value: Option<&Value>) -> Vec<PermissionUpdate> {
        value.and_then(Value::as_array).and_then(|u| u.iter().map(PermissionUpdate::parse).collect()).unwrap_or_default()
    }
    pub(super) fn plan_modes(value: Option<&Value>) -> Vec<PermissionMode> {
        let mut modes = Vec::new();
        for mode in value.and_then(Value::as_array).into_iter().flatten().filter_map(|m| PermissionMode::parse(m.as_str()?)) {
            if !modes.contains(&mode) { modes.push(mode); }
        }
        modes
    }
}
