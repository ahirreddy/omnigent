//! Session configuration: harness, model and reasoning effort, plus execution readiness.

use std::collections::BTreeMap;

use serde_json::{Map, Value};

use crate::client::json::{as_object, opt_array, opt_bool, opt_str, put_opt, req_str};
use crate::creation::{HarnessReadiness, needs_authentication_reason};
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs, str_table};
use crate::sandbox_state::SandboxLaunch;

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ReasoningChoice { pub reasoning_effort: String, pub description: Option<String> }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ModelChoice {
        pub id: String, pub model: Option<String>, pub display_name: Option<String>, pub description: Option<String>,
        pub hidden: Option<bool>, pub is_default: Option<bool>, pub default_reasoning_effort: Option<String>,
        pub supported_reasoning_efforts: Option<Vec<ReasoningChoice>>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub title: String,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub value: String,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SessionConfiguration {
        pub agent_id: Option<String>, pub harness: Option<String>, pub wrapper: Option<String>,
        pub model_override: Option<String>, pub base_model: Option<String>, pub effort: Option<String>,
        pub model_reported: Option<bool>, pub effort_reported: Option<bool>,
        #[cfg_attr(feature = "uniffi", uniffi(default = None))] pub reported_reasoning_effort: Option<crate::reducer::ReportedValue>,
        pub models: Vec<ModelChoice>, pub host_id: Option<String>, pub host_online: Option<bool>,
        pub runner_online: Option<bool>, pub runner_bound: Option<bool>, pub host_resumable: Option<bool>,
        pub parent_id: Option<String>, pub routing_mode: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub approval_mode: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub git_branch: Option<String>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub sandbox_launching: Option<bool>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub sandbox_launch: Option<SandboxLaunch>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub inference_configured: Option<bool>,
    }
}

impl ModelChoice {
    methods! {
        #[must_use] pub fn title(&self) -> &str => "The picker title: display name, else model, else id." { self.display_name.as_deref().or(self.model.as_deref()).unwrap_or(&self.id) }
        #[must_use] pub fn value(&self) -> &str => "The value sent as `model_override`: the model name, else the id." { self.model.as_deref().unwrap_or(&self.id) }
        #[must_use] pub fn matches(&self, value: Option<&str>) -> bool => "Whether `value` names this option by id or model." { value.is_some_and(|v| v == self.id || Some(v) == self.model.as_deref()) }
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one option (camelCase keys).\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "model option")?;
            let id = req_str(o, "id")?;
            let model = opt_str(o, "model")?;
            let display_name = opt_str(o, "displayName")?;
            let title = display_name.as_deref().or(model.as_deref()).unwrap_or(&id).to_owned();
            let value = model.as_deref().unwrap_or(&id).to_owned();
            let supported = opt_array(o, "supportedReasoningEfforts")?.map(|vs| vs.iter().map(|v| {
                let o = as_object(v, "reasoning effort")?;
                Ok(ReasoningChoice { reasoning_effort: req_str(o, "reasoningEffort")?, description: opt_str(o, "description")? })
            }).collect::<Result<Vec<_>, String>>()).transpose()?;
            Ok(build! { Self { id, model, display_name, description: opt_str(o, "description")?, hidden: opt_bool(o, "hidden")?, is_default: opt_bool(o, "isDefault")?, default_reasoning_effort: opt_str(o, "defaultReasoningEffort")?, supported_reasoning_efforts: supported, title, value } })
        }
        #[must_use] pub fn to_value(&self) -> Value => "The camelCase encoding [`Self::from_value`] reads." {
            let mut o = Map::new();
            o.insert("id".into(), Value::String(self.id.clone()));
            for (k, v) in [("model", &self.model), ("displayName", &self.display_name), ("description", &self.description), ("defaultReasoningEffort", &self.default_reasoning_effort)] {
                put_opt(&mut o, k, v.clone().map(Value::String));
            }
            put_opt(&mut o, "hidden", self.hidden.map(Value::Bool));
            put_opt(&mut o, "isDefault", self.is_default.map(Value::Bool));
            put_opt(&mut o, "supportedReasoningEfforts", self.supported_reasoning_efforts.as_ref().map(|cs| Value::Array(cs.iter().map(|c| {
                let mut e = Map::new();
                e.insert("reasoningEffort".into(), Value::String(c.reasoning_effort.clone()));
                put_opt(&mut e, "description", c.description.clone().map(Value::String));
                Value::Object(e)
            }).collect())));
            Value::Object(o)
        }
    }
}
pub_consts! {
    pub const HOST_OFFLINE_REASON: &str = "This session's host is offline. Reconnect that host, or create a new session on a connected host from Sessions. Your draft stays here." => "Shown when a session's host is offline and cannot be woken.";
    pub const NO_CONNECTION_REASON: &str = "This session has no execution connection. To chat, go to Sessions, tap New session, and choose a connected host. Your draft stays here." => "Shown when a session has no execution connection at all.";
    const MODEL_HARNESSES: &str = "codex-native claude-native cursor-native kiro-native pi-native opencode-native";
    const CLAUDE_EFFORTS: [&str; 5] = ["low", "medium", "high", "xhigh", "max"];
    const STEERING_HARNESSES: &str = "claude-native codex-native cursor-native hermes-native qwen-native pi-native devin-native antigravity-native kimi-native kiro-native goose-native codex pi";
    const SDK_HARNESSES: &str = "claude-sdk openai-agents antigravity claude agy google-antigravity";
    const HISTORY_HARNESSES: &str = "codex-native claude-native pi-native hermes-native qwen-native claude-sdk openai-agents codex antigravity";
}
methods! {
    fn listed(words: &str, candidate: &str) -> bool { words.split(' ').any(|w| w == candidate) }
    pub fn reported_model_option<T>(rows: &[T], report: &str, names: impl Fn(&T) -> (&str, Option<&str>)) -> Option<usize> => "Matches a harness spelling to its catalog row." {
        fn key(raw: &str) -> String {
            let raw = raw.trim().to_ascii_lowercase();
            let raw = raw.strip_suffix("[1m]").unwrap_or(&raw);
            raw.strip_prefix("databricks-").or_else(|| raw.strip_prefix("system.ai.")).unwrap_or(raw).replace('.', "-")
        }
        let report = report.trim();
        if report.is_empty() { return None; }
        rows.iter().position(|r| { let (id, m) = names(r); id == report || m == Some(report) })
            .or_else(|| { let target = key(report); rows.iter().position(|r| { let (id, m) = names(r); key(id) == target || m.is_some_and(|v| key(v) == target) }) })
    }
    #[must_use] pub fn uses_harness_model_report(harness: Option<&str>, wrapper: Option<&str>) -> bool => "Whether the model display follows reports from the terminal." { native_goal_source(harness, wrapper).is_some() }
    pub(crate) fn native_goal_source(harness: Option<&str>, wrapper: Option<&str>) -> Option<&'static str> {
        if wrapper.is_some_and(|v| v.ends_with("-subagent")) { return None; }
        lut! { harness;
            Some("codex-native" | "native-codex") => Some("codex-native");
            Some("claude-native" | "native-claude") => Some("claude-native");
            None | Some("auto" | "") => lut! { wrapper; Some("claude-code-native-ui") => Some("claude-native"); Some("codex-native-ui") => Some("codex-native"); _ => None; };
            _ => None;
        }
    }
    fn capitalized(value: &str) -> String {
        let (mut res, mut start) = (String::with_capacity(value.len()), true);
        for c in value.chars() {
            if start { res.extend(c.to_uppercase()); } else { res.extend(c.to_lowercase()); }
            start = !c.is_alphanumeric();
        }
        res
    }
    #[must_use] pub fn canonical_harness(value: Option<&str>) -> String => "The canonical harness id for `value` (aliases folded); empty when not reported." {
        let Some(raw) = value else { return String::new(); };
        str_table!(raw;
            "native-codex" => "codex-native", "native-claude" => "claude-native",
            "native-hermes" => "hermes-native", "native-pi" => "pi-native",
            "native-qwen" => "qwen-native", "native-cursor" => "cursor-native",
            "native-kiro" => "kiro-native", "native-opencode" => "opencode-native",
            "native-antigravity" => "antigravity-native", "claude_sdk" => "claude-sdk",
            "agents_sdk" | "openai-agents-sdk" => "openai-agents",
        ).unwrap_or(raw).to_owned()
    }
    #[must_use] pub fn is_sdk_harness(harness: Option<&str>) -> bool => "Whether `harness` runs in process through an SDK." { listed(SDK_HARNESSES, &canonical_harness(harness)) }
    #[must_use] pub fn harness_label(value: Option<&str>) -> String => "The harness display label; unknown harnesses show their raw id." {
        str_table!(canonical_harness(value).as_str();
            "codex-native" => "Codex", "claude-native" => "Claude Code", "claude-sdk" => "Claude SDK",
            "openai-agents" => "OpenAI Agents", "pi-native" => "Pi", "hermes-native" => "Hermes",
            "qwen-native" => "Qwen Code", "cursor-native" => "Cursor", "kiro-native" => "Kiro",
            "opencode-native" => "OpenCode",
        ).unwrap_or_else(|| value.unwrap_or("Harness not reported")).to_owned()
    }
    #[must_use] pub fn provider_family(harness: Option<&str>) -> Option<&'static str> => "The provider family whose settings carry across a harness switch." {
        lut! { canonical_harness(harness).as_str();
            "codex" | "codex-native" | "openai-agents" | "antigravity" | "qwen" | "qwen-native" => Some("openai");
            "claude-native" | "claude-sdk" => Some("anthropic");
            "antigravity-native" => Some("gemini");
            _ => None;
        }
    }
}
pub(crate) fn newest_scoped_goal<'a>(
    harness: Option<&str>,
    wrapper: Option<&str>,
    previous: Option<&'a omnigent_protocol::goal::SessionGoalObservation>,
    incoming: Option<&'a omnigent_protocol::goal::SessionGoalObservation>,
) -> Option<&'a omnigent_protocol::goal::SessionGoalObservation> {
    let owner = native_goal_source(harness, wrapper);
    let accepts = |g: &&omnigent_protocol::goal::SessionGoalObservation| {
        (harness.is_none() && wrapper.is_none()) || Some(g.source.as_str()) == owner
    };
    omnigent_protocol::goal::SessionGoalObservation::newest(
        previous.filter(accepts),
        incoming.filter(accepts),
    )
}
impl SessionConfiguration {
    methods! {
        #[must_use] pub fn execution_unavailable_reason(&self) -> Option<&'static str> => "Why a message cannot run now, or `None` when it can." {
            if self.sandbox_launching == Some(true) { return None; }
            let has_host = self.host_id.as_deref().is_some_and(|id| !id.is_empty());
            let unbound_native = canonical_harness(self.harness.as_deref()).ends_with("-native") && self.runner_bound == Some(false) && !has_host;
            if self.runner_online == Some(true) && !unbound_native { return None; }
            if has_host {
                if self.host_online == Some(true) || self.host_resumable == Some(true) { return None; }
                return (self.host_online == Some(false)).then_some(HOST_OFFLINE_REASON);
            }
            (unbound_native || self.runner_online == Some(false)).then_some(NO_CONNECTION_REASON)
        }
        #[must_use] pub fn harness_label(&self) -> String => "The harness display label." { harness_label(self.harness.as_deref()) }
        #[must_use] pub fn effective_model(&self) -> Option<&str> => "The terminal's reported model, or the configured model for other harnesses." {
            choose! { uses_harness_model_report(self.harness.as_deref(), self.wrapper.as_deref()) => self.base_model.as_deref(); self.model_override.as_deref().or(self.base_model.as_deref()) }
        }
        #[must_use] pub fn model_label(&self) -> String => "The model display label." {
            if self.routing_mode.as_deref() == Some("on") { return "Smart routing".to_owned(); }
            let uses_report = uses_harness_model_report(self.harness.as_deref(), self.wrapper.as_deref());
            let Some(value) = self.effective_model() else {
                return choose! { !uses_report && self.model_reported == Some(true) => "Harness default"; "Model not reported" }.to_owned();
            };
            let choice = choose! { uses_report => reported_model_option(&self.models, value, |r| (&r.id, r.model.as_deref())).and_then(|i| self.models.get(i)); self.models.iter().find(|c| c.matches(Some(value))) };
            choice.map_or_else(|| value.to_owned(), |c| c.title().to_owned())
        }
        #[must_use] pub fn identity_label(&self) -> String => "`\"<harness> · <model>\"`." { format!("{} · {}", self.harness_label(), self.model_label()) }
        #[must_use] pub fn effort_label(&self) -> String => "The effort display label." {
            if let Some(obs) = &self.reported_reasoning_effort {
                return lut! { obs; crate::reducer::ReportedValue::NotReported => "Not reported".to_owned(); crate::reducer::ReportedValue::HarnessDefault => "Harness default".to_owned(); crate::reducer::ReportedValue::Value { value } => capitalized(value); };
            }
            self.effort.as_deref().map_or_else(|| choose! { self.effort_reported == Some(true) => "Harness default"; "Not reported" }.to_owned(), capitalized)
        }
        #[must_use] pub fn supports_models(&self) -> bool => "The harness has a runner-owned model picker." { listed(MODEL_HARNESSES, &canonical_harness(self.harness.as_deref())) }
        #[must_use] pub fn supports_steering(&self) -> bool => "A message sent mid-turn steers the running turn." { listed(STEERING_HARNESSES, &canonical_harness(self.harness.as_deref())) }
        #[must_use] pub fn supports_effort(&self) -> bool => "The wrapper forwards reasoning-effort changes." { matches!(self.wrapper.as_deref(), Some("codex-native-ui" | "claude-code-native-ui")) }
        #[must_use] pub fn efforts(&self, model: Option<&str>) -> Vec<String> => "The efforts selectable with `model`." {
            if !self.supports_effort() { return Vec::new(); }
            let option = model.map_or_else(|| self.models.iter().find(|c| c.is_default == Some(true)), |m| self.models.iter().find(|c| c.matches(Some(m))));
            if let Some(values) = option.and_then(|c| c.supported_reasoning_efforts.as_ref()) {
                let mut out = Vec::new();
                for v in values { if !out.contains(&v.reasoning_effort) { out.push(v.reasoning_effort.clone()); } }
                return out;
            }
            if self.wrapper.as_deref() == Some("claude-code-native-ui") { return CLAUDE_EFFORTS.iter().map(|&e| e.to_owned()).collect(); }
            Vec::new()
        }
        #[must_use] pub fn same_selection(&self, other: &Self) -> bool => "Whether the selection-relevant fields equal `other`'s." {
            self.agent_id == other.agent_id && self.harness == other.harness && self.wrapper == other.wrapper && self.model_override == other.model_override
                && (uses_harness_model_report(self.harness.as_deref(), self.wrapper.as_deref()) || self.base_model == other.base_model)
                && self.effort == other.effort && self.routing_mode == other.routing_mode && self.host_id == other.host_id
        }
        #[must_use] pub fn to_value(&self) -> Value => "The saved (camelCase) encoding." {
            let mut o = Map::new();
            for (k, v) in [("agentID", &self.agent_id), ("harness", &self.harness), ("wrapper", &self.wrapper), ("modelOverride", &self.model_override), ("baseModel", &self.base_model), ("effort", &self.effort), ("hostID", &self.host_id), ("parentID", &self.parent_id), ("routingMode", &self.routing_mode), ("approvalMode", &self.approval_mode), ("gitBranch", &self.git_branch)] {
                put_opt(&mut o, k, v.clone().map(Value::String));
            }
            if let Some(obs) = &self.reported_reasoning_effort {
                o.insert("reportedReasoningEffort".into(), choose! { obs.is_reported() => serde_json::json!({"value": obs.value()}); Value::Null });
            }
            for (k, v) in [("modelReported", self.model_reported), ("effortReported", self.effort_reported), ("hostOnline", self.host_online), ("runnerOnline", self.runner_online), ("runnerBound", self.runner_bound), ("hostResumable", self.host_resumable), ("inferenceConfigured", self.inference_configured), ("sandboxLaunching", self.sandbox_launching)] {
                put_opt(&mut o, k, v.map(Value::Bool));
            }
            o.insert("models".into(), Value::Array(self.models.iter().map(ModelChoice::to_value).collect()));
            put_opt(&mut o, "sandboxLaunch", self.sandbox_launch.as_ref().map(SandboxLaunch::to_value));
            Value::Object(o)
        }
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes [`Self::to_value`]'s encoding.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "configuration")?;
            let reported_reasoning_effort = o.get("reportedReasoningEffort").map(|raw| {
                let field = serde_json::from_value(raw.clone()).map_err(|e| format!("reportedReasoningEffort: {e}"))?;
                Ok::<_, String>(crate::reducer::ReportedValue::observation(&field).unwrap_or_default())
            }).transpose()?;
            let models = opt_array(o, "models")?.map(|vs| vs.iter().map(ModelChoice::from_value).collect()).transpose()?.unwrap_or_default();
            let sandbox_launch = lut! { o.get("sandboxLaunch"); None | Some(Value::Null) => None; Some(l) => SandboxLaunch::from_value(l)?.and_then(SandboxLaunch::unfinished); };
            Ok(build! { Self {
                agent_id: opt_str(o, "agentID")?, harness: opt_str(o, "harness")?, wrapper: opt_str(o, "wrapper")?,
                model_override: opt_str(o, "modelOverride")?, base_model: opt_str(o, "baseModel")?, effort: opt_str(o, "effort")?,
                model_reported: opt_bool(o, "modelReported")?, effort_reported: opt_bool(o, "effortReported")?,
                reported_reasoning_effort, models, host_id: opt_str(o, "hostID")?, host_online: opt_bool(o, "hostOnline")?,
                runner_online: opt_bool(o, "runnerOnline")?, runner_bound: opt_bool(o, "runnerBound")?,
                host_resumable: opt_bool(o, "hostResumable")?, parent_id: opt_str(o, "parentID")?,
                routing_mode: opt_str(o, "routingMode")?, approval_mode: opt_str(o, "approvalMode")?,
                git_branch: opt_str(o, "gitBranch")?, inference_configured: opt_bool(o, "inferenceConfigured")?,
                sandbox_launching: opt_bool(o, "sandboxLaunching")?, sandbox_launch,
            } })
        }
    }
}
pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum ConfigurationError {
        #[error("Settings changed elsewhere. Review the current settings before applying your choices.")] ChangedElsewhere,
        #[error("{0}")] Unavailable(String)
    }
}
pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ConfigurationEdit {
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub model_selected: bool,
        #[cfg_attr(feature = "uniffi", uniffi(default = false))] pub effort_selected: bool,
        pub baseline: SessionConfiguration, pub model: Option<String>, pub effort: Option<String>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct HarnessChoice {
        pub id: String, pub name: String, pub harness: Option<String>, pub builtin: Option<bool>,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub title: String,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub preserves_history: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ConfigurationHost { pub host_id: String, pub name: String, pub status: String, pub configured_harnesses: Option<BTreeMap<String, HarnessReadiness>> }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct ConfigurationCatalog { pub agents: Vec<HarnessChoice>, pub host: Option<ConfigurationHost>, pub model_options: Vec<ModelChoice>, pub model_options_error: Option<String>, pub model_options_identity: Option<SessionConfiguration> }
}
impl ConfigurationEdit {
    methods! {
        #[must_use] pub fn new(baseline: SessionConfiguration) -> Self => "An edit with no changes." { build! { Self { model: baseline.model_override.clone(), model_selected: false, effort_selected: false, effort: baseline.effort.clone(), baseline } } }
        #[must_use] pub fn has_changes(&self) -> bool => "Whether the edit differs from its baseline." { self.changes_model() || self.changes_effort() }
        #[must_use] pub fn changes_effort(&self) -> bool => "A terminal may have changed its effort since the last explicit request." {
            self.effort != self.baseline.effort || (self.effort_selected && self.baseline.reported_reasoning_effort.as_ref().is_some_and(|r| !r.is_reported() || r.value() != self.effort.as_deref()))
        }
        #[must_use] pub fn changes_model(&self) -> bool => "Whether to send a model request." {
            if self.model != self.baseline.model_override { return true; }
            self.model_selected && uses_harness_model_report(self.baseline.harness.as_deref(), self.baseline.wrapper.as_deref()) && lut! { (self.model.as_deref(), self.baseline.base_model.as_deref());
                (Some(req), Some(rep)) => req != rep && !reported_model_option(&self.baseline.models, rep, |r| (&r.id, r.model.as_deref())).and_then(|i| self.baseline.models.get(i)).is_some_and(|r| r.matches(Some(req)));
                _ => true;
            }
        }
        pub fn select_model(&mut self, model: Option<String>) => "Chooses `model`, clearing the effort only when the new model does not support it." {
            self.model_selected = true;
            if let Some(effort) = &self.effort && !self.baseline.efforts(model.as_deref()).contains(effort) { self.effort = None; }
            self.model = model;
        }
        pub fn validate(&self, current: &SessionConfiguration) -> Result<(), ConfigurationError> => "Checks the edit against `current`.\n# Errors\n[`ConfigurationError::ChangedElsewhere`] or [`ConfigurationError::Unavailable`]." {
            if !self.baseline.same_selection(current) { return Err(ConfigurationError::ChangedElsewhere); }
            let model_changed = self.changes_model();
            if model_changed && !(current.supports_models() && current.routing_mode.as_deref() != Some("on") && !current.models.is_empty() && self.model.as_deref().is_none_or(|m| current.models.iter().any(|c| c.matches(Some(m)) && c.hidden != Some(true)))) {
                return Err(ConfigurationError::Unavailable("This model is not currently advertised by the runner.".to_owned()));
            }
            if (self.changes_effort() || (model_changed && self.effort.is_some())) && !(current.supports_effort() && self.effort.as_ref().is_none_or(|e| current.efforts(self.model.as_deref()).contains(e))) {
                return Err(ConfigurationError::Unavailable("This reasoning level is not supported by the selected model.".to_owned()));
            }
            Ok(())
        }
    }
}
impl HarnessChoice {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one agent row.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "agent")?;
            let harness = opt_str(o, "harness")?;
            let title = harness_label(harness.as_deref());
            let preserves_history = listed(HISTORY_HARNESSES, &canonical_harness(harness.as_deref()));
            Ok(build! { Self { id: req_str(o, "id")?, name: opt_str(o, "name")?.unwrap_or_default(), harness, builtin: opt_bool(o, "builtin")?, title, preserves_history } })
        }
        #[must_use] pub fn title(&self) -> String => "The harness display label." { harness_label(self.harness.as_deref()) }
        #[must_use] pub fn preserves_history(&self) -> bool => "Whether the target harness keeps history through an in-place switch." { listed(HISTORY_HARNESSES, &canonical_harness(self.harness.as_deref())) }
    }
}
impl ConfigurationHost {
    methods! {
        pub fn from_value(value: &Value) -> Result<Self, String> => "Decodes one host row.\n# Errors\nA description of the first field with the wrong shape." {
            let o = as_object(value, "host")?;
            Ok(build! { Self { host_id: req_str(o, "host_id")?, name: req_str(o, "name")?, status: req_str(o, "status")?, configured_harnesses: crate::creation::configured_harnesses(o)? } })
        }
    }
}
impl ConfigurationCatalog {
    methods! {
        #[must_use] pub fn configuration_by_adding_model_options(&self, current: &SessionConfiguration) -> SessionConfiguration => "`current` with the host preview as its models." {
            let mut enriched = current.clone();
            if current.models.is_empty() && self.model_options_identity.as_ref().is_some_and(|id| id.same_selection(current)) { enriched.models.clone_from(&self.model_options); }
            enriched
        }
        #[must_use] pub fn unavailable_reason(&self, target: &HarnessChoice, current: &SessionConfiguration) -> Option<String> => "Why the session cannot switch to `target` in place, or `None` when it can." {
            let reason = |t: &str| Some(t.to_owned());
            let same = target.harness.is_some() && canonical_harness(target.harness.as_deref()) == canonical_harness(current.harness.as_deref());
            if current.agent_id.as_deref() == Some(target.id.as_str()) || same { return reason("Current harness"); }
            if current.parent_id.is_some() { return reason("Child sessions cannot switch harness."); }
            if target.builtin != Some(true) { return reason("Only built-in agents can be selected here."); }
            if !target.preserves_history() { return reason("This target cannot preserve history during an in-place switch."); }
            let Some(host) = self.host.as_ref().filter(|h| Some(h.host_id.as_str()) == current.host_id.as_deref() && h.status == "online") else { return reason("The session's host must be online."); };
            let readiness = target.harness.as_deref().and_then(|h| { let hs = host.configured_harnesses.as_ref()?; hs.get(&canonical_harness(Some(h))).or_else(|| hs.get(h)).copied() });
            lut! { readiness; None => reason("Host readiness has not been reported."); Some(HarnessReadiness::Ready) => None; Some(HarnessReadiness::NeedsAuthentication) => needs_authentication_reason(target.harness.as_deref()); Some(_) => reason("This harness is not configured on the host."); }
        }
    }
}

#[cfg(test)]
#[path = "session_tests.rs"]
mod tests;
