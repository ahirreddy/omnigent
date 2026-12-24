//! Session configuration: harness, model and reasoning effort.
//!
//! Records, and the pure rules the composer's menus use. The REST calls are
//! [`crate::client::ClientCore`] methods; the rules are `omnigent_core::config::session`'s.

use omnigent_core::config::approval as approval_core;
pub use omnigent_core::config::approval::{ApprovalModeOption, ApprovalRisk};
use omnigent_core::config::session as core;
pub use omnigent_core::config::session::ReasoningChoice;
pub use omnigent_core::creation::HarnessReadiness;

use crate::client::ClientCore;
use crate::macros::{bidi_struct_from, session_methods};
use crate::sandbox::SandboxLaunch;
use crate::sessions::SessionSummary;

/// One model-picker row (a session's `model_options`, or a host's model preview).
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ModelChoice {
    /// Option id.
    pub id: String,
    /// Provider model name; the wire value when present.
    pub model: Option<String>,
    /// Display name.
    pub display_name: Option<String>,
    /// Description.
    pub description: Option<String>,
    /// Hidden from the picker.
    pub hidden: Option<bool>,
    /// The runner's default model.
    pub is_default: Option<bool>,
    /// Default reasoning effort.
    pub default_reasoning_effort: Option<String>,
    /// Supported efforts. `None` (not reported) differs from `[]` (none supported).
    pub supported_reasoning_efforts: Option<Vec<ReasoningChoice>>,
    /// The picker title: display name, else model, else id.
    #[uniffi(default)]
    pub title: String,
    /// The value sent as `model_override` and in a creation request: the model, else the id.
    #[uniffi(default)]
    pub value: String,
}

/// How one session runs, as last reported. `Option<bool>` flags are tri-state: `None` is "not
/// reported", never proof either way.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct SessionConfiguration {
    /// Bound agent id.
    pub agent_id: Option<String>,
    /// Harness as sent.
    pub harness: Option<String>,
    /// `omnigent.wrapper` label.
    pub wrapper: Option<String>,
    /// Per-session model override.
    pub model_override: Option<String>,
    /// The model the session is actually on (`llm_model`).
    pub base_model: Option<String>,
    /// Reasoning effort.
    pub effort: Option<String>,
    /// `model_override` was reported (as a value or `null`).
    pub model_reported: Option<bool>,
    /// `reasoning_effort` was reported (as a value or `null`).
    pub effort_reported: Option<bool>,
    /// The bound harness observation, absent on older servers.
    #[uniffi(default = None)]
    pub reported_reasoning_effort: Option<crate::transcript::ReportedValue>,
    /// Model-picker rows reported by the runner.
    pub models: Vec<ModelChoice>,
    /// Launching host.
    pub host_id: Option<String>,
    /// Host tunnel liveness.
    pub host_online: Option<bool>,
    /// Runner liveness.
    pub runner_online: Option<bool>,
    /// A runner is bound.
    pub runner_bound: Option<bool>,
    /// A dormant host can be woken.
    pub host_resumable: Option<bool>,
    /// Parent of a sub-agent session.
    pub parent_id: Option<String>,
    /// Cost-control (smart routing) mode override.
    pub routing_mode: Option<String>,
    /// The live approval mode's wire value; `None` when not reported.
    #[uniffi(default)]
    pub approval_mode: Option<String>,
    /// The workspace's git branch.
    #[uniffi(default)]
    pub git_branch: Option<String>,
    /// A managed sandbox is still starting for the session, which has no host until it is up.
    #[uniffi(default)]
    pub sandbox_launching: Option<bool>,
    /// The sandbox launch the last session read reported: under way, waiting or failed.
    #[uniffi(default)]
    pub sandbox_launch: Option<SandboxLaunch>,
    /// The session already has inference settings for a sandbox fork.
    #[uniffi(default)]
    pub inference_configured: Option<bool>,
}

/// A pending model and effort choice against the configuration it started from.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ConfigurationEdit {
    /// Whether the edit explicitly selects a model.
    #[uniffi(default = false)]
    pub model_selected: bool,
    /// The user explicitly chose an effort in this edit.
    #[uniffi(default = false)]
    pub effort_selected: bool,
    /// The configuration the edit started from.
    pub baseline: SessionConfiguration,
    /// The chosen model override; `None` resets to the harness default.
    pub model: Option<String>,
    /// The chosen effort; `None` resets to the harness default.
    pub effort: Option<String>,
}

/// A built-in agent a session may switch to.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct HarnessChoice {
    /// Agent id.
    pub id: String,
    /// Display name.
    pub name: String,
    /// Harness as sent.
    pub harness: Option<String>,
    /// Built-in agent.
    pub builtin: Option<bool>,
    /// The harness display label.
    #[uniffi(default)]
    pub title: String,
    /// The harness keeps the conversation history through an in-place switch.
    #[uniffi(default)]
    pub preserves_history: bool,
}

/// One harness's readiness on a host.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct HarnessStatus {
    /// The harness id as the host reported it.
    pub harness: String,
    /// Its readiness.
    pub readiness: HarnessReadiness,
}

/// A session's host, as `GET /v1/hosts` reports it.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ConfigurationHost {
    /// Host id.
    pub host_id: String,
    /// Display name.
    pub name: String,
    /// `online`, `offline`, ...
    pub status: String,
    /// Per-harness readiness, when reported, by harness id.
    pub configured_harnesses: Option<Vec<HarnessStatus>>,
}

/// What a session's settings can offer: switch targets, the host, and the host's model preview
/// when the runner reported none.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ConfigurationCatalog {
    /// Built-in agents, de-duplicated by id.
    pub agents: Vec<HarnessChoice>,
    /// The session's host, when the inventory lists it.
    pub host: Option<ConfigurationHost>,
    /// The host's model preview for the session's harness.
    pub model_options: Vec<ModelChoice>,
    /// Why the host preview failed, when it did; the harness catalog is still usable.
    pub model_options_error: Option<String>,
    /// The configuration the preview was fetched for.
    pub model_options_identity: Option<SessionConfiguration>,
}

/// The display labels of a configuration.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ConfigurationLabels {
    /// The harness, for example `Codex`.
    pub harness: String,
    /// The model, `Harness default`, `Smart routing` or `Model not reported`.
    pub model: String,
    /// The effort, `Harness default` or `Not reported`.
    pub effort: String,
    /// `"<harness> · <model>"`.
    pub identity: String,
}

bidi_struct_from! {
    core::ModelChoice, ModelChoice {
        same: [
            id, model, display_name, description, hidden, is_default,
            default_reasoning_effort, supported_reasoning_efforts,
        ],
        pre_b(choice): {
            title: choice.title().to_owned(),
            value: choice.value().to_owned(),
        },
    }
}

bidi_struct_from! {
    core::SessionConfiguration, SessionConfiguration {
        same: [
            agent_id, harness, wrapper, model_override, base_model, effort,
            model_reported, effort_reported, reported_reasoning_effort, host_id,
            host_online, runner_online, runner_bound, host_resumable, parent_id,
            routing_mode, approval_mode, git_branch, sandbox_launching,
            sandbox_launch, inference_configured,
        ],
        vec_into: [models],
    }
}

bidi_struct_from! {
    core::ConfigurationEdit, ConfigurationEdit {
        same: [model_selected, effort_selected, model, effort],
        into: [baseline],
    }
}

bidi_struct_from! {
    core::HarnessChoice, HarnessChoice {
        same: [id, name, harness, builtin],
        pre_b(choice): {
            title: choice.title(),
            preserves_history: choice.preserves_history(),
        },
    }
}

type Harnesses = std::collections::BTreeMap<String, HarnessReadiness>;

pub(crate) fn harness_statuses(harnesses: Harnesses) -> Vec<HarnessStatus> {
    harnesses
        .into_iter()
        .map(|(harness, readiness)| HarnessStatus { harness, readiness })
        .collect()
}

pub(crate) fn harness_map(statuses: Vec<HarnessStatus>) -> Harnesses {
    statuses
        .into_iter()
        .map(|status| (status.harness, status.readiness))
        .collect()
}

bidi_struct_from! {
    core::ConfigurationHost, ConfigurationHost {
        same: [host_id, name, status],
        to_b(host): { configured_harnesses: host.configured_harnesses.map(harness_statuses) },
        to_a(host): { configured_harnesses: host.configured_harnesses.map(harness_map) },
    }
}

bidi_struct_from! {
    core::ConfigurationCatalog, ConfigurationCatalog {
        same: [model_options_error],
        opt_into: [host, model_options_identity],
        vec_into: [agents, model_options],
    }
}

/// Finds the displayed picker row for a terminal report, preserving its wire spelling.
#[must_use]
#[uniffi::export]
pub fn reported_model_option_index(
    report: String,
    ids: Vec<String>,
    models: Vec<Option<String>>,
) -> Option<u64> {
    let rows: Vec<_> = ids.iter().zip(&models).collect();
    core::reported_model_option(&rows, &report, |(id, model)| {
        (id.as_str(), model.as_deref())
    })
    .map(|index| u64::try_from(index).unwrap_or(u64::MAX))
}

/// Whether the session's terminal supplies the model shown in chat.
#[must_use]
#[uniffi::export]
pub fn uses_harness_model_report(harness: Option<String>, wrapper: Option<String>) -> bool {
    core::uses_harness_model_report(harness.as_deref(), wrapper.as_deref())
}

/// The display labels of `configuration`.
#[must_use]
#[uniffi::export]
pub fn configuration_labels(configuration: SessionConfiguration) -> ConfigurationLabels {
    let configuration = core::SessionConfiguration::from(configuration);
    ConfigurationLabels {
        harness: configuration.harness_label(),
        model: configuration.model_label(),
        effort: configuration.effort_label(),
        identity: configuration.identity_label(),
    }
}

/// The efforts selectable with `model` (`None`: the runner's default model). Empty when the
/// wrapper does not forward effort changes.
#[must_use]
#[uniffi::export]
pub fn configuration_efforts(
    configuration: SessionConfiguration,
    model: Option<String>,
) -> Vec<String> {
    core::SessionConfiguration::from(configuration).efforts(model.as_deref())
}

/// Whether the harness has a runner-owned model picker.
#[must_use]
#[uniffi::export]
pub fn configuration_supports_models(configuration: SessionConfiguration) -> bool {
    core::SessionConfiguration::from(configuration).supports_models()
}

/// Whether a message sent mid-turn steers the running turn (otherwise it waits for the turn).
#[must_use]
#[uniffi::export]
pub fn configuration_supports_steering(configuration: SessionConfiguration) -> bool {
    core::SessionConfiguration::from(configuration).supports_steering()
}

/// Whether the wrapper forwards reasoning-effort changes.
#[must_use]
#[uniffi::export]
pub fn configuration_supports_effort(configuration: SessionConfiguration) -> bool {
    core::SessionConfiguration::from(configuration).supports_effort()
}

/// Why a message cannot run now, or `None` when it can.
#[must_use]
#[uniffi::export]
pub fn execution_unavailable_reason(configuration: SessionConfiguration) -> Option<String> {
    core::SessionConfiguration::from(configuration)
        .execution_unavailable_reason()
        .map(str::to_owned)
}

/// An edit of `baseline` with no changes yet.
#[must_use]
#[uniffi::export]
pub fn configuration_edit(baseline: SessionConfiguration) -> ConfigurationEdit {
    core::ConfigurationEdit::new(baseline.into()).into()
}

/// `edit` with `model` chosen; the effort is cleared only when the new model does not support it.
#[must_use]
#[uniffi::export]
pub fn configuration_select_model(
    edit: ConfigurationEdit,
    model: Option<String>,
) -> ConfigurationEdit {
    let mut edit = core::ConfigurationEdit::from(edit);
    edit.select_model(model);
    edit.into()
}

/// `current` with the catalog's host model preview as its models, when the runner reported none
/// and the preview was fetched for this same selection.
#[must_use]
#[uniffi::export]
pub fn configuration_with_catalog_models(
    catalog: ConfigurationCatalog,
    current: SessionConfiguration,
) -> SessionConfiguration {
    core::ConfigurationCatalog::from(catalog)
        .configuration_by_adding_model_options(&current.into())
        .into()
}

/// Why the session cannot switch to `target` in place, or `None` when it can.
#[must_use]
#[uniffi::export]
pub fn harness_switch_unavailable_reason(
    catalog: ConfigurationCatalog,
    target: HarnessChoice,
    current: SessionConfiguration,
) -> Option<String> {
    core::ConfigurationCatalog::from(catalog).unavailable_reason(&target.into(), &current.into())
}

session_methods! {
    /// A fresh summary (with its configuration) of `session_id` for the settings menus. Also
    /// published as a `SessionListChanged` upsert.
    async fn configuration_snapshot(session_id: String) -> SessionSummary
        => into |s| s.configuration_snapshot(&session_id);
    /// What `session_id` may switch to, its host, and the host's model preview when the runner
    /// reported no models. A failed preview is in `model_options_error`.
    async fn configuration_catalog(session_id: String) -> ConfigurationCatalog
        => into |s| s.configuration_catalog(&session_id);
    /// Applies `edit` to `session_id`: the model first, then the effort, one `PATCH` each. Never
    /// retried; an unclear outcome is `delivery_uncertain`.
    async fn apply_configuration(session_id: String, edit: ConfigurationEdit) -> SessionSummary
        => into |s| s.apply_configuration(&edit.into(), &session_id);
    /// Switches `session_id` in place to the built-in agent `target_id`, keeping its history.
    /// `baseline` is the configuration the user saw.
    async fn switch_harness(
        session_id: String,
        target_id: String,
        baseline: SessionConfiguration,
    ) -> SessionSummary => into |s| s.switch_harness(&target_id, &baseline.into(), &session_id);
    /// Switches `session_id`'s live approval mode to `value`, also while a turn runs. Never retried.
    async fn set_approval_mode(session_id: String, value: String) -> SessionSummary
        => into |s| s.set_approval_mode(&value, &session_id);
}

/// A session's approval modes and the current one.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct ApprovalModeMenu {
    /// The harness display label, for example `Codex`.
    pub harness: String,
    /// The switchable modes in the harness's order, then the current mode when it is not
    /// switchable.
    pub options: Vec<ApprovalModeOption>,
    /// The current wire value; `None` when not reported.
    pub selected: Option<String>,
    /// The switchable mode after the current one (shift+tab); `None` when the current mode is
    /// unknown or not switchable.
    pub next: Option<String>,
}

/// The approval-mode menu for `configuration`, or `None` when its harness has no live switch.
#[must_use]
#[uniffi::export]
pub fn approval_mode_menu(configuration: SessionConfiguration) -> Option<ApprovalModeMenu> {
    let menu = approval_core::approval_mode_menu(&core::SessionConfiguration::from(configuration))?;
    let next = menu.next().map(|option| option.value.clone());
    Some(ApprovalModeMenu {
        harness: menu.harness,
        options: menu.options,
        selected: menu.selected,
        next,
    })
}

/// The approval modes a new session of `wrapper` can launch in, its default selected; `None`
/// when the harness takes no launch mode.
#[must_use]
#[uniffi::export]
pub fn launch_approval_mode_menu(wrapper: Option<String>) -> Option<ApprovalModeMenu> {
    let menu = approval_core::launch_approval_mode_menu(wrapper.as_deref())?;
    Some(ApprovalModeMenu {
        harness: menu.harness,
        options: menu.options,
        selected: menu.selected,
        next: None,
    })
}
