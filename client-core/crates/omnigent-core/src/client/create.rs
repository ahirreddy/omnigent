//! Session creation over REST: host/agent catalog, workspace picker, model preview, and `POST /v1/sessions`.
use super::events::MessageSent;
use super::json::Obj;
use super::requests::{
    decode_list_field, host_path, invalid_identifier, malformed, malformed_detail, page_query,
    validate_identifier, validate_ids,
};
use super::sessions::decode_snapshot;
use super::{ClientCore, ClientEvent, SessionError, lock};
use crate::attachments::policy::is_identifier;
use crate::auth::mode::error_text;
use crate::config::session::ModelChoice;
use crate::creation::{
    CreationAgent, CreationCatalog, CreationError, CreationHost, CreationReceipt,
    CreationSelection, CreationWorkspace, HostDirectoryListing, HostEntry, HostWorktree,
    MAX_TITLE_CHARS, SandboxTarget, creation_body, creation_rejection, merge_user_agents,
    parent_directory, sandbox_creation_body,
};
use crate::http::{HttpHeader, HttpTransport};
use crate::reconcile::UNTITLED_SESSION;
use crate::sandbox::{SandboxModelPreview, SandboxModelStatus};
use omnigent_protocol::Page;
use serde_json::Value;
use std::collections::BTreeSet;
use std::sync::{Arc, Weak};
use std::time::{Duration, Instant};
const CATALOG_PAGE_LIMIT: u32 = 1000;
const USER_AGENT_LIMIT: usize = 50;
const USER_AGENT_PAGES: usize = 5;
const MAX_FS_PAGES: usize = 50;
const HOST_MODELS_TTL: Duration = Duration::from_secs(60);
const FIRST_MESSAGE_TITLE_CHARS: usize = 60;
pub(super) type CatalogRead = futures::lock::Mutex<Option<Result<CreationCatalog, SessionError>>>;
client_enums! {
    #[derive(Debug, Clone, PartialEq)] pub enum FirstMessage { Sent(MessageSent), Failed(SessionError) }
}
client_records! {
    [Clone, PartialEq] pub struct CreatedSession { receipt: CreationReceipt, first_message: FirstMessage }
}
pub(crate) struct RawPage {
    pub(crate) data: Vec<Value>,
    pub(crate) has_more: bool,
    pub(crate) last_id: Option<String>,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Refusals {
    Ordinary,
    Nested,
    Sandbox,
}
impl_fns! {
    RawPage {
        pub(crate) fn next_cursor(&self, after: Option<&str>, seen: &mut BTreeSet<String>) -> Result<Option<String>, SessionError> => {
            let page: Page<()> = Page { data: Vec::new(), first_id: None, last_id: self.last_id.clone(), has_more: self.has_more, page_boundary: None };
            let next = page.next_cursor(after).map_err(|_| SessionError::InvalidPagination)?.map(str::to_owned);
            if let Some(cursor) = &next && !seen.insert(cursor.clone()) { return Err(SessionError::InvalidPagination); }
            Ok(next)
        };
    }
    Refusals {
        fn message(self, body: &[u8], status: u16) -> String => match self {
            Self::Ordinary | Self::Sandbox => creation_rejection(body, status),
            Self::Nested => crate::nested_creation::nested_rejection(body, status),
        };
    }
}
fns! {
    fn model_rows(path: &str, obj: Obj<'_>, by_value: bool) -> Result<Vec<ModelChoice>, SessionError> => {
        let (mut seen, mut result) = (BTreeSet::new(), Vec::new());
        for model in obj.req_arr("models").map_err(malformed(path))? {
            let c = ModelChoice::from_value(model).map_err(malformed(path))?;
            let usable = !c.id.is_empty() && (!by_value || (!c.value().is_empty() && c.hidden != Some(true)));
            let key = if by_value { c.value().to_owned() } else { c.id.clone() };
            if usable && seen.insert(key) { result.push(c); }
        }
        Ok(result)
    };
    fn dedup_hosts(rows: &[Value]) -> Result<Vec<CreationHost>, SessionError> => {
        let (mut seen, mut hosts) = (BTreeSet::new(), Vec::with_capacity(rows.len()));
        for row in rows {
            let h = CreationHost::from_value(row).map_err(malformed_detail)?;
            if !h.host_id.is_empty() && seen.insert(h.host_id.clone()) { hosts.push(h); }
        }
        Ok(hosts)
    };
    pub(super) fn validate_project_and_title<'a>(project_id: Option<&str>, title: &'a str) -> Result<&'a str, SessionError> => {
        if let Some(p) = project_id { validate_identifier(p)?; }
        let name = title.trim();
        if name.chars().count() > MAX_TITLE_CHARS {
            return Err(CreationError::Unavailable("Use a session name of 120 characters or fewer.".into()).into());
        }
        Ok(name)
    };
    pub(crate) fn raw_page(value: &Value, context: &str) -> Result<RawPage, SessionError> => {
        let bad = malformed(context);
        let obj = Obj::of(value, "page").map_err(&bad)?;
        Ok(RawPage {
            data: obj.req_arr("data").map_err(&bad)?.clone(),
            has_more: obj.opt_bool("has_more").map_err(&bad)?.ok_or_else(|| bad("`has_more` is missing".into()))?,
            last_id: obj.str("last_id").map_err(&bad)?,
        })
    };
    fn filesystem_route(host_id: &str, directory: Option<&str>) -> Result<String, SessionError> => {
        validate_identifier(host_id)?;
        let Some(path) = directory else { return Ok(format!("/v1/hosts/{host_id}/filesystem")); };
        let trimmed = path.trim();
        let trimmed = if trimmed.len() > 1 { trimmed.trim_end_matches('/') } else { trimmed };
        if !trimmed.starts_with('/') || trimmed.contains(['\0', '?', '#', '%']) { return Err(invalid_identifier(path)); }
        Ok(if trimmed == "/" { format!("/v1/hosts/{host_id}/filesystem/") } else { format!("/v1/hosts/{host_id}/filesystem{trimmed}") })
    };
    pub(crate) fn first_message_title(text: &str) -> Option<String> => {
        let collapsed = text.lines().filter(|l| !is_attachment_marker(l.trim())).flat_map(str::split_whitespace).collect::<Vec<_>>().join(" ");
        if collapsed.is_empty() { return None; }
        if collapsed.chars().count() <= FIRST_MESSAGE_TITLE_CHARS { return Some(collapsed); }
        let kept: String = collapsed.chars().take(FIRST_MESSAGE_TITLE_CHARS - 1).collect();
        Some(format!("{}\u{2026}", kept.trim_end()))
    };
    fn is_attachment_marker(line: &str) -> bool => {
        let named = |p: &str| line.strip_prefix(p).and_then(|r| r.strip_suffix(']')).is_some_and(|n| !n.is_empty());
        let unloaded = line.strip_prefix("[Attachment ").and_then(|r| r.strip_suffix(" could not be loaded]")).is_some_and(|n| !n.is_empty() && !n.contains(']'));
        named("[Attached: ") || named("[Attached file: ") || unloaded
    };
}
impl<T: HttpTransport> ClientCore<T> {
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
}
client_methods! {
    pub(crate) async fn agent_rows(&self) -> Vec<Value> =>
        self.collect_pages("/v1/agents", &page_query(None, CATALOG_PAGE_LIMIT)?, usize::MAX, |v, after| {
            let p = raw_page(v, "/v1/agents")?;
            let next = p.next_cursor(after, &mut BTreeSet::new())?;
            Ok((p.data, next))
        }).await;
    pub(crate) async fn user_agent_rows(&self) -> Vec<Value> => {
        let epoch = lock(&self.state).epoch;
        let (mut rows, mut names, mut after, mut cursors) = (Vec::new(), BTreeSet::new(), None::<String>, BTreeSet::new());
        for _ in 0..USER_AGENT_PAGES {
            let mut query = vec![("scope", "user".to_owned()), ("limit", USER_AGENT_LIMIT.to_string())];
            if let Some(c) = &after { query.push(("after", c.clone())); }
            let page = raw_page(&self.get_json("/v1/agents", &query).await?, "/v1/agents?scope=user")?;
            if !self.is_current_epoch(epoch) { return Err(SessionError::NotConnected); }
            let next = page.next_cursor(after.as_deref(), &mut cursors)?;
            for row in page.data {
                let name = row.get("name").and_then(Value::as_str).map(|n| super::fork::agent_root_name(n).to_owned()).unwrap_or_default();
                if names.len() >= USER_AGENT_LIMIT && !names.contains(&name) { continue; }
                names.insert(name);
                rows.push(row);
            }
            match next { Some(c) if names.len() < USER_AGENT_LIMIT => after = Some(c), _ => break }
        }
        Ok(rows)
    };
    pub(crate) async fn creation_capabilities(&self) -> CreationCatalog => {
        let value = self.server_info(super::requests::InfoReadMode::Share).await?;
        self.record_attachment_policy(&value);
        CreationCatalog::from_info(&value).map_err(malformed_detail)
    };
    pub(crate) async fn host_rows(&self) -> Vec<Value> => {
        let value = self.get_json("/v1/hosts", &[]).await?;
        Ok(Obj::of(&value, "/v1/hosts").map_err(malformed_detail)?.req_arr("hosts").map_err(malformed("/v1/hosts"))?.clone())
    };
    pub async fn hosts(&self) -> Vec<CreationHost> => dispatch!(self, self.host_rows().await.and_then(|r| dedup_hosts(&r)));
    pub(crate) async fn host_model_options(&self, host_id: &str, harness: &str, by_value: bool) -> Vec<ModelChoice> => {
        validate_ids(&[host_id, harness])?;
        self.model_options(&format!("/v1/hosts/{host_id}/harnesses/{harness}/model-options"), &[], by_value).await
    };
    async fn model_options(&self, path: &str, query: &[(&str, String)], by_value: bool) -> Vec<ModelChoice> =>
        model_rows(path, Obj::of(&self.get_json(path, query).await?, "model options").map_err(malformed(path))?, by_value);
    pub dispatched sandbox_model_preview(&self, provider: &str, harness: &str, agent_id: &str) -> SandboxModelPreview => {
        validate_ids(&[provider, harness, agent_id])?;
        let path = format!("/v1/sandbox-providers/{provider}/harnesses/{harness}/model-options");
        let value = self.get_json(&path, &[("agent_id", agent_id.to_owned())]).await?;
        let bad = malformed(&path);
        let obj = Obj::of(&value, "model options").map_err(&bad)?;
        let models = model_rows(&path, obj, true)?;
        let status = SandboxModelStatus::from_wire(obj.str("status").map_err(&bad)?.as_deref(), !models.is_empty());
        Ok(SandboxModelPreview {
            models: if status == SandboxModelStatus::Ready { models } else { Vec::new() },
            configured: obj.bool("configured").map_err(&bad)?, status,
            error: obj.trimmed("error").map_err(&bad)?.map(|s| s.trim().to_owned()),
            configuration_revision: obj.non_empty("configuration_revision").map_err(&bad)?,
        })
    };
    pub async fn creation_catalog(&self) -> CreationCatalog => dispatch!(self, self.catalog().await);
    async fn fetch_catalog(&self) -> CreationCatalog => {
        let ((mut catalog, user_rows), host_rows, agent_rows) = futures::future::try_join3(
            async {
                let caps = self.creation_capabilities().await?;
                let user = if caps.agent_install { self.user_agent_rows().await? } else { Vec::new() };
                Ok((caps, user))
            },
            self.host_rows(),
            self.agent_rows(),
        ).await?;
        let hosts = dedup_hosts(&host_rows)?;
        let decode = |rows: Vec<Value>| rows.iter().map(CreationAgent::from_value).collect::<Result<Vec<_>, String>>().map_err(malformed_detail);
        let mut seen = BTreeSet::new();
        let mut agents: Vec<_> = decode(agent_rows)?.into_iter().filter(|a| !a.id.is_empty() && seen.insert(a.id.clone())).collect();
        if catalog.agent_install {
            let user = decode(user_rows)?.into_iter().filter(|a| !a.id.is_empty()).collect();
            agents.extend(merge_user_agents(&agents, user));
        }
        catalog.hosts = hosts;
        catalog.agents = catalog.curated(agents);
        Ok(catalog)
    };
    pub(crate) async fn catalog(&self) -> CreationCatalog => {
        let (flight, epoch, revision) = {
            let mut state = lock(&self.state);
            if !state.is_connected() { return Err(SessionError::NotConnected); }
            let flight = if let Some(f) = state.catalog_read.upgrade() { f } else {
                let f = Arc::new(CatalogRead::default());
                state.catalog_read = Arc::downgrade(&f);
                f
            };
            (flight, state.epoch, state.bearer_revision)
        };
        let mut result = flight.lock().await;
        {
            let state = lock(&self.state);
            if state.epoch != epoch || state.bearer_revision != revision || !state.is_connected() {
                return Err(SessionError::NotConnected);
            }
        }
        if let Some(previous) = &*result { return previous.clone(); }
        let fetched = self.fetch_catalog().await;
        let mut state = lock(&self.state);
        if Weak::ptr_eq(&state.catalog_read, &Arc::downgrade(&flight)) { state.catalog_read = Weak::new(); }
        if fetched.is_ok() && (state.epoch != epoch || state.bearer_revision != revision || !state.is_connected()) {
            return Err(SessionError::NotConnected);
        }
        if let Ok(catalog) = &fetched {
            state.creation_catalog = Some(catalog.clone());
            state.host_models.clear();
        }
        result.replace(fetched.clone());
        fetched
    };
    pub(super) async fn cached_or_fetch_catalog(&self) -> (CreationCatalog, bool) => {
        if let Some(catalog) = lock(&self.state).creation_catalog.clone() {
            return Ok((catalog, true));
        }
        Ok((self.fetch_catalog().await?, false))
    };
    pub(super) fn cached_host_models(&self, host_id: &str, harness: &str) -> Option<Vec<ModelChoice>> => {
        let state = lock(&self.state);
        let (fetched_at, models) = state.host_models.get(&(host_id.to_owned(), harness.to_owned()))?;
        (fetched_at.elapsed() <= HOST_MODELS_TTL).then(|| models.clone())
    };
    pub(super) fn record_host_models(&self, epoch: u64, host_id: &str, harness: &str, models: &[ModelChoice]) => {
        let mut state = lock(&self.state);
        if state.epoch == epoch && state.is_connected() && state.creation_catalog.is_some() {
            state.host_models.insert((host_id.to_owned(), harness.to_owned()), (Instant::now(), models.to_vec()));
        }
    };
    pub dispatched creation_workspaces(&self, host_id: &str) -> Vec<CreationWorkspace> =>
        self.directories(&host_path(host_id, "/filesystem")?).await.map(|(d, _)| d);
    pub dispatched host_directory(&self, host_id: &str, directory: Option<&str>) -> HostDirectoryListing => {
        let (directories, first_entry) = self.directories(&filesystem_route(host_id, directory)?).await?;
        let path = directory
            .map(|p| { let t = p.trim(); if t.len() > 1 { t.trim_end_matches('/').to_owned() } else { t.to_owned() } })
            .or_else(|| first_entry.as_deref().and_then(parent_directory));
        Ok(HostDirectoryListing { parent: path.as_deref().and_then(parent_directory), path, directories })
    };
    pub async fn probe_host_directory(&self, host_id: &str, directory: Option<&str>) -> Option<String> => {
        let route = filesystem_route(host_id, directory)?;
        let page = raw_page(&dispatch!(self, self.get_json(&route, &page_query(None, 1)?).await)?, &route)?;
        Ok(directory.map(str::to_owned).or_else(|| page.data.first()?.get("path")?.as_str().and_then(parent_directory)))
    };
    pub dispatched host_worktrees(&self, host_id: &str, path: &str) -> Vec<HostWorktree> => {
        let route = host_path(host_id, "/worktrees")?;
        let value = match self.get_json(&route, &[("path", path.trim().to_owned())]).await {
            Err(SessionError::HttpStatus { status: 400 }) => return Ok(Vec::new()),
            other => other?,
        };
        decode_list_field(&value, &route, "data", HostWorktree::from_value)
    };
    pub dispatched host_entries(&self, host_id: &str, directory: &str) -> Vec<HostEntry> =>
        self.filesystem_entries(&filesystem_route(host_id, Some(directory))?).await.map(|(e, _)| e);
    async fn directories(&self, path: &str) -> (Vec<CreationWorkspace>, Option<String>) => {
        let (entries, first) = self.filesystem_entries(path).await?;
        Ok((entries.into_iter().filter(|e| e.is_directory).map(|e| CreationWorkspace { path: e.path, name: e.name }).collect(), first))
    };
    async fn filesystem_entries(&self, path: &str) -> (Vec<HostEntry>, Option<String>) => {
        let epoch = lock(&self.state).epoch;
        let (mut first, mut results, mut seen, mut cursors, mut after, bad) = (None, Vec::new(), BTreeSet::new(), BTreeSet::new(), None::<String>, malformed(path));
        for _ in 0..MAX_FS_PAGES {
            let value = self.get_json(path, &page_query(after.as_deref(), CATALOG_PAGE_LIMIT)?).await?;
            if !self.is_current_epoch(epoch) { return Err(SessionError::NotConnected); }
            let obj = Obj::of(&value, "filesystem page").map_err(&bad)?;
            let mut last_path = None;
            for entry in obj.req_arr("data").map_err(&bad)? {
                let e = Obj::of(entry, "filesystem entry").map_err(&bad)?;
                let (name, entry_path, kind) = (e.str_or("name").map_err(&bad)?, e.str_or("path").map_err(&bad)?, e.str("type").map_err(&bad)?);
                if first.is_none() && entry_path.starts_with('/') { first = Some(entry_path.clone()); }
                if entry_path.starts_with('/') && seen.insert(entry_path.clone()) {
                    results.push(HostEntry { path: entry_path.clone(), name, is_directory: kind.as_deref() == Some("directory") });
                }
                last_path = Some(entry_path);
            }
            if !obj.opt_bool("has_more").map_err(&bad)?.ok_or_else(|| bad("`has_more` is missing".into()))? { return Ok((results, first)); }
            match last_path { Some(c) if !c.is_empty() && cursors.insert(c.clone()) => after = Some(c), _ => return Err(SessionError::InvalidPagination) }
        }
        Ok((results, first))
    };
    pub dispatched creation_models(&self, agent_id: &str, host_id: &str) -> Vec<ModelChoice> => {
        validate_ids(&[agent_id, host_id])?;
        let epoch = lock(&self.state).epoch;
        let (mut catalog, from_cache) = self.cached_or_fetch_catalog().await?;
        if from_cache && (catalog.agent(agent_id).is_none() || catalog.unavailable_reason(agent_id, host_id).is_some()) {
            catalog = self.catalog().await?;
        }
        if let Some(reason) = catalog.unavailable_reason(agent_id, host_id) { return Err(CreationError::Unavailable(reason).into()); }
        let agent = catalog.agent(agent_id).ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?;
        let models = self.models_for(agent, host_id).await?;
        self.record_host_models(epoch, host_id, &agent.harness_id(), &models);
        Ok(models)
    };
    pub dispatched sandbox_creation_models(&self, agent_id: &str, provider: &str) -> Vec<ModelChoice> => {
        validate_ids(&[agent_id, provider])?;
        let (mut catalog, from_cache) = self.cached_or_fetch_catalog().await?;
        if from_cache && catalog.agent(agent_id).is_none() {
            catalog = self.catalog().await?;
        }
        let agent = catalog.agent(agent_id).ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?;
        if !agent.supports_model_preview() || !catalog.model_preview_providers.iter().any(|p| p == provider) {
            return Ok(Vec::new());
        }
        let harness = agent.harness_id();
        validate_identifier(&harness)?;
        Ok(self.sandbox_model_preview(provider, &harness, agent_id).await?.models)
    };
    pub(crate) async fn models_for(&self, agent: &CreationAgent, host_id: &str) -> Vec<ModelChoice> =>
        if agent.supports_model_preview() { self.host_model_options(host_id, &agent.harness_id(), true).await } else { Ok(Vec::new()) };
    pub async fn create_session(&self, selection: &CreationSelection, title: &str) -> CreationReceipt => dispatch!(self, self.create(selection, title, None).await);
    pub async fn create_session_for_message(&self, selection: &CreationSelection, title: &str, text: &str) -> CreationReceipt => dispatch!(self, self.create(selection, title, Some(text)).await);
    pub dispatched create_session_and_send(&self, selection: &CreationSelection, title: &str, text: &str) -> CreatedSession => {
        let receipt = self.create(selection, title, Some(text)).await?;
        self.title_from_first_message(&receipt.session_id, text);
        let first_message = match self.send(&receipt.session_id, text, false).await { Ok(s) => FirstMessage::Sent(s), Err(e) => FirstMessage::Failed(e) };
        Ok(CreatedSession { receipt, first_message })
    };
    pub async fn send_first_message(&self, session_id: &str, text: &str) -> MessageSent => {
        self.title_from_first_message(session_id, text);
        dispatch!(self, self.send(session_id, text, false).await)
    };
    fn title_from_first_message(&self, session_id: &str, text: &str) => {
        let Some(title) = first_message_title(text) else { return; };
        let mut state = lock(&self.state);
        if !state.awaiting_first_message.contains(session_id) { return; }
        state.first_message_titles.insert(session_id.to_owned(), title.clone());
        if let Some(mut summary) = state.summaries.get(session_id).filter(|s| s.title == UNTITLED_SESSION).cloned() {
            summary.title = title;
            let summary = state.record_summary(summary);
            state.cache_summary(&summary);
            state.events.push(ClientEvent::SessionsChanged { sessions: vec![summary] });
        }
    };
    async fn create(&self, selection: &CreationSelection, title: &str, first_message: Option<&str>) -> CreationReceipt => {
        validate_ids(&[&selection.host_id, &selection.agent_id])?;
        let name = validate_project_and_title(selection.project_id.as_deref(), title)?;
        let epoch = lock(&self.state).epoch;
        let (mut catalog, from_cache) = self.cached_or_fetch_catalog().await?;
        if from_cache && (catalog.agent(&selection.agent_id).is_none() || catalog.unavailable_reason(&selection.agent_id, &selection.host_id).is_some()) {
            catalog = self.catalog().await?;
        }
        if let Some(reason) = catalog.unavailable_reason(&selection.agent_id, &selection.host_id) { return Err(CreationError::Unavailable(reason).into()); }
        let agent = catalog.agent(&selection.agent_id).ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?.clone();
        let models = if let Some(wanted) = selection.model.as_deref().filter(|_| !selection.smart_routing) {
            let harness = agent.harness_id();
            match self.cached_host_models(&selection.host_id, &harness) {
                Some(cached) if cached.iter().any(|c| c.value() == wanted) => cached,
                _ => {
                    let fresh = self.models_for(&agent, &selection.host_id).await?;
                    self.record_host_models(epoch, &selection.host_id, &harness, &fresh);
                    fresh
                }
            }
        } else { Vec::new() };
        catalog.validate(selection, &models)?;
        self.submit_creation(&creation_body(selection, name, &agent, first_message)).await
    };
    pub dispatched create_sandbox_session(&self, selection: &CreationSelection, target: &SandboxTarget, title: &str) -> CreationReceipt => {
        validate_identifier(&selection.agent_id)?;
        let name = validate_project_and_title(selection.project_id.as_deref(), title)?;
        let (mut catalog, from_cache) = self.cached_or_fetch_catalog().await?;
        if from_cache && (catalog.agent(&selection.agent_id).is_none() || catalog.validate_sandbox(selection, target).is_err()) {
            catalog = self.catalog().await?;
        }
        catalog.validate_sandbox(selection, target)?;
        let agent = catalog.agent(&selection.agent_id).ok_or_else(|| CreationError::Unavailable("Choose a registered agent.".into()))?.clone();
        let mut target = target.clone();
        if !catalog.mints_sandbox_host_id { target.host_id = None; }
        let mut body = sandbox_creation_body(selection, &target, name, &agent);
        if let Some(provider) = Self::sandbox_revision_provider(&catalog, &target, &agent)
            && let (Some(rev), Value::Object(fields)) = (self.sandbox_launch_revision(selection, &agent, &provider).await?, &mut body)
        {
            fields.insert("inference_configuration_revision".into(), Value::String(rev));
        }
        self.submit_creation_refused_as(self.prepare("POST", "/v1/sessions", &[], Some(&body))?, Refusals::Sandbox).await
    };
    pub(super) fn sandbox_revision_provider(catalog: &CreationCatalog, target: &SandboxTarget, agent: &CreationAgent) -> Option<String> =>
        target.provider.clone().or_else(|| catalog.default_sandbox_provider.clone())
            .filter(|p| agent.supports_model_preview() && catalog.model_preview_providers.contains(p));
    pub(super) async fn sandbox_launch_revision(&self, selection: &CreationSelection, agent: &CreationAgent, provider: &str) -> Option<String> => {
        let preview = match self.sandbox_model_preview(provider, &agent.harness_id(), &selection.agent_id).await {
            Ok(p) => p,
            Err(SessionError::MalformedResponse { .. } | SessionError::HttpStatus { .. }) => return Ok(None),
            Err(e) => return Err(e),
        };
        if let Some(model) = selection.model.as_deref().filter(|_| !selection.smart_routing)
            && preview.status == SandboxModelStatus::Ready && !preview.models.iter().any(|c| c.value() == model)
        {
            return Err(CreationError::Unavailable("This model is no longer offered for the sandbox. Choose a model again.".into()).into());
        }
        Ok(preview.configuration_revision)
    };
    async fn submit_creation(&self, body: &Value) -> CreationReceipt => self.submit_prepared_creation(self.prepare("POST", "/v1/sessions", &[], Some(body))?).await;
    pub(crate) async fn submit_prepared_creation(&self, prepared: super::requests::Prepared) -> CreationReceipt => self.submit_creation_refused_as(prepared, Refusals::Ordinary).await;
    pub(crate) async fn submit_creation_refused_as(&self, prepared: super::requests::Prepared, refusals: Refusals) -> CreationReceipt => {
        let mut request = prepared.request;
        let relay = *lock(&self.native_browser_relay);
        if let Some(advanced) = relay {
            request.headers.push(HttpHeader::new("X-Omnigent-Native-Browser-Relay", if advanced { "on" } else { "trusted" }));
        }
        if let Some(tz) = self.timezone() { request.headers.push(HttpHeader::new(super::TIMEZONE_HEADER, tz)); }
        let result = self.send_routed(request, prepared.addressing).await;
        let mut state = lock(&self.state);
        let response = result.map_err(|_| CreationError::Uncertain)?;
        if state.epoch != prepared.epoch || !state.is_connected() { return Err(CreationError::Uncertain.into()); }
        match response.status {
            401 => { state.authentication_failed(); return Err(SessionError::Unauthorized { reason: error_text(&response.body) }); }
            status if matches!(status, 400 | 415 | 422) || (matches!(status, 403 | 409) && refusals != Refusals::Ordinary) =>
                return Err(CreationError::Rejected { status, message: refusals.message(&response.body, status) }.into()),
            200..=202 => {}
            _ => return Err(CreationError::Uncertain.into()),
        }
        let id = serde_json::from_slice::<Value>(&response.body).ok()
            .and_then(|v| v.get("id").or_else(|| v.get("session_id")).and_then(Value::as_str).map(str::to_owned))
            .filter(|id| is_identifier(id)).ok_or(CreationError::Uncertain)?;
        Ok(state.record_created_session(id, decode_snapshot(&response.body).ok(), true))
    };
}
