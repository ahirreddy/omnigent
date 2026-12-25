//! Session configuration over REST: model and effort `PATCH`es and in-place harness switches.

use std::collections::BTreeSet;

use serde_json::{Value, json};

use super::requests::{malformed_detail, refused_write, uncertain, validate_identifier};
use super::sessions::{SessionSummary, SummaryStatus, decode_snapshot_value};
use super::{ClientCore, ClientEvent, SessionError, lock};
use crate::config::approval::approval_mode_menu;
use crate::config::session::{
    ConfigurationCatalog, ConfigurationEdit, ConfigurationError, ConfigurationHost, HarnessChoice,
    ModelChoice, SessionConfiguration, canonical_harness,
};

struct MutationGuard<'a, T> {
    core: &'a ClientCore<T>,
    session_id: String,
}
impl<T> Drop for MutationGuard<'_, T> {
    fn drop(&mut self) {
        lock(&self.core.state)
            .configuration_mutations
            .remove(&self.session_id);
    }
}

const ROUTING_FIELD: &str = "cost_control_mode_override";
fns! {
    fn unavailable(text: &str) -> SessionError => ConfigurationError::Unavailable(text.to_owned()).into();
    fn model_acknowledged(expected: Option<&str>, actual: &SessionConfiguration) -> bool => {
        if actual.model_override.as_deref() == expected { return true; }
        let (Some(expected), Some(current)) = (expected, actual.model_override.as_deref()) else { return false; };
        actual.models.iter().any(|c| c.matches(Some(expected)) && c.matches(Some(current)))
    };
}
client_methods! {
    fn begin_mutation(&self, session_id: &str) -> Result<MutationGuard<'_, T>, SessionError> => {
        if !lock(&self.state).configuration_mutations.insert(session_id.to_owned()) { return Err(SessionError::Busy); }
        Ok(MutationGuard { core: self, session_id: session_id.to_owned() })
    };
    pub async fn configuration_snapshot(&self, session_id: &str) -> SessionSummary =>
        dispatch!(self, self.config_snapshot(session_id).await);
    async fn config_snapshot(&self, session_id: &str) -> SessionSummary => {
        let (decoded, epoch) = self.fetch_snapshot(session_id).await?;
        let mut state = lock(&self.state);
        if state.metadata_epoch(session_id) != epoch { return Err(ConfigurationError::ChangedElsewhere.into()); }
        let summary = decoded.projection.summary(state.summaries.get(session_id)).map_err(malformed_detail)?;
        Ok(Self::accept_configuration(&mut state, summary))
    };
    fn accept_configuration(state: &mut super::State, summary: SessionSummary) -> SessionSummary => {
        let summary = state.record_summary(summary);
        state.cache_summary(&summary);
        state.events.push(ClientEvent::SessionsChanged { sessions: vec![summary.clone()] });
        summary
    };
    pub async fn configuration_catalog(&self, session_id: &str) -> ConfigurationCatalog =>
        dispatch!(self, self.config_catalog(session_id).await);
    async fn config_catalog(&self, session_id: &str) -> ConfigurationCatalog => {
        let summary = self.config_snapshot(session_id).await?;
        let hosts = self.decoded_hosts(ConfigurationHost::from_value).await?;
        let agents = self.agent_rows().await?.iter().map(HarnessChoice::from_value)
            .collect::<Result<Vec<_>, String>>().map_err(malformed_detail)?;
        let mut seen = BTreeSet::new();
        let host_id = summary.configuration.as_ref().and_then(|c| c.host_id.clone());
        let mut catalog = ConfigurationCatalog {
            agents: agents.into_iter().filter(|a| a.builtin == Some(true) && seen.insert(a.id.clone())).collect(),
            host: hosts.into_iter().find(|h| Some(&h.host_id) == host_id.as_ref()),
            ..ConfigurationCatalog::default()
        };
        if let Some(current) = summary.configuration && current.models.is_empty() && current.supports_models()
            && catalog.host.as_ref().is_some_and(|h| h.status == "online")
        {
            match self.preview_models(&current).await {
                Ok(models) => { catalog.model_options = models; catalog.model_options_identity = Some(current); }
                Err(error @ SessionError::Unauthorized { .. }) => return Err(error),
                Err(error) => catalog.model_options_error = Some(error.to_string()),
            }
        }
        Ok(catalog)
    };
    async fn preview_models(&self, configuration: &SessionConfiguration) -> Vec<ModelChoice> => {
        let host_id = configuration.host_id.as_deref()
            .filter(|_| configuration.host_online == Some(true) && configuration.supports_models())
            .ok_or_else(|| unavailable("The host must be online to preview model choices."))?;
        self.host_model_options(host_id, &canonical_harness(configuration.harness.as_deref()), false).await
    };
    fn mutation_allowed(&self, summary: &SessionSummary) -> Result<(), SessionError> => {
        if summary.is_read_only { return Err(SessionError::ReadOnly); }
        if summary.is_archived { return Err(SessionError::Archived); }
        if summary.status != SummaryStatus::Idle { return Err(SessionError::Busy); }
        if !lock(&self.state).live_sessions.contains(&summary.id) { return Err(SessionError::StreamNotReady); }
        let online = summary.configuration.as_ref().is_some_and(|c| c.host_online == Some(true) || c.runner_online == Some(true));
        if !online { return Err(unavailable("Reconnect the session's host before changing settings.")); }
        Ok(())
    };
    pub dispatched apply_configuration(&self, edit: &ConfigurationEdit, session_id: &str) -> SessionSummary => {
        validate_identifier(session_id)?;
        let _guard = self.begin_mutation(session_id)?;
        let summary = self.config_snapshot(session_id).await?;
        self.mutation_allowed(&summary)?;
        let mut current = summary.configuration.clone().ok_or_else(|| unavailable("Settings are unavailable."))?;
        if current.models.is_empty() && edit.has_changes() && current.supports_models() {
            let epoch = lock(&self.state).metadata_epoch(session_id);
            current.models = self.preview_models(&current).await?;
            if lock(&self.state).metadata_epoch(session_id) != epoch { return Err(ConfigurationError::ChangedElsewhere.into()); }
            self.mutation_allowed(&summary)?;
        }
        edit.validate(&current)?;
        let (mut attempted, mut saved_model) = (false, false);
        let result = self.apply_patches(edit, summary, session_id, &mut attempted, &mut saved_model).await;
        if attempted { lock(&self.state).request_rehydration(session_id); }
        match result {
            Err(error) if saved_model && !matches!(error, SessionError::DeliveryUncertain { .. }) =>
                Err(uncertain(format!("the model was saved but the effort change failed: {error}"))),
            other => other,
        }
    };
    async fn apply_patches(&self, edit: &ConfigurationEdit, mut summary: SessionSummary, session_id: &str, attempted: &mut bool, saved_model: &mut bool) -> SessionSummary => {
        if edit.changes_model() {
            *attempted = true;
            summary = self.patch_configuration(session_id, "model_override", edit.model.as_deref()).await?;
            *saved_model = true;
        }
        if edit.changes_effort() {
            let latest = self.config_snapshot(session_id).await?;
            self.mutation_allowed(&latest)?;
            let consistent = latest.configuration.as_ref().zip(summary.configuration.as_ref()).is_some_and(|(a, b)| a.same_selection(b));
            if !consistent { return Err(ConfigurationError::ChangedElsewhere.into()); }
            *attempted = true;
            summary = self.patch_configuration(session_id, "reasoning_effort", edit.effort.as_deref()).await?;
        }
        Ok(summary)
    };
    async fn write_config_snapshot(&self, method: &str, path: &str, session_id: &str, body: &Value, label: &str, merge_previous: bool) -> SessionSummary => {
        let epoch = lock(&self.state).metadata_epoch(session_id);
        let ack = self.write_json(method, path, body).await?;
        let decoded = decode_snapshot_value(ack).map_err(|d| uncertain(format!("unreadable {label} acknowledgement: {d}")))?;
        if decoded.snapshot.id != session_id { return Err(uncertain(format!("the {label} acknowledgement names another session"))); }
        if lock(&self.state).metadata_epoch(session_id) == epoch {
            let state = lock(&self.state);
            decoded.projection.summary(merge_previous.then(|| state.summaries.get(session_id)).flatten()).map_err(uncertain)
        } else {
            self.config_snapshot(session_id).await.map_err(|e| uncertain(format!("re-read after a crossing event: {e}")))
        }
    };
    async fn patch_configuration(&self, session_id: &str, field: &str, value: Option<&str>) -> SessionSummary => {
        let summary = self.write_config_snapshot("PATCH", &format!("/v1/sessions/{session_id}"), session_id, &json!({ field: value.unwrap_or("default") }), "PATCH", true).await?;
        let acked = summary.configuration.as_ref().is_some_and(|actual| match field {
            "model_override" => model_acknowledged(value, actual),
            ROUTING_FIELD => actual.routing_mode.as_deref() == value,
            _ => actual.effort.as_deref() == value,
        });
        if !acked { return Err(uncertain(format!("the server did not acknowledge {field}"))); }
        Ok(Self::accept_configuration(&mut lock(&self.state), summary))
    };
    pub dispatched set_smart_routing(&self, enabled: bool, session_id: &str) -> SessionSummary => {
        validate_identifier(session_id)?;
        let _guard = self.begin_mutation(session_id)?;
        if let Some(summary) = self.cached_summary(session_id) { self.mutation_allowed(&summary)?; }
        else if !lock(&self.state).live_sessions.contains(session_id) { return Err(SessionError::StreamNotReady); }
        let result = self.patch_configuration(session_id, ROUTING_FIELD, Some(if enabled { "on" } else { "off" })).await;
        lock(&self.state).request_rehydration(session_id);
        result.map_err(refused_write(session_id))
    };
    pub dispatched switch_harness(&self, target_id: &str, baseline: &SessionConfiguration, session_id: &str) -> SessionSummary => {
        validate_identifier(session_id)?;
        let _guard = self.begin_mutation(session_id)?;
        validate_identifier(target_id)?;
        let catalog = self.config_catalog(session_id).await?;
        let summary = self.config_snapshot(session_id).await?;
        self.mutation_allowed(&summary)?;
        let current = summary.configuration.clone().filter(|c| baseline.same_selection(c)).ok_or(ConfigurationError::ChangedElsewhere)?;
        let target = catalog.agents.iter().find(|a| a.id == target_id)
            .ok_or_else(|| unavailable("This harness is no longer in the server catalog."))?;
        if let Some(reason) = catalog.unavailable_reason(target, &current) { return Err(ConfigurationError::Unavailable(reason).into()); }
        let result = self.post_switch(target, baseline, session_id).await;
        lock(&self.state).request_rehydration(session_id);
        result
    };
    async fn post_switch(&self, target: &HarnessChoice, baseline: &SessionConfiguration, session_id: &str) -> SessionSummary => {
        let updated = self.write_config_snapshot("POST", &format!("/v1/sessions/{session_id}/switch-agent"), session_id, &json!({"agent_id": target.id}), "switch", false).await?;
        let switched = updated.configuration.as_ref().is_some_and(|a| {
            a.agent_id.is_some() && a.agent_id != baseline.agent_id
                && canonical_harness(a.harness.as_deref()) == canonical_harness(target.harness.as_deref())
        });
        if !switched { return Err(uncertain("the server did not acknowledge the harness switch")); }
        Ok(Self::accept_configuration(&mut lock(&self.state), updated))
    };
    pub dispatched set_approval_mode(&self, value: &str, session_id: &str) -> SessionSummary => {
        validate_identifier(session_id)?;
        let _guard = self.begin_mutation(session_id)?;
        let summary = self.config_snapshot(session_id).await?;
        if !summary.can_archive() { return Err(SessionError::ReadOnly); }
        if summary.is_archived { return Err(SessionError::Archived); }
        if !lock(&self.state).live_sessions.contains(session_id) { return Err(SessionError::StreamNotReady); }
        let configuration = summary.configuration.as_ref().ok_or_else(|| unavailable("Settings are unavailable."))?;
        if configuration.host_online != Some(true) && configuration.runner_online != Some(true) {
            return Err(unavailable("Reconnect the session's host before changing the approval mode."));
        }
        let menu = approval_mode_menu(configuration).ok_or_else(|| unavailable("This harness has no approval modes to switch."))?;
        let target = menu.options.iter().find(|o| o.value == value && o.switchable)
            .ok_or_else(|| ConfigurationError::Unavailable(format!("{} can't switch a running session to this mode.", menu.harness)))?;
        let updated = self.write_config_snapshot("PATCH", &format!("/v1/sessions/{session_id}"), session_id, &json!({ menu.field.wire_name(): value }), "PATCH", true).await?;
        let Some(landed) = updated.configuration.as_ref().and_then(approval_mode_menu).and_then(|m| m.selected_option().cloned()) else {
            return Err(uncertain("the server did not acknowledge the approval mode"));
        };
        Self::accept_configuration(&mut lock(&self.state), updated.clone());
        if landed.value != target.value {
            return Err(ConfigurationError::Unavailable(format!("{} stayed in {} instead of switching to {}.", menu.harness, landed.title, target.title)).into());
        }
        Ok(updated)
    };
}
