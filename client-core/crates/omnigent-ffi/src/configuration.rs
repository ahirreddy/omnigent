//! Session configuration records, menu helpers, and configuration writes.

use omnigent_core::config::approval as approval_core;
pub use omnigent_core::config::approval::{ApprovalModeOption, ApprovalRisk};
use omnigent_core::config::session as core;
pub use omnigent_core::config::session::ReasoningChoice;
pub use omnigent_core::creation::HarnessReadiness;

use crate::client::ClientCore;
use crate::creation::SandboxLaunch;
use crate::macros::{
    bidi_struct_from, entry_pairs, export_fns, ffi_records, session_methods, u64_of,
};
use crate::sessions::SessionSummary;
use crate::transcript::ReportedValue;

ffi_records! {
    pub struct ModelChoice {
        id: String, model: Option<String>, display_name: Option<String>,
        description: Option<String>, hidden: Option<bool>, is_default: Option<bool>,
        default_reasoning_effort: Option<String>,
        supported_reasoning_efforts: Option<Vec<ReasoningChoice>>, ?title: String, ?value: String,
    }
    pub struct SessionConfiguration {
        agent_id: Option<String>, harness: Option<String>, wrapper: Option<String>,
        model_override: Option<String>, base_model: Option<String>, effort: Option<String>,
        model_reported: Option<bool>, effort_reported: Option<bool>,
        #[uniffi(default = None)] reported_reasoning_effort: Option<ReportedValue>,
        models: Vec<ModelChoice>, host_id: Option<String>, host_online: Option<bool>,
        runner_online: Option<bool>, runner_bound: Option<bool>, host_resumable: Option<bool>,
        parent_id: Option<String>, routing_mode: Option<String>, ?approval_mode: Option<String>,
        ?git_branch: Option<String>, ?sandbox_launching: Option<bool>,
        ?sandbox_launch: Option<SandboxLaunch>, ?inference_configured: Option<bool>,
    }
    [Clone, PartialEq, Eq]
    pub struct ConfigurationEdit {
        #[uniffi(default = false)] model_selected: bool,
        #[uniffi(default = false)] effort_selected: bool,
        baseline: SessionConfiguration, model: Option<String>, effort: Option<String>,
    }
    pub struct HarnessChoice {
        id: String, name: String, harness: Option<String>, builtin: Option<bool>,
        ?title: String, ?preserves_history: bool,
    }
    pub struct HarnessStatus { harness: String, readiness: HarnessReadiness }
    pub struct ConfigurationHost {
        host_id: String, name: String, status: String,
        configured_harnesses: Option<Vec<HarnessStatus>>,
    }
    [Clone, PartialEq, Eq]
    pub struct ConfigurationCatalog {
        agents: Vec<HarnessChoice>, host: Option<ConfigurationHost>,
        model_options: Vec<ModelChoice>, model_options_error: Option<String>,
        model_options_identity: Option<SessionConfiguration>,
    }
    pub struct ConfigurationLabels { harness: String, model: String, effort: String, identity: String }
    pub struct ApprovalModeMenu {
        harness: String, options: Vec<ApprovalModeOption>,
        selected: Option<String>, next: Option<String>,
    }
}

entry_pairs! {
    pub(crate) (harness_statuses, harness_map): HarnessReadiness => HarnessStatus { harness, readiness };
}

bidi_struct_from!(core::ModelChoice, ModelChoice {
    same: [
        id, model, display_name, description, hidden, is_default,
        default_reasoning_effort, supported_reasoning_efforts,
    ],
    pre_b(c): { title: c.title().to_owned(), value: c.value().to_owned() },
});
bidi_struct_from!(
    core::SessionConfiguration,
    SessionConfiguration {
        same: [
            agent_id,
            harness,
            wrapper,
            model_override,
            base_model,
            effort,
            model_reported,
            effort_reported,
            reported_reasoning_effort,
            host_id,
            host_online,
            runner_online,
            runner_bound,
            host_resumable,
            parent_id,
            routing_mode,
            approval_mode,
            git_branch,
            sandbox_launching,
            sandbox_launch,
            inference_configured,
        ],
        vec_into: [models],
    }
);
bidi_struct_from!(
    core::ConfigurationEdit,
    ConfigurationEdit {
        same: [model_selected, effort_selected, model, effort],
        into: [baseline],
    }
);
bidi_struct_from!(core::HarnessChoice, HarnessChoice {
    same: [id, name, harness, builtin],
    pre_b(c): { title: c.title(), preserves_history: c.preserves_history() },
});
bidi_struct_from!(core::ConfigurationHost, ConfigurationHost {
    same: [host_id, name, status],
    to_b(h): { configured_harnesses: h.configured_harnesses.map(harness_statuses) },
    to_a(h): { configured_harnesses: h.configured_harnesses.map(harness_map) },
});
bidi_struct_from!(
    core::ConfigurationCatalog,
    ConfigurationCatalog {
        same: [model_options_error],
        opt_into: [host, model_options_identity],
        vec_into: [agents, model_options],
    }
);

pub(crate) fn launch_approval_menu(wrapper: Option<&str>) -> Option<ApprovalModeMenu> {
    let m = approval_core::launch_approval_mode_menu(wrapper)?;
    Some(ApprovalModeMenu {
        harness: m.harness,
        options: m.options,
        selected: m.selected,
        next: None,
    })
}

export_fns! {
    fn reported_model_option_index(report: String, ids: Vec<String>, models: Vec<Option<String>>) -> Option<u64> => {
        let rows: Vec<_> = ids.iter().zip(&models).collect();
        core::reported_model_option(&rows, &report, |(id, m)| (id.as_str(), m.as_deref())).map(u64_of)
    };
    fn uses_harness_model_report(harness: Option<String>, wrapper: Option<String>) -> bool
        => core::uses_harness_model_report(harness.as_deref(), wrapper.as_deref());
    fn configuration_labels(configuration: SessionConfiguration) -> ConfigurationLabels => {
        let c = core::SessionConfiguration::from(configuration);
        ConfigurationLabels { harness: c.harness_label(), model: c.model_label(), effort: c.effort_label(), identity: c.identity_label() }
    };
    fn configuration_efforts(configuration: SessionConfiguration, model: Option<String>) -> Vec<String>
        => core::SessionConfiguration::from(configuration).efforts(model.as_deref());
    fn configuration_supports_models(configuration: SessionConfiguration) -> bool
        => core::SessionConfiguration::from(configuration).supports_models();
    fn configuration_supports_effort(configuration: SessionConfiguration) -> bool
        => core::SessionConfiguration::from(configuration).supports_effort();
    fn execution_unavailable_reason(configuration: SessionConfiguration) -> Option<String>
        => core::SessionConfiguration::from(configuration).execution_unavailable_reason().map(str::to_owned);
    fn configuration_edit(baseline: SessionConfiguration) -> ConfigurationEdit
        => core::ConfigurationEdit::new(baseline.into()).into();
    fn configuration_select_model(edit: ConfigurationEdit, model: Option<String>) -> ConfigurationEdit => {
        let mut edit = core::ConfigurationEdit::from(edit);
        edit.select_model(model);
        edit.into()
    };
    fn configuration_with_catalog_models(catalog: ConfigurationCatalog, current: SessionConfiguration) -> SessionConfiguration
        => core::ConfigurationCatalog::from(catalog).configuration_by_adding_model_options(&current.into()).into();
    fn harness_switch_unavailable_reason(catalog: ConfigurationCatalog, target: HarnessChoice, current: SessionConfiguration) -> Option<String>
        => core::ConfigurationCatalog::from(catalog).unavailable_reason(&target.into(), &current.into());
    fn approval_mode_menu(configuration: SessionConfiguration) -> Option<ApprovalModeMenu> => {
        let m = approval_core::approval_mode_menu(&core::SessionConfiguration::from(configuration))?;
        let next = m.next().map(|o| o.value.clone());
        Some(ApprovalModeMenu { harness: m.harness, options: m.options, selected: m.selected, next })
    };
}

session_methods! {
    fwd configuration_snapshot(session_id: String = r) -> SessionSummary => into;
    fwd configuration_catalog(session_id: String = r) -> ConfigurationCatalog => into;
    async fn apply_configuration(session_id: String, edit: ConfigurationEdit) -> SessionSummary
        => into |s| s.apply_configuration(&edit.into(), &session_id);
    async fn switch_harness(session_id: String, target_id: String, baseline: SessionConfiguration) -> SessionSummary
        => into |s| s.switch_harness(&target_id, &baseline.into(), &session_id);
    async fn set_approval_mode(session_id: String, value: String) -> SessionSummary
        => into |s| s.set_approval_mode(&value, &session_id);
}
