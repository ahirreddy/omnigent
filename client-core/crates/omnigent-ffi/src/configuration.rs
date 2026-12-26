//! Session configuration records, menu helpers, and configuration writes.

use omnigent_core::config::approval as approval_core;
pub use omnigent_core::config::approval::{ApprovalModeOption, ApprovalRisk};
use omnigent_core::config::session as core;
pub use omnigent_core::config::session::{
    ConfigurationEdit, HarnessChoice, ModelChoice, ReasoningChoice, SessionConfiguration,
};
pub use omnigent_core::creation::HarnessReadiness;

use crate::client::ClientCore;
use crate::macros::{
    bidi_struct_from, entry_pairs, export_fns, ffi_records, session_methods, u64_of,
};
use crate::sessions::SessionSummary;

ffi_records! {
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

bidi_struct_from! {
    core::ConfigurationHost, ConfigurationHost {
        same: [host_id, name, status],
        to_b(h): { configured_harnesses: h.configured_harnesses.map(harness_statuses) },
        to_a(h): { configured_harnesses: h.configured_harnesses.map(harness_map) },
    };
    core::ConfigurationCatalog, ConfigurationCatalog {
        same: [agents, model_options, model_options_error, model_options_identity], opt_into: [host],
    };
}

fn approval_menu(m: approval_core::ApprovalModeMenu, with_next: bool) -> ApprovalModeMenu {
    let next = with_next
        .then(|| m.next().map(|o| o.value.clone()))
        .flatten();
    ApprovalModeMenu {
        harness: m.harness,
        options: m.options,
        selected: m.selected,
        next,
    }
}

pub(crate) fn launch_approval_menu(wrapper: Option<&str>) -> Option<ApprovalModeMenu> {
    approval_core::launch_approval_mode_menu(wrapper).map(|m| approval_menu(m, false))
}

export_fns! {
    fn reported_model_option_index(report: String, ids: Vec<String>, models: Vec<Option<String>>) -> Option<u64> => {
        let rows: Vec<_> = ids.iter().zip(&models).collect();
        core::reported_model_option(&rows, &report, |(id, m)| (id.as_str(), m.as_deref())).map(u64_of)
    };
    fn uses_harness_model_report(harness: Option<String>, wrapper: Option<String>) -> bool
        => core::uses_harness_model_report(harness.as_deref(), wrapper.as_deref());
    fn configuration_labels(configuration: SessionConfiguration) -> ConfigurationLabels => ConfigurationLabels {
        harness: configuration.harness_label(), model: configuration.model_label(),
        effort: configuration.effort_label(), identity: configuration.identity_label(),
    };
    fn configuration_efforts(configuration: SessionConfiguration, model: Option<String>) -> Vec<String>
        => configuration.efforts(model.as_deref());
    fn configuration_supports_models(configuration: SessionConfiguration) -> bool
        => configuration.supports_models();
    fn configuration_supports_effort(configuration: SessionConfiguration) -> bool
        => configuration.supports_effort();
    fn execution_unavailable_reason(configuration: SessionConfiguration) -> Option<String>
        => configuration.execution_unavailable_reason().map(str::to_owned);
    fn configuration_edit(baseline: SessionConfiguration) -> ConfigurationEdit
        => ConfigurationEdit::new(baseline);
    fn configuration_select_model(edit: ConfigurationEdit, model: Option<String>) -> ConfigurationEdit => {
        let mut edit = edit;
        edit.select_model(model);
        edit
    };
    fn configuration_with_catalog_models(catalog: ConfigurationCatalog, current: SessionConfiguration) -> SessionConfiguration
        => core::ConfigurationCatalog::from(catalog).configuration_by_adding_model_options(&current);
    fn harness_switch_unavailable_reason(catalog: ConfigurationCatalog, target: HarnessChoice, current: SessionConfiguration) -> Option<String>
        => core::ConfigurationCatalog::from(catalog).unavailable_reason(&target, &current);
    fn approval_mode_menu(configuration: SessionConfiguration) -> Option<ApprovalModeMenu>
        => approval_core::approval_mode_menu(&configuration).map(|m| approval_menu(m, true));
}

session_methods! {
    fwd configuration_snapshot(session_id: String = r) -> SessionSummary => into;
    fwd configuration_catalog(session_id: String = r) -> ConfigurationCatalog => into;
    async fn apply_configuration(session_id: String, edit: ConfigurationEdit) -> SessionSummary
        => into |s| s.apply_configuration(&edit, &session_id);
    async fn switch_harness(session_id: String, target_id: String, baseline: SessionConfiguration) -> SessionSummary
        => into |s| s.switch_harness(&target_id, &baseline, &session_id);
    async fn set_approval_mode(session_id: String, value: String) -> SessionSummary
        => into |s| s.set_approval_mode(&value, &session_id);
}
