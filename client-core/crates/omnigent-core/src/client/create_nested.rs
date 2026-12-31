use super::create::{CreatedSession, FirstMessage, Refusals, validate_project_and_title};
use super::requests::{validate_identifier, validate_ids};
use super::sessions::SessionSummary;
use super::{SessionError, lock};
use crate::creation::{CreationError, CreationReceipt, CreationSelection, SandboxTarget};
use crate::nested_creation::{NestedRequest, nested_creation_body, nested_sandbox_creation_body};

fns! {
    fn checked_title<'a>(title: &'a str, request: &NestedRequest) -> Result<&'a str, SessionError> => {
        validate_ids(&[&request.source_id, &request.client_token])?;
        validate_project_and_title(request.source_host_id.as_deref(), title)
    };
}
client_methods! {
    pub dispatched nested_source(&self, session_id: &str) -> SessionSummary => {
        let (decoded, epoch) = self.fetch_snapshot(session_id).await?;
        let mut source = lock(&self.state).accept_projection(&decoded.projection, epoch)?;
        if let Some(c) = source.configuration.as_mut() { c.approval_mode = decoded.snapshot.permission_mode.value().cloned(); }
        Ok(source)
    };
    pub async fn create_nested_session(&self, selection: &CreationSelection, request: &NestedRequest, title: &str, first_message: Option<&str>) -> CreationReceipt =>
        dispatch!(self, self.create_nested(selection, request, title, first_message).await);
    pub dispatched create_nested_session_and_send(&self, selection: &CreationSelection, request: &NestedRequest, title: &str, text: &str) -> CreatedSession => {
        let receipt = self.create_nested(selection, request, title, Some(text)).await?;
        let first_message = match self.send_first_message(&receipt.session_id, text).await {
            Ok(sent) => FirstMessage::Sent(sent), Err(error) => FirstMessage::Failed(error),
        };
        Ok(CreatedSession { receipt, first_message })
    };
    pub dispatched create_nested_sandbox_session(&self, selection: &CreationSelection, target: &SandboxTarget, request: &NestedRequest, title: &str) -> CreationReceipt => {
        validate_identifier(&selection.agent_id)?;
        let name = checked_title(title, request)?;
        let (mut catalog, from_cache) = self.cached_or_fetch_catalog().await?;
        if from_cache && (catalog.agent(&selection.agent_id).is_none() || !catalog.sibling_sessions || !catalog.managed_sandboxes) {
            catalog = self.catalog().await?;
        }
        let agent = catalog.agent(&selection.agent_id).ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?.clone();
        let mut target = target.clone();
        if !catalog.mints_sandbox_host_id { target.host_id = None; }
        let provider = Self::sandbox_revision_provider(&catalog, &target, &agent);
        let (selection, revision) = futures::future::try_join(
            self.nested_selection(selection, request, &agent, false),
            async {
                match provider.as_deref() {
                    Some(p) => self.sandbox_launch_revision(selection, &agent, p).await,
                    None => Ok(None),
                }
            },
        ).await?;
        catalog.validate_nested_sandbox(&selection, &target, request.source_host_id.as_deref())?;
        let mut body = nested_sandbox_creation_body(&selection, &target, name, &agent, request);
        if let (Some(rev), serde_json::Value::Object(fields)) = (revision, &mut body) {
            fields.insert("inference_configuration_revision".into(), serde_json::Value::String(rev));
        }
        self.submit_nested_creation(&body).await
    };
    async fn create_nested(&self, selection: &CreationSelection, request: &NestedRequest, title: &str, first_message: Option<&str>) -> CreationReceipt => {
        validate_ids(&[&selection.host_id, &selection.agent_id])?;
        let name = checked_title(title, request)?;
        let epoch = lock(&self.state).epoch;
        let (mut catalog, from_cache) = self.cached_or_fetch_catalog().await?;
        if from_cache && (catalog.agent(&selection.agent_id).is_none() || catalog.unavailable_reason(&selection.agent_id, &selection.host_id).is_some() || !catalog.sibling_sessions) {
            catalog = self.catalog().await?;
        }
        let source_host = request.source_host_id.as_deref();
        let agent = catalog.agent(&selection.agent_id).ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?.clone();
        let wanted_model = selection.model.as_deref().filter(|_| !selection.smart_routing);
        let cached_models = wanted_model.and_then(|wanted| {
            self.cached_host_models(&selection.host_id, &agent.harness_id())
                .filter(|m| m.iter().any(|c| c.value() == wanted))
        });
        let need_model_fetch = wanted_model.is_some() && cached_models.is_none();
        let (selection, fetched_models) = if need_model_fetch {
            // Check base availability before kicking off parallel fetches on an invalid host/workspace.
            let precheck = CreationSelection { model: None, approval_mode: None, ..selection.clone() };
            catalog.validate_nested(&precheck, &[], source_host)?;
            let (sel, models) = futures::future::try_join(
                self.nested_selection(selection, request, &agent, true),
                self.models_for(&agent, &selection.host_id),
            ).await?;
            self.record_host_models(epoch, &sel.host_id, &agent.harness_id(), &models);
            (sel, Some(models))
        } else {
            (self.nested_selection(selection, request, &agent, true).await?, cached_models)
        };
        if let Some(models) = fetched_models {
            catalog.validate_nested(&selection, &models, source_host)?;
        } else {
            catalog.validate_nested(&selection, &[], source_host)?;
        }
        self.submit_nested_creation(&nested_creation_body(&selection, name, &agent, first_message, request)).await
    };
    async fn nested_selection(&self, selection: &CreationSelection, request: &NestedRequest, agent: &crate::creation::CreationAgent, on_source_host: bool) -> CreationSelection => {
        let mut selection = selection.clone();
        if selection.approval_mode.as_deref() == Some(crate::nested_creation::INHERIT_PERMISSION_MODE) {
            let source = self.nested_source(&request.source_id).await?;
            let mode = source.configuration.as_ref().and_then(|parent| {
                let same_host = on_source_host && parent.host_id.as_deref() == Some(selection.host_id.as_str());
                crate::nested_creation::inherited_approval_mode(parent, agent, same_host)
            }).ok_or_else(|| CreationError::Unavailable("The parent's permission mode is unavailable for this agent. Choose a mode to continue.".into()))?;
            selection.approval_mode = Some(mode);
        }
        Ok(selection)
    };
    async fn submit_nested_creation(&self, body: &serde_json::Value) -> CreationReceipt =>
        self.submit_creation_refused_as(self.prepare("POST", "/v1/sessions", &[], Some(body))?, Refusals::Nested).await;
}
