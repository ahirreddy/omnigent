//! Session configuration records, menu helpers, and configuration writes.

use omnigent_core::config::approval as approval_core;
pub use omnigent_core::config::approval::{ApprovalModeOption, ApprovalRisk};
use omnigent_core::config::session as core;
pub use omnigent_core::config::session::ReasoningChoice;
pub use omnigent_core::creation::HarnessReadiness;

use crate::client::ClientCore;
use crate::creation::SandboxLaunch;
use crate::macros::{bidi_struct_from, export_fns, ffi_records, session_methods};
use crate::sessions::SessionSummary;
use crate::transcript::ReportedValue;

ffi_records! {
    /// One model-picker row.
    pub struct ModelChoice {
        id: String, model: Option<String>, display_name: Option<String>,
        description: Option<String>, hidden: Option<bool>, is_default: Option<bool>,
        default_reasoning_effort: Option<String>,
        supported_reasoning_efforts: Option<Vec<ReasoningChoice>>,
        #[uniffi(default)] title: String,
        #[uniffi(default)] value: String,
    }
    /// How one session runs as last reported.
    pub struct SessionConfiguration {
        agent_id: Option<String>, harness: Option<String>, wrapper: Option<String>,
        model_override: Option<String>, base_model: Option<String>, effort: Option<String>,
        model_reported: Option<bool>, effort_reported: Option<bool>,
        #[uniffi(default = None)] reported_reasoning_effort: Option<ReportedValue>,
        models: Vec<ModelChoice>, host_id: Option<String>, host_online: Option<bool>,
        runner_online: Option<bool>, runner_bound: Option<bool>, host_resumable: Option<bool>,
        parent_id: Option<String>, routing_mode: Option<String>,
        #[uniffi(default)] approval_mode: Option<String>,
        #[uniffi(default)] git_branch: Option<String>,
        #[uniffi(default)] sandbox_launching: Option<bool>,
        #[uniffi(default)] sandbox_launch: Option<SandboxLaunch>,
        #[uniffi(default)] inference_configured: Option<bool>,
    }
    /// Pending model and effort choices relative to a baseline configuration.
    [Clone, PartialEq, Eq]
    pub struct ConfigurationEdit {
        #[uniffi(default = false)] model_selected: bool,
        #[uniffi(default = false)] effort_selected: bool,
        baseline: SessionConfiguration, model: Option<String>, effort: Option<String>,
    }
    /// Built-in agent a session may switch to.
    pub struct HarnessChoice {
        id: String, name: String, harness: Option<String>, builtin: Option<bool>,
        #[uniffi(default)] title: String,
        #[uniffi(default)] preserves_history: bool,
    }
    /// One harness's readiness on a host.
    pub struct HarnessStatus { harness: String, readiness: HarnessReadiness }
    /// A session's host from `GET /v1/hosts`.
    pub struct ConfigurationHost {
        host_id: String, name: String, status: String,
        configured_harnesses: Option<Vec<HarnessStatus>>,
    }
    /// Switch targets, host state, and previewed models for a session.
    [Clone, PartialEq, Eq]
    pub struct ConfigurationCatalog {
        agents: Vec<HarnessChoice>, host: Option<ConfigurationHost>,
        model_options: Vec<ModelChoice>, model_options_error: Option<String>,
        model_options_identity: Option<SessionConfiguration>,
    }
    /// Display labels derived from a configuration.
    pub struct ConfigurationLabels {
        harness: String, model: String, effort: String, identity: String,
    }
    /// Approval modes and selection for a session or launch menu.
    pub struct ApprovalModeMenu {
        harness: String, options: Vec<ApprovalModeOption>,
        selected: Option<String>, next: Option<String>,
    }
}

bidi_struct_from! {
    core::ModelChoice, ModelChoice {
        same: [
            id, model, display_name, description, hidden, is_default,
            default_reasoning_effort, supported_reasoning_efforts,
        ],
        pre_b(choice): { title: choice.title().to_owned(), value: choice.value().to_owned() },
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
        pre_b(choice): { title: choice.title(), preserves_history: choice.preserves_history() },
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

export_fns! {
    /// Finds the displayed picker row index matching a terminal model report.
    fn reported_model_option_index(
        report: String,
        ids: Vec<String>,
        models: Vec<Option<String>>,
    ) -> Option<u64> => {
        let rows: Vec<_> = ids.iter().zip(&models).collect();
        core::reported_model_option(&rows, &report, |(id, model)| (id.as_str(), model.as_deref()))
            .map(|index| u64::try_from(index).unwrap_or(u64::MAX))
    };
    /// Returns whether the session's terminal supplies the model shown in chat.
    fn uses_harness_model_report(harness: Option<String>, wrapper: Option<String>) -> bool
        => core::uses_harness_model_report(harness.as_deref(), wrapper.as_deref());
    /// Returns display labels for `configuration`.
    fn configuration_labels(configuration: SessionConfiguration) -> ConfigurationLabels => {
        let configuration = core::SessionConfiguration::from(configuration);
        ConfigurationLabels {
            harness: configuration.harness_label(),
            model: configuration.model_label(),
            effort: configuration.effort_label(),
            identity: configuration.identity_label(),
        }
    };
    /// Returns selectable reasoning efforts for `model`.
    fn configuration_efforts(
        configuration: SessionConfiguration,
        model: Option<String>,
    ) -> Vec<String> => core::SessionConfiguration::from(configuration).efforts(model.as_deref());
    /// Returns whether the harness has a runner-owned model picker.
    fn configuration_supports_models(configuration: SessionConfiguration) -> bool
        => core::SessionConfiguration::from(configuration).supports_models();
    /// Returns whether mid-turn messages steer the running turn.
    fn configuration_supports_steering(configuration: SessionConfiguration) -> bool
        => core::SessionConfiguration::from(configuration).supports_steering();
    /// Returns whether the wrapper forwards reasoning-effort changes.
    fn configuration_supports_effort(configuration: SessionConfiguration) -> bool
        => core::SessionConfiguration::from(configuration).supports_effort();
    /// Returns why a message cannot run now, if unavailable.
    fn execution_unavailable_reason(configuration: SessionConfiguration) -> Option<String> => {
        core::SessionConfiguration::from(configuration)
            .execution_unavailable_reason()
            .map(str::to_owned)
    };
    /// Creates an empty edit against `baseline`.
    fn configuration_edit(baseline: SessionConfiguration) -> ConfigurationEdit
        => core::ConfigurationEdit::new(baseline.into()).into();
    /// Updates `edit` with `model`, preserving effort only when still supported.
    fn configuration_select_model(
        edit: ConfigurationEdit,
        model: Option<String>,
    ) -> ConfigurationEdit => {
        let mut edit = core::ConfigurationEdit::from(edit);
        edit.select_model(model);
        edit.into()
    };
    /// Merges previewed host model options into `current` when appropriate.
    fn configuration_with_catalog_models(
        catalog: ConfigurationCatalog,
        current: SessionConfiguration,
    ) -> SessionConfiguration => core::ConfigurationCatalog::from(catalog)
        .configuration_by_adding_model_options(&current.into())
        .into();
    /// Returns why `current` cannot switch in place to `target`, if unavailable.
    fn harness_switch_unavailable_reason(
        catalog: ConfigurationCatalog,
        target: HarnessChoice,
        current: SessionConfiguration,
    ) -> Option<String> => core::ConfigurationCatalog::from(catalog)
        .unavailable_reason(&target.into(), &current.into());
    /// Returns the live approval-mode menu for `configuration`.
    fn approval_mode_menu(configuration: SessionConfiguration) -> Option<ApprovalModeMenu> => {
        let menu = approval_core::approval_mode_menu(&core::SessionConfiguration::from(configuration))?;
        let next = menu.next().map(|option| option.value.clone());
        Some(ApprovalModeMenu {
            harness: menu.harness,
            options: menu.options,
            selected: menu.selected,
            next,
        })
    };
    /// Returns the launch approval-mode menu for `wrapper`.
    fn launch_approval_mode_menu(wrapper: Option<String>) -> Option<ApprovalModeMenu> => {
        let menu = approval_core::launch_approval_mode_menu(wrapper.as_deref())?;
        Some(ApprovalModeMenu {
            harness: menu.harness,
            options: menu.options,
            selected: menu.selected,
            next: None,
        })
    };
}

session_methods! {
    /// Reads a fresh summary with configuration for `session_id`.
    fwd configuration_snapshot(session_id: String = r) -> SessionSummary => into;
    /// Reads switch targets and host model preview for `session_id`.
    fwd configuration_catalog(session_id: String = r) -> ConfigurationCatalog => into;
    /// Applies `edit` to `session_id`.
    async fn apply_configuration(session_id: String, edit: ConfigurationEdit) -> SessionSummary
        => into |s| s.apply_configuration(&edit.into(), &session_id);
    /// Switches `session_id` in place to built-in agent `target_id`.
    async fn switch_harness(
        session_id: String,
        target_id: String,
        baseline: SessionConfiguration,
    ) -> SessionSummary => into |s| s.switch_harness(&target_id, &baseline.into(), &session_id);
    /// Switches `session_id`'s live approval mode to `value`.
    async fn set_approval_mode(session_id: String, value: String) -> SessionSummary
        => into |s| s.set_approval_mode(&value, &session_id);
}
