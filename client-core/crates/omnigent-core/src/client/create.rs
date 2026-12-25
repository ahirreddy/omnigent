//! Session creation over REST: the host and agent catalog, the workspace picker, the host's model preview, and `POST /v1/sessions`.

use std::collections::BTreeSet;

use omnigent_protocol::Page;
use serde_json::Value;

use super::events::MessageSent;
use super::json::{as_object, opt_bool, opt_bool_or, opt_str, opt_str_non_empty, req_array};
use super::requests::{host_path, invalid_identifier, malformed, page_query, validate_identifier};
use super::sessions::decode_snapshot;
use super::{ClientCore, ClientEvent, SessionError, lock};
use crate::attachments::policy::is_identifier;
use crate::auth::mode::error_text;
use crate::config::session::ModelChoice;
use crate::creation::{
    CreationAgent, CreationCapabilities, CreationCatalog, CreationError, CreationHost,
    CreationReceipt, CreationSelection, CreationWorkspace, HostDirectoryListing, HostEntry,
    HostWorktree, MAX_TITLE_CHARS, SandboxTarget, creation_body, creation_rejection,
    merge_user_agents, parent_directory, sandbox_creation_body,
};
use crate::http::{HttpHeader, HttpTransport};
use crate::reconcile::UNTITLED_SESSION;
use crate::sandbox::{SandboxModelPreview, SandboxModelStatus};

fn model_rows(
    path: &str,
    object: &serde_json::Map<String, Value>,
    by_value: bool,
) -> Result<Vec<ModelChoice>, SessionError> {
    let models = req_array(object, "models").map_err(malformed(path))?;
    let mut seen = BTreeSet::new();
    let mut result = Vec::new();
    for model in models {
        let choice = ModelChoice::from_value(model).map_err(malformed(path))?;
        let usable = !choice.id.is_empty()
            && (!by_value || (!choice.value().is_empty() && choice.hidden != Some(true)));
        let key = if by_value {
            choice.value().to_owned()
        } else {
            choice.id.clone()
        };
        if usable && seen.insert(key) {
            result.push(choice);
        }
    }
    Ok(result)
}

fn dedup_hosts(rows: &[Value]) -> Result<Vec<CreationHost>, SessionError> {
    let mut seen = BTreeSet::new();
    let mut hosts = Vec::with_capacity(rows.len());
    for row in rows {
        let host = CreationHost::from_value(row)
            .map_err(|detail| SessionError::MalformedResponse { detail })?;
        if !host.host_id.is_empty() && seen.insert(host.host_id.clone()) {
            hosts.push(host);
        }
    }
    Ok(hosts)
}

fn validate_project_and_title<'a>(
    project_id: Option<&str>,
    title: &'a str,
) -> Result<&'a str, SessionError> {
    if let Some(project) = project_id {
        validate_identifier(project)?;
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

const CATALOG_PAGE_LIMIT: u32 = 1000;

const USER_AGENT_LIMIT: usize = 50;

const USER_AGENT_PAGES: usize = 5;

/// How the first message of a newly created session went.
#[derive(Debug, Clone, PartialEq)]
pub enum FirstMessage {
    /// Sent.
    Sent(MessageSent),
    /// Not sent, or its outcome is unknown.
    Failed(SessionError),
}

/// A created session and its first message.
#[derive(Debug, Clone, PartialEq)]
pub struct CreatedSession {
    /// The creation acknowledgement.
    pub receipt: CreationReceipt,
    /// The first message's outcome.
    pub first_message: FirstMessage,
}

pub(crate) struct RawPage {
    pub(crate) data: Vec<Value>,
    pub(crate) has_more: bool,
    pub(crate) last_id: Option<String>,
}

pub(crate) fn raw_page(value: &Value, context: &str) -> Result<RawPage, SessionError> {
    let bad = malformed(context);
    let object = as_object(value, "page").map_err(&bad)?;
    Ok(RawPage {
        data: req_array(object, "data").map_err(&bad)?.clone(),
        has_more: opt_bool(object, "has_more")
            .map_err(&bad)?
            .ok_or_else(|| bad("`has_more` is missing".into()))?,
        last_id: opt_str(object, "last_id").map_err(&bad)?,
    })
}

impl RawPage {
    pub(crate) fn next_cursor(
        &self,
        after: Option<&str>,
        seen: &mut BTreeSet<String>,
    ) -> Result<Option<String>, SessionError> {
        let page: Page<()> = Page {
            data: Vec::new(),
            first_id: None,
            last_id: self.last_id.clone(),
            has_more: self.has_more,
            page_boundary: None,
        };
        let next = page
            .next_cursor(after)
            .map_err(|_| SessionError::InvalidPagination)?
            .map(str::to_owned);
        if let Some(cursor) = &next
            && !seen.insert(cursor.clone())
        {
            return Err(SessionError::InvalidPagination);
        }
        Ok(next)
    }
}

impl<T: HttpTransport> ClientCore<T> {
    pub(crate) async fn agent_rows(&self) -> Result<Vec<Value>, SessionError> {
        let base = page_query(None, CATALOG_PAGE_LIMIT)?;
        self.collect_pages("/v1/agents", &base, usize::MAX, |value, after| {
            let page = raw_page(value, "/v1/agents")?;
            let next = page.next_cursor(after, &mut BTreeSet::new())?;
            Ok((page.data, next))
        })
        .await
    }

    pub(crate) async fn user_agent_rows(&self) -> Result<Vec<Value>, SessionError> {
        let mut rows = Vec::new();
        let mut names = BTreeSet::new();
        let mut after: Option<String> = None;
        let mut cursors = BTreeSet::new();
        for _ in 0..USER_AGENT_PAGES {
            let mut query = vec![
                ("scope", "user".to_owned()),
                ("limit", USER_AGENT_LIMIT.to_string()),
            ];
            if let Some(cursor) = &after {
                query.push(("after", cursor.clone()));
            }
            let value = self.get_json("/v1/agents", &query).await?;
            let page = raw_page(&value, "/v1/agents?scope=user")?;
            let next = page.next_cursor(after.as_deref(), &mut cursors)?;
            for row in page.data {
                let name = row
                    .get("name")
                    .and_then(Value::as_str)
                    .map(|name| super::fork::agent_root_name(name).to_owned())
                    .unwrap_or_default();
                if names.len() >= USER_AGENT_LIMIT && !names.contains(&name) {
                    continue;
                }
                names.insert(name);
                rows.push(row);
            }
            match next {
                Some(cursor) if names.len() < USER_AGENT_LIMIT => after = Some(cursor),
                _ => break,
            }
        }
        Ok(rows)
    }

    pub(crate) async fn creation_capabilities(&self) -> Result<CreationCapabilities, SessionError> {
        let value = self
            .server_info(super::requests::InfoReadMode::Share)
            .await?;
        // The new-session composer stages files before a session exists.
        self.record_attachment_policy(&value);
        CreationCapabilities::from_value(&value)
            .map_err(|detail| SessionError::MalformedResponse { detail })
    }

    pub(crate) async fn host_rows(&self) -> Result<Vec<Value>, SessionError> {
        let value = self.get_json("/v1/hosts", &[]).await?;
        let object = as_object(&value, "/v1/hosts")
            .map_err(|detail| SessionError::MalformedResponse { detail })?;
        Ok(req_array(object, "hosts")
            .map_err(malformed("/v1/hosts"))?
            .clone())
    }

    pub(crate) async fn decoded_hosts<H>(
        &self,
        decode: impl Fn(&Value) -> Result<H, String>,
    ) -> Result<Vec<H>, SessionError> {
        self.host_rows()
            .await?
            .iter()
            .map(decode)
            .collect::<Result<Vec<_>, _>>()
            .map_err(malformed("/v1/hosts"))
    }

    /// The server's hosts, de-duplicated by id (the sidebar's environment line).
    ///
    /// # Errors
    /// The read errors and [`SessionError::MalformedResponse`].
    pub async fn hosts(&self) -> Result<Vec<CreationHost>, SessionError> {
        let result = self.host_rows().await.and_then(|rows| dedup_hosts(&rows));
        self.dispatch();
        result
    }

    pub(crate) async fn host_model_options(
        &self,
        host_id: &str,
        harness: &str,
        by_value: bool,
    ) -> Result<Vec<ModelChoice>, SessionError> {
        validate_identifier(host_id)?;
        validate_identifier(harness)?;
        let path = format!("/v1/hosts/{host_id}/harnesses/{harness}/model-options");
        self.model_options(&path, &[], by_value).await
    }

    async fn model_options(
        &self,
        path: &str,
        query: &[(&str, String)],
        by_value: bool,
    ) -> Result<Vec<ModelChoice>, SessionError> {
        let value = self.get_json(path, query).await?;
        let object = as_object(&value, "model options").map_err(malformed(path))?;
        model_rows(path, object, by_value)
    }

    /// What a new sandbox of `provider` offers `harness` for `agent_id` (whose own provider settings win), before one is provisioned: the web's `useSandboxModelOptions`.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`], [`SessionError::MalformedResponse`] and the read errors.
    pub async fn sandbox_model_preview(
        &self,
        provider: &str,
        harness: &str,
        agent_id: &str,
    ) -> Result<SandboxModelPreview, SessionError> {
        dispatched!(self, {
            validate_identifier(provider)?;
            validate_identifier(harness)?;
            validate_identifier(agent_id)?;
            let path =
                format!("/v1/sandbox-providers/{provider}/harnesses/{harness}/model-options");
            let value = self
                .get_json(&path, &[("agent_id", agent_id.to_owned())])
                .await?;
            let bad = malformed(&path);
            let object = as_object(&value, "model options").map_err(&bad)?;
            let models = model_rows(&path, object, true)?;
            let wire = opt_str(object, "status").map_err(&bad)?;
            let status = SandboxModelStatus::from_wire(wire.as_deref(), !models.is_empty());
            let configured = opt_bool_or(object, "configured", false).map_err(&bad)?;
            let error = opt_str(object, "error")
                .map_err(&bad)?
                .map(|error| error.trim().to_owned())
                .filter(|error| !error.is_empty());
            let configuration_revision =
                opt_str_non_empty(object, "configuration_revision").map_err(&bad)?;
            Ok(SandboxModelPreview {
                models: if status == SandboxModelStatus::Ready {
                    models
                } else {
                    Vec::new()
                },
                configured,
                status,
                error,
                configuration_revision,
            })
        })
    }

    /// The hosts and agents a session can be created with, de-duplicated by id.
    ///
    /// # Errors
    /// The read errors, [`SessionError::MalformedResponse`] and [`SessionError::InvalidPagination`].
    pub async fn creation_catalog(&self) -> Result<CreationCatalog, SessionError> {
        let result = self.catalog().await;
        self.dispatch();
        result
    }

    pub(crate) async fn catalog(&self) -> Result<CreationCatalog, SessionError> {
        let capabilities = self.creation_capabilities().await?;
        let hosts = dedup_hosts(&self.host_rows().await?)?;
        let decode = |rows: Vec<Value>| {
            rows.iter()
                .map(CreationAgent::from_value)
                .collect::<Result<Vec<_>, String>>()
                .map_err(|detail| SessionError::MalformedResponse { detail })
        };
        let mut seen_agents = BTreeSet::new();
        let mut agents: Vec<CreationAgent> = decode(self.agent_rows().await?)?
            .into_iter()
            .filter(|agent| !agent.id.is_empty() && seen_agents.insert(agent.id.clone()))
            .collect();
        if capabilities.agent_install {
            let user = decode(self.user_agent_rows().await?)?
                .into_iter()
                .filter(|agent| !agent.id.is_empty())
                .collect();
            agents.extend(merge_user_agents(&agents, user));
        }
        Ok(CreationCatalog {
            hosts,
            agents: capabilities.curated(agents),
            capabilities,
        })
    }

    /// Directories on `host_id` to offer as workspaces (other absolute paths may be typed).
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the read errors; [`SessionError::InvalidPagination`] for a cursor that does not advance.
    pub async fn creation_workspaces(
        &self,
        host_id: &str,
    ) -> Result<Vec<CreationWorkspace>, SessionError> {
        dispatched!(self, {
            self.directories(&host_path(host_id, "/filesystem")?)
                .await
                .map(|(directories, _)| directories)
        })
    }

    /// The directories in `directory` on `host_id` (the host's home when `None`), for the folder browser, with the listed path and its parent.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request, also for a path that is not absolute or cannot be sent; the read errors; [`SessionError::InvalidPagination`].
    pub async fn host_directory(
        &self,
        host_id: &str,
        directory: Option<&str>,
    ) -> Result<HostDirectoryListing, SessionError> {
        dispatched!(self, {
            let route = filesystem_route(host_id, directory)?;
            let (directories, first_entry) = self.directories(&route).await?;
            let path = directory
                .map(|path| {
                    let trimmed = path.trim();
                    if trimmed.len() > 1 {
                        trimmed.trim_end_matches('/').to_owned()
                    } else {
                        trimmed.to_owned()
                    }
                })
                .or_else(|| first_entry.as_deref().and_then(parent_directory));
            Ok(HostDirectoryListing {
                parent: path.as_deref().and_then(parent_directory),
                path,
                directories,
            })
        })
    }

    /// Verifies a directory without walking every page.
    ///
    /// # Errors
    /// The same path and listing errors as [`Self::host_directory`].
    pub async fn probe_host_directory(
        &self,
        host_id: &str,
        directory: Option<&str>,
    ) -> Result<Option<String>, SessionError> {
        let route = filesystem_route(host_id, directory)?;
        let result = self.get_json(&route, &page_query(None, 1)?).await;
        self.dispatch();
        let page = raw_page(&result?, &route)?;
        Ok(directory.map(str::to_owned).or_else(|| {
            page.data
                .first()?
                .get("path")?
                .as_str()
                .and_then(parent_directory)
        }))
    }

    /// The git worktrees of the repository at `path` on `host_id`, main first; empty when `path` is not in a git repository (the server's 400).
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the other read errors.
    pub async fn host_worktrees(
        &self,
        host_id: &str,
        path: &str,
    ) -> Result<Vec<HostWorktree>, SessionError> {
        dispatched!(self, {
            let route = host_path(host_id, "/worktrees")?;
            let value = match self
                .get_json(&route, &[("path", path.trim().to_owned())])
                .await
            {
                Err(SessionError::HttpStatus { status: 400 }) => return Ok(Vec::new()),
                other => other?,
            };
            let page = as_object(&value, "worktrees")
                .map_err(|detail| SessionError::MalformedResponse { detail })?;
            req_array(page, "data")
                .map_err(malformed(&route))?
                .iter()
                .map(HostWorktree::from_value)
                .collect::<Result<Vec<_>, String>>()
                .map_err(|detail| SessionError::MalformedResponse { detail })
        })
    }

    /// The files and folders in the absolute `directory` on `host_id`, for the new-session `@` menu before a session exists.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request, also for a path that is not absolute or cannot be sent; the read errors; [`SessionError::InvalidPagination`].
    pub async fn host_entries(
        &self,
        host_id: &str,
        directory: &str,
    ) -> Result<Vec<HostEntry>, SessionError> {
        dispatched!(self, {
            let route = filesystem_route(host_id, Some(directory))?;
            self.filesystem_entries(&route)
                .await
                .map(|(entries, _)| entries)
        })
    }

    async fn directories(
        &self,
        path: &str,
    ) -> Result<(Vec<CreationWorkspace>, Option<String>), SessionError> {
        let (entries, first_entry) = self.filesystem_entries(path).await?;
        let directories = entries
            .into_iter()
            .filter(|entry| entry.is_directory)
            .map(|entry| CreationWorkspace {
                path: entry.path,
                name: entry.name,
            })
            .collect();
        Ok((directories, first_entry))
    }

    async fn filesystem_entries(
        &self,
        path: &str,
    ) -> Result<(Vec<HostEntry>, Option<String>), SessionError> {
        let mut first_entry: Option<String> = None;
        let mut results = Vec::new();
        let mut seen = BTreeSet::new();
        let mut cursors = BTreeSet::new();
        let mut after: Option<String> = None;
        let bad = malformed(path);
        loop {
            let query = page_query(after.as_deref(), CATALOG_PAGE_LIMIT)?;
            let value = self.get_json(path, &query).await?;
            let object = as_object(&value, "filesystem page").map_err(&bad)?;
            let entries = req_array(object, "data").map_err(&bad)?;
            let mut last_path = None;
            for entry in entries {
                let entry = as_object(entry, "filesystem entry").map_err(&bad)?;
                let name = opt_str(entry, "name").map_err(&bad)?.unwrap_or_default();
                let entry_path = opt_str(entry, "path").map_err(&bad)?.unwrap_or_default();
                let kind = opt_str(entry, "type").map_err(&bad)?;
                if first_entry.is_none() && entry_path.starts_with('/') {
                    first_entry = Some(entry_path.clone());
                }
                if entry_path.starts_with('/') && seen.insert(entry_path.clone()) {
                    results.push(HostEntry {
                        path: entry_path.clone(),
                        name,
                        is_directory: kind.as_deref() == Some("directory"),
                    });
                }
                last_path = Some(entry_path);
            }
            let has_more = opt_bool(object, "has_more")
                .map_err(&bad)?
                .ok_or_else(|| bad("`has_more` is missing".into()))?;
            if !has_more {
                return Ok((results, first_entry));
            }
            match last_path {
                Some(cursor) if !cursor.is_empty() && cursors.insert(cursor.clone()) => {
                    after = Some(cursor);
                }
                _ => return Err(SessionError::InvalidPagination),
            }
        }
    }

    /// The models the host advertises for `agent_id`'s harness; empty for harnesses without a preview.
    ///
    /// # Errors
    /// [`SessionError::Creation`] when the agent cannot be created on the host, and the read errors.
    pub async fn creation_models(
        &self,
        agent_id: &str,
        host_id: &str,
    ) -> Result<Vec<ModelChoice>, SessionError> {
        dispatched!(self, {
            let catalog = self.catalog().await?;
            if let Some(reason) = catalog.unavailable_reason(agent_id, host_id) {
                return Err(CreationError::Unavailable(reason).into());
            }
            let agent = catalog
                .agent(agent_id)
                .ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?;
            self.models_for(agent, host_id).await
        })
    }

    /// The models `agent_id` can run on a new sandbox of `provider`, from the server's preview for that provider: no host exists yet to ask.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`]; [`SessionError::Creation`] for an agent the catalog does not have; the read errors.
    pub async fn sandbox_creation_models(
        &self,
        agent_id: &str,
        provider: &str,
    ) -> Result<Vec<ModelChoice>, SessionError> {
        dispatched!(self, {
            validate_identifier(agent_id)?;
            validate_identifier(provider)?;
            let catalog = self.catalog().await?;
            let agent = catalog
                .agent(agent_id)
                .ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?;
            if !agent.supports_model_preview() {
                return Ok(Vec::new());
            }
            let harness = agent.harness_id();
            validate_identifier(&harness)?;
            let path =
                format!("/v1/sandbox-providers/{provider}/harnesses/{harness}/model-options");
            self.model_options(&path, &[("agent_id", agent_id.to_owned())], true)
                .await
        })
    }

    pub(crate) async fn models_for(
        &self,
        agent: &CreationAgent,
        host_id: &str,
    ) -> Result<Vec<ModelChoice>, SessionError> {
        if !agent.supports_model_preview() {
            return Ok(Vec::new());
        }
        self.host_model_options(host_id, &agent.harness_id(), true)
            .await
    }

    /// Creates an external-host session for `selection`, re-validating readiness and the model against a fresh catalog first.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`]; [`SessionError::Creation`] with [`CreationError::Unavailable`] (nothing sent), [`CreationError::Rejected`] or [`CreationError::Uncertain`]; [`SessionError::Unauthorized`] (the connection ends); the catalog read errors.
    pub async fn create_session(
        &self,
        selection: &CreationSelection,
        title: &str,
    ) -> Result<CreationReceipt, SessionError> {
        let result = self.create(selection, title, None).await;
        self.dispatch();
        result
    }

    /// Creates a session whose first message, `text`, the caller sends next (with attachments uploaded to it in between).
    ///
    /// # Errors
    /// As [`Self::create_session`].
    pub async fn create_session_for_message(
        &self,
        selection: &CreationSelection,
        title: &str,
        text: &str,
    ) -> Result<CreationReceipt, SessionError> {
        let result = self.create(selection, title, Some(text)).await;
        self.dispatch();
        result
    }

    /// Creates a session, then sends `text` to it.
    ///
    /// # Errors
    /// As [`Self::create_session`].
    pub async fn create_session_and_send(
        &self,
        selection: &CreationSelection,
        title: &str,
        text: &str,
    ) -> Result<CreatedSession, SessionError> {
        dispatched!(self, {
            let receipt = self.create(selection, title, Some(text)).await?;
            self.title_from_first_message(&receipt.session_id, text);
            let first_message = match self.send(&receipt.session_id, text, false).await {
                Ok(sent) => FirstMessage::Sent(sent),
                Err(error) => FirstMessage::Failed(error),
            };
            Ok(CreatedSession {
                receipt,
                first_message,
            })
        })
    }

    /// Sends the first message of a session this client just created, with the attachments staged and uploaded to it, without waiting for its live stream (as [`Self::create_session_and_send`] does).
    ///
    /// # Errors
    /// As [`Self::send_message`] without `StreamNotReady`.
    pub async fn send_first_message(
        &self,
        session_id: &str,
        text: &str,
    ) -> Result<MessageSent, SessionError> {
        self.title_from_first_message(session_id, text);
        let result = self.send(session_id, text, false).await;
        self.dispatch();
        result
    }

    fn title_from_first_message(&self, session_id: &str, text: &str) {
        let Some(title) = first_message_title(text) else {
            return;
        };
        let mut state = lock(&self.state);
        if !state.awaiting_first_message.contains(session_id) {
            return;
        }
        state
            .first_message_titles
            .insert(session_id.to_owned(), title.clone());
        let untitled = state
            .summaries
            .get(session_id)
            .filter(|summary| summary.title == UNTITLED_SESSION)
            .cloned();
        if let Some(mut summary) = untitled {
            summary.title = title;
            let summary = state.record_summary(summary);
            state.cache_summary(&summary);
            state.events.push(ClientEvent::SessionsChanged {
                sessions: vec![summary],
            });
        }
    }

    async fn create(
        &self,
        selection: &CreationSelection,
        title: &str,
        first_message: Option<&str>,
    ) -> Result<CreationReceipt, SessionError> {
        validate_identifier(&selection.host_id)?;
        validate_identifier(&selection.agent_id)?;
        let name = validate_project_and_title(selection.project_id.as_deref(), title)?;
        let catalog = self.catalog().await?;
        if let Some(reason) = catalog.unavailable_reason(&selection.agent_id, &selection.host_id) {
            return Err(CreationError::Unavailable(reason).into());
        }
        let agent = catalog
            .agent(&selection.agent_id)
            .ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?
            .clone();
        let models = if selection.model.is_some() && !selection.smart_routing {
            self.models_for(&agent, &selection.host_id).await?
        } else {
            Vec::new()
        };
        catalog.validate(selection, &models)?;
        let body = creation_body(selection, name, &agent, first_message);
        self.submit_creation(&body).await
    }

    /// Creates a session for `selection`'s agent, effort and approval mode on a new sandbox the server provisions (`host_type: "managed"`) as `target` describes.
    ///
    /// # Errors
    /// As [`Self::create_session`]; [`CreationError::Unavailable`] for a provider the server does not offer or repositories it would refuse.
    pub async fn create_sandbox_session(
        &self,
        selection: &CreationSelection,
        target: &SandboxTarget,
        title: &str,
    ) -> Result<CreationReceipt, SessionError> {
        dispatched!(self, {
            validate_identifier(&selection.agent_id)?;
            let name = validate_project_and_title(selection.project_id.as_deref(), title)?;
            let catalog = self.catalog().await?;
            catalog.validate_sandbox(selection, target)?;
            let agent = catalog
                .agent(&selection.agent_id)
                .ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?
                .clone();
            let mut target = target.clone();
            if !catalog.capabilities.mints_sandbox_host_id {
                target.host_id = None;
            }
            let provider = target
                .provider
                .clone()
                .or_else(|| catalog.capabilities.default_sandbox_provider.clone());
            let mut body = sandbox_creation_body(selection, &target, name, &agent);
            let previewed = provider.filter(|provider| {
                agent.supports_model_preview()
                    && catalog
                        .capabilities
                        .model_preview_providers
                        .contains(provider)
            });
            if let Some(provider) = previewed {
                let revision = self
                    .sandbox_launch_revision(selection, &agent, &provider)
                    .await?;
                if let (Some(revision), Value::Object(fields)) = (revision, &mut body) {
                    fields.insert(
                        "inference_configuration_revision".into(),
                        Value::String(revision),
                    );
                }
            }
            self.submit_creation_refused_as(
                self.prepare("POST", "/v1/sessions", &[], Some(&body))?,
                Refusals::Sandbox,
            )
            .await
        })
    }

    async fn sandbox_launch_revision(
        &self,
        selection: &CreationSelection,
        agent: &CreationAgent,
        provider: &str,
    ) -> Result<Option<String>, SessionError> {
        let preview = match self
            .sandbox_model_preview(provider, &agent.harness_id(), &selection.agent_id)
            .await
        {
            Ok(preview) => preview,
            Err(SessionError::MalformedResponse { .. } | SessionError::HttpStatus { .. }) => {
                return Ok(None);
            }
            Err(error) => return Err(error),
        };
        let chosen = selection
            .model
            .as_deref()
            .filter(|_| !selection.smart_routing);
        if let Some(model) = chosen
            && preview.status == SandboxModelStatus::Ready
            && !preview.models.iter().any(|choice| choice.value() == model)
        {
            return Err(CreationError::Unavailable(
                "This model is no longer offered for the sandbox. Choose a model again.".into(),
            )
            .into());
        }
        Ok(preview.configuration_revision)
    }

    async fn submit_creation(&self, body: &Value) -> Result<CreationReceipt, SessionError> {
        let prepared = self.prepare("POST", "/v1/sessions", &[], Some(body))?;
        self.submit_prepared_creation(prepared).await
    }

    pub(crate) async fn submit_prepared_creation(
        &self,
        prepared: super::requests::Prepared,
    ) -> Result<CreationReceipt, SessionError> {
        self.submit_creation_refused_as(prepared, Refusals::Ordinary)
            .await
    }

    pub(crate) async fn submit_creation_refused_as(
        &self,
        prepared: super::requests::Prepared,
        refusals: Refusals,
    ) -> Result<CreationReceipt, SessionError> {
        let mut request = prepared.request;
        let relay = *lock(&self.native_browser_relay);
        if let Some(advanced) = relay {
            request.headers.push(HttpHeader::new(
                "X-Omnigent-Native-Browser-Relay",
                if advanced { "on" } else { "trusted" },
            ));
        }
        if let Some(timezone) = self.timezone() {
            request
                .headers
                .push(HttpHeader::new(super::TIMEZONE_HEADER, timezone));
        }
        let result = self.transport.send(request).await;
        let mut state = lock(&self.state);
        let response = result.map_err(|_| CreationError::Uncertain)?;
        if state.epoch != prepared.epoch || !state.is_connected() {
            return Err(CreationError::Uncertain.into());
        }
        match response.status {
            401 => {
                state.authentication_failed();
                return Err(SessionError::Unauthorized {
                    reason: error_text(&response.body),
                });
            }
            status @ (400 | 415 | 422) => {
                return Err(CreationError::Rejected {
                    status,
                    message: refusals.message(&response.body, status),
                }
                .into());
            }
            status @ (403 | 409) if refusals != Refusals::Ordinary => {
                return Err(CreationError::Rejected {
                    status,
                    message: refusals.message(&response.body, status),
                }
                .into());
            }
            200..=202 => {}
            _ => return Err(CreationError::Uncertain.into()),
        }
        let id = serde_json::from_slice::<Value>(&response.body)
            .ok()
            .and_then(|value| {
                value
                    .get("id")
                    .or_else(|| value.get("session_id"))
                    .and_then(Value::as_str)
                    .map(str::to_owned)
            })
            .filter(|id| is_identifier(id))
            .ok_or(CreationError::Uncertain)?;
        let summary = decode_snapshot(&response.body).ok().and_then(|decoded| {
            let epoch = state.metadata_epoch(&id);
            state.accept_projection(&decoded.projection, epoch).ok()
        });
        if let Some(summary) = &summary {
            state.events.push(ClientEvent::SessionsChanged {
                sessions: vec![summary.clone()],
            });
        }
        state.events.push(ClientEvent::InventoryInvalidated);
        state.awaiting_first_message.insert(id.clone());
        state.unlisted_creations.insert(id.clone());
        Ok(CreationReceipt {
            session_id: id,
            summary,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Refusals {
    Ordinary,
    Nested,
    Sandbox,
}

impl Refusals {
    fn message(self, body: &[u8], status: u16) -> String {
        match self {
            Self::Ordinary | Self::Sandbox => creation_rejection(body, status),
            Self::Nested => crate::nested_creation::nested_rejection(body, status),
        }
    }
}

fn filesystem_route(host_id: &str, directory: Option<&str>) -> Result<String, SessionError> {
    validate_identifier(host_id)?;
    let Some(path) = directory else {
        return Ok(format!("/v1/hosts/{host_id}/filesystem"));
    };
    let trimmed = path.trim();
    let trimmed = if trimmed.len() > 1 {
        trimmed.trim_end_matches('/')
    } else {
        trimmed
    };
    if !trimmed.starts_with('/') || trimmed.contains(['\0', '?', '#', '%']) {
        return Err(invalid_identifier(path));
    }
    Ok(if trimmed == "/" {
        format!("/v1/hosts/{host_id}/filesystem/")
    } else {
        format!("/v1/hosts/{host_id}/filesystem{trimmed}")
    })
}

const FIRST_MESSAGE_TITLE_CHARS: usize = 60;

pub(crate) fn first_message_title(text: &str) -> Option<String> {
    let collapsed = text
        .lines()
        .filter(|line| !is_attachment_marker(line.trim()))
        .flat_map(str::split_whitespace)
        .collect::<Vec<_>>()
        .join(" ");
    if collapsed.is_empty() {
        return None;
    }
    if collapsed.chars().count() <= FIRST_MESSAGE_TITLE_CHARS {
        return Some(collapsed);
    }
    let kept: String = collapsed
        .chars()
        .take(FIRST_MESSAGE_TITLE_CHARS - 1)
        .collect();
    Some(format!("{}\u{2026}", kept.trim_end()))
}

fn is_attachment_marker(line: &str) -> bool {
    let named = |prefix: &str| {
        line.strip_prefix(prefix)
            .and_then(|rest| rest.strip_suffix(']'))
            .is_some_and(|name| !name.is_empty())
    };
    let unloaded = line
        .strip_prefix("[Attachment ")
        .and_then(|rest| rest.strip_suffix(" could not be loaded]"))
        .is_some_and(|name| !name.is_empty() && !name.contains(']'));
    named("[Attached: ") || named("[Attached file: ") || unloaded
}
