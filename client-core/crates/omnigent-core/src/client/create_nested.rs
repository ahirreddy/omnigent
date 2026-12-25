use super::create::{CreatedSession, FirstMessage, Refusals};
use super::requests::validate_identifier;
use super::sessions::SessionSummary;
use super::{ClientCore, SessionError, lock};
use crate::creation::{
    CreationError, CreationReceipt, CreationSelection, MAX_TITLE_CHARS, SandboxTarget,
};
use crate::http::HttpTransport;
use crate::nested_creation::{NestedRequest, nested_creation_body, nested_sandbox_creation_body};

impl<T: HttpTransport> ClientCore<T> {
    /// The source of an Add nested agent composer, read fresh (`GET /v1/sessions/{id}`) for its title, host, folder and branch.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request, [`SessionError::SessionNotFound`] for its `404`, and the read errors.
    pub async fn nested_source(&self, session_id: &str) -> Result<SessionSummary, SessionError> {
        dispatched!(self, {
            let (decoded, epoch) = self.fetch_snapshot(session_id).await?;
            let mut source = lock(&self.state).accept_projection(&decoded.projection, epoch)?;
            if let Some(config) = source.configuration.as_mut() {
                config.approval_mode = decoded.snapshot.permission_mode.value().cloned();
            }
            Ok(source)
        })
    }

    /// Creates a nested agent beside `request.source_id` on `selection`'s host (the source's own sandbox host included), re-validating the capability, the destination policy, readiness and the model against a fresh catalog first.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`]; [`SessionError::Creation`] with [`CreationError::Unavailable`] (nothing sent), [`CreationError::Rejected`] (the server's `400`, `403`, `409`, `415` or `422`) or [`CreationError::Uncertain`]; [`SessionError::Unauthorized`]; the catalog read errors.
    pub async fn create_nested_session(
        &self,
        selection: &CreationSelection,
        request: &NestedRequest,
        title: &str,
        first_message: Option<&str>,
    ) -> Result<CreationReceipt, SessionError> {
        let result = self
            .create_nested(selection, request, title, first_message)
            .await;
        self.dispatch();
        result
    }

    /// Creates a nested agent as [`Self::create_nested_session`], then sends `text` to it.
    ///
    /// # Errors
    /// As [`Self::create_nested_session`].
    pub async fn create_nested_session_and_send(
        &self,
        selection: &CreationSelection,
        request: &NestedRequest,
        title: &str,
        text: &str,
    ) -> Result<CreatedSession, SessionError> {
        dispatched!(self, {
            let receipt = self
                .create_nested(selection, request, title, Some(text))
                .await?;
            let first_message = match self.send_first_message(&receipt.session_id, text).await {
                Ok(sent) => FirstMessage::Sent(sent),
                Err(error) => FirstMessage::Failed(error),
            };
            Ok(CreatedSession {
                receipt,
                first_message,
            })
        })
    }

    /// Creates a nested agent beside `request.source_id` on a new sandbox, as `target` describes, after checking the capability and the destination policy.
    ///
    /// # Errors
    /// As [`Self::create_nested_session`]; [`CreationError::Unavailable`] for a sandbox the server does not offer.
    pub async fn create_nested_sandbox_session(
        &self,
        selection: &CreationSelection,
        target: &SandboxTarget,
        request: &NestedRequest,
        title: &str,
    ) -> Result<CreationReceipt, SessionError> {
        dispatched!(self, {
            validate_identifier(&selection.agent_id)?;
            let name = checked_title(title, request)?;
            let catalog = self.catalog().await?;
            let agent = catalog
                .agent(&selection.agent_id)
                .ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?
                .clone();
            let selection = self
                .nested_selection(selection, request, &agent, false)
                .await?;
            catalog.validate_nested_sandbox(
                &selection,
                target,
                request.source_host_id.as_deref(),
            )?;
            let mut target = target.clone();
            if !catalog.capabilities.mints_sandbox_host_id {
                target.host_id = None;
            }
            let body = nested_sandbox_creation_body(&selection, &target, name, &agent, request);
            self.submit_nested_creation(&body).await
        })
    }

    async fn create_nested(
        &self,
        selection: &CreationSelection,
        request: &NestedRequest,
        title: &str,
        first_message: Option<&str>,
    ) -> Result<CreationReceipt, SessionError> {
        validate_identifier(&selection.host_id)?;
        validate_identifier(&selection.agent_id)?;
        let name = checked_title(title, request)?;
        let catalog = self.catalog().await?;
        let source_host = request.source_host_id.as_deref();
        let agent = catalog
            .agent(&selection.agent_id)
            .ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?
            .clone();
        let selection = self
            .nested_selection(selection, request, &agent, true)
            .await?;
        // Everything but the model first, so a refused host reads no model list.
        let unpinned = CreationSelection {
            model: None,
            ..selection.clone()
        };
        catalog.validate_nested(&unpinned, &[], source_host)?;
        if selection.model.is_some() && !selection.smart_routing {
            let models = self.models_for(&agent, &selection.host_id).await?;
            catalog.validate_nested(&selection, &models, source_host)?;
        }
        let body = nested_creation_body(&selection, name, &agent, first_message, request);
        self.submit_nested_creation(&body).await
    }

    async fn nested_selection(
        &self,
        selection: &CreationSelection,
        request: &NestedRequest,
        agent: &crate::creation::CreationAgent,
        on_source_host: bool,
    ) -> Result<CreationSelection, SessionError> {
        let mut selection = selection.clone();
        if selection.approval_mode.as_deref()
            == Some(crate::nested_creation::INHERIT_PERMISSION_MODE)
        {
            let source = self.nested_source(&request.source_id).await?;
            let mode = source.configuration.as_ref().and_then(|parent| {
                let same_host = on_source_host && parent.host_id.as_deref() == Some(selection.host_id.as_str());
                crate::nested_creation::inherited_approval_mode(parent, agent, same_host)
            }).ok_or_else(|| CreationError::Unavailable("The parent's permission mode is unavailable for this agent. Choose a mode to continue.".into()))?;
            selection.approval_mode = Some(mode);
        }
        Ok(selection)
    }

    async fn submit_nested_creation(
        &self,
        body: &serde_json::Value,
    ) -> Result<CreationReceipt, SessionError> {
        let prepared = self.prepare("POST", "/v1/sessions", &[], Some(body))?;
        self.submit_creation_refused_as(prepared, Refusals::Nested)
            .await
    }
}

fn checked_title<'a>(title: &'a str, request: &NestedRequest) -> Result<&'a str, SessionError> {
    validate_identifier(&request.source_id)?;
    validate_identifier(&request.client_token)?;
    if let Some(host) = &request.source_host_id {
        validate_identifier(host)?;
    }
    let name = title.trim();
    if name.chars().count() > MAX_TITLE_CHARS {
        return Err(CreationError::Unavailable(
            "Use a session name of 120 characters or fewer.".into(),
        )
        .into());
    }
    Ok(name)
}

#[cfg(test)]
#[path = "create_nested_tests.rs"]
mod tests;
