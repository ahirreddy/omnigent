//! Forking a session ("Fork from here", "Clone & start").

use serde_json::{Map, Value};

use super::json::{as_object, opt_str, put_opt};
use super::requests::{acknowledgement, uncertain, validate_identifier};
use super::sessions::{SessionSummary, decode_snapshot_value};
use super::{ClientCore, ClientEvent, SessionError, lock};
use crate::attachments::policy::is_identifier;
use crate::config::session::{
    ModelChoice, SessionConfiguration, canonical_harness, provider_family,
};
use crate::creation::{
    CreationAgent, CreationCatalog, CreationError, CreationGit, CreationHost, CreationReceipt,
    MAX_TITLE_CHARS,
};
use crate::http::HttpTransport;
use crate::macros::{pub_enums, pub_structs};
use crate::sandbox::SandboxModelStatus;

const NATIVE_REBUILD_HARNESSES: [&str; 5] = [
    "claude-native",
    "codex-native",
    "pi-native",
    "hermes-native",
    "qwen-native",
];

const PREAMBLE_HARNESSES: [&str; 3] = ["cursor-native", "devin-native", "opencode-native"];

const FAMILY_HARNESSES: [&str; 6] = [
    "claude-sdk",
    "codex",
    "openai-agents",
    "antigravity",
    "antigravity-native",
    "claude-native",
];

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ForkStart => "Where to start a fork: a directory on a host." {
        pub host_id: String => "The host.",
        pub workspace: String => "Absolute directory on the host.",
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub branch: Option<String> => "A new git worktree branch to start in; `None` starts in the directory itself.",
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct ForkSandbox => "A fork onto a new sandbox the server provisions (`host_type: \"managed\"`)." {
        pub provider: Option<String> => "The sandbox provider; `None` takes the server's default.",
        pub workspaces: Option<Vec<String>> => "`<url>[#<branch>]` repositories to clone; `None` inherits the source's.",
        pub profile: Option<(String, String)> => "The profile to launch with, by id and revision.",
        pub host_id: Option<String> => "A fresh 32-hex id for the sandbox host, for servers that ask clients to name it.",
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct ForkRequest => "What to fork." {
        pub source_id: String => "The session to copy.",
        pub up_to_response_id: Option<String> => "Copy history up to and including this response; `None` copies all of it.",
        pub agent_id: Option<String> => "Agent to bind the fork to; `None` (or the source's own agent) keeps the source's.",
        pub title: Option<String> => "Title; blank lets the server derive `Fork of <title>`.",
        pub start: Option<ForkStart> => "Start the fork on a host; `None` leaves it unbound.",
        pub sandbox: Option<ForkSandbox> => "Fork onto a new sandbox instead of a host; never with `start`.",
        pub model: Option<String> => "The fork's model (`model_override`); `None` keeps the source's.",
        pub reasoning_effort: Option<String> => "The fork's reasoning effort; `None` keeps the source's.",
        pub terminal_launch_args: Option<Vec<String>> => "The launch flags for an approval mode (from `launch_approval_args`); `None` keeps the harness default.",
        pub codex_bypass: bool => "Launch Codex with approvals and its sandbox bypassed (`codex_bypass_sandbox`).",
    }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq)] pub enum RunnerLaunch => "How starting the fork went." {
        NotRequested => "No start was asked for; the fork is unbound.",
        Launched { runner_id: String => "The runner the host is starting." } => "The host accepted the launch.",
        Failed(SessionError) => "The launch failed or its outcome is unknown.",
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] pub struct ForkedSession => "A created fork and its launch." {
        pub receipt: CreationReceipt => "The fork's acknowledgement.",
        pub launch: RunnerLaunch => "The runner launch's outcome.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ForkHost => "A host the fork sheet offers to start the copy on." {
        pub host_id: String => "Host id.",
        pub name: String => "Display name.",
        pub unavailable_reason: Option<String> => "Why the copy cannot start there, or `None` when it can.",
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ForkPlan => "The fork sheet's choices for one source session." {
        pub agents: Vec<CreationAgent> => "The source's agent first (`<name> (same as original)`), then the switch targets.",
        pub agent_id: String => "The preselected agent: the source's.",
        pub directory: String => "The preselected directory: the source's workspace when it is a path, else empty.",
        pub host_id: Option<String> => "The host \"Clone & start\" launches on.",
        pub start_unavailable_reason: Option<String> => "Why \"Clone & start\" is unavailable, or `None` when it is available.",
        pub hosts: Vec<ForkHost> => "The hosts the copy can start on, including its own reusable online sandbox.",
        pub offers_sandbox: bool => "The server can fork onto a new managed sandbox.",
        pub is_coding: bool => "Sessions with a workspace need a destination even when that workspace is a label.",
        pub source_sandbox_provider: Option<String> => "Reuse a managed provider by default when it is still offered.",
    }
}

/// Whether forking into `harness` keeps the source's history.
#[must_use]
pub fn fork_target_carries_history(harness: Option<&str>) -> bool {
    if harness.is_none_or(str::is_empty) {
        return false;
    }
    let canonical = canonical_harness(harness);
    NATIVE_REBUILD_HARNESSES.contains(&canonical.as_str())
        || PREAMBLE_HARNESSES.contains(&canonical.as_str())
        || FAMILY_HARNESSES.contains(&canonical.as_str())
}

/// `name` without any chain of ` (fork <id>)` / ` (switch <id>)` clone suffixes.
#[must_use]
pub fn agent_root_name(name: &str) -> &str {
    let mut current = name;
    while let Some((base, inner)) = current
        .strip_suffix(')')
        .and_then(|stripped| stripped.rsplit_once(" ("))
    {
        let is_clone = ["fork ", "switch "].iter().any(|prefix| {
            inner
                .strip_prefix(prefix)
                .is_some_and(|id| !id.is_empty() && !id.contains(')'))
        });
        if !is_clone {
            break;
        }
        current = base;
    }
    current
}

/// Why `source` cannot be forked from this app, or `None` when it can.
#[must_use]
pub fn fork_unavailable_reason(source: &SessionSummary) -> Option<String> {
    // Fork reads the source and creates a session owned by the caller.
    if source.permission_level.is_some_and(|level| level < 1) {
        return Some("You do not have read access to this session.".to_owned());
    }
    let bound = source
        .configuration
        .as_ref()
        .and_then(|configuration| configuration.agent_id.as_deref())
        .is_some_and(|id| !id.is_empty());
    (!bound).then(|| "This session has no agent to fork.".to_owned())
}

/// The fork sheet's choices for `source`, with the `catalog` when it loaded.
#[must_use]
pub fn fork_plan(source: &SessionSummary, catalog: Option<&CreationCatalog>) -> ForkPlan {
    let configuration = source.configuration.as_ref();
    let source_agent_id = configuration
        .and_then(|configuration| configuration.agent_id.clone())
        .unwrap_or_default();
    let root = agent_root_name(&source.agent_name);
    let mut agents = vec![CreationAgent {
        id: source_agent_id.clone(),
        name: format!("{root} (same as original)"),
        harness: configuration.and_then(|configuration| configuration.harness.clone()),
        description: None,
        ..CreationAgent::default()
    }];
    if let Some(catalog) = catalog {
        agents.extend(
            catalog
                .agents
                .iter()
                .filter(|agent| {
                    agent.id != source_agent_id
                        && agent_root_name(&agent.name) != root
                        && fork_target_carries_history(agent.harness.as_deref())
                })
                .cloned(),
        );
    }
    let workspace = source.workspace.trim();
    let host_id = configuration.and_then(|configuration| configuration.host_id.clone());
    let start_unavailable_reason = start_unavailable_reason(host_id.as_deref(), catalog);
    let source_sandbox_provider = catalog.and_then(|catalog| {
        catalog
            .hosts
            .iter()
            .find(|host| Some(&host.host_id) == host_id.as_ref())
            .and_then(|host| host.sandbox_provider.clone())
    });
    ForkPlan {
        hosts: fork_hosts(host_id.as_deref(), catalog),
        is_coding: !workspace.is_empty(),
        source_sandbox_provider,
        offers_sandbox: catalog.is_some_and(|catalog| catalog.capabilities.managed_sandboxes),
        agents,
        agent_id: source_agent_id,
        directory: if workspace.starts_with('/') {
            workspace.to_owned()
        } else {
            String::new()
        },
        host_id,
        start_unavailable_reason,
    }
}

fn fork_hosts(host_id: Option<&str>, catalog: Option<&CreationCatalog>) -> Vec<ForkHost> {
    let Some(catalog) = catalog else {
        return Vec::new();
    };
    let mut hosts: Vec<ForkHost> = catalog
        .hosts
        .iter()
        .filter(|host| {
            host.sandbox_provider.is_none()
                || (catalog.capabilities.sibling_sessions
                    && host.status == "online"
                    && Some(host.host_id.as_str()) == host_id)
        })
        .map(|host| ForkHost {
            host_id: host.host_id.clone(),
            name: if host.sandbox_provider.is_some() {
                "Same sandbox".into()
            } else {
                host.name.clone()
            },
            unavailable_reason: host_unavailable_reason(
                Some(host),
                catalog.capabilities.sibling_sessions,
            ),
        })
        .collect();
    hosts.sort_by_key(|host| {
        (
            host.unavailable_reason.is_some(),
            Some(host.host_id.as_str()) != host_id,
        )
    });
    hosts
}

fn start_unavailable_reason(
    host_id: Option<&str>,
    catalog: Option<&CreationCatalog>,
) -> Option<String> {
    let Some(host_id) = host_id.filter(|id| !id.is_empty()) else {
        return Some("The original session has no host to start the copy on.".to_owned());
    };
    let Some(catalog) = catalog else {
        return Some("The host list has not loaded.".to_owned());
    };
    host_unavailable_reason(
        catalog.hosts.iter().find(|host| host.host_id == host_id),
        catalog.capabilities.sibling_sessions,
    )
}

fn host_unavailable_reason(host: Option<&CreationHost>, source_sandbox: bool) -> Option<String> {
    let reason = |text: &str| Some(text.to_owned());
    let Some(host) = host else {
        return reason("The original session's host is no longer registered.");
    };
    if host.sandbox_provider.is_some() && !source_sandbox {
        return reason("Starting a copy on a managed sandbox is not available here.");
    }
    if host.status != "online" {
        return reason("Connect this host before starting the copy.");
    }
    None
}

pub_structs! {
    #[derive(Debug, Default, PartialEq, Eq)] pub struct ForkModelCatalog => "The destination's visible choices and any original values they still support." {
        pub models: Vec<ModelChoice> => "Visible model rows for this agent and destination.",
        pub selected_model: Option<String> => "Displayed selection only.",
        pub selected_effort: Option<String> => "Supported original effort for the initially displayed model.",
        pub default_efforts: Vec<String> => "Efforts offered without choosing an explicit model.",
        pub notice: Option<String> => "An advisory listing or inheritance message.",
        pub blocked_reason: Option<String> => "A provider's definitive refusal, distinct from an unavailable listing.",
    }
}

impl ForkModelCatalog {
    fn for_agent(
        agent: &CreationAgent,
        source: &SessionConfiguration,
        models: Vec<ModelChoice>,
    ) -> Self {
        let mut target = SessionConfiguration {
            wrapper: agent.wrapper(),
            models,
            ..SessionConfiguration::default()
        };
        // Older Claude catalogs omit efforts. An explicit empty list still means none.
        if agent.harness_id() == "claude-native" {
            let fallback = SessionConfiguration {
                wrapper: agent.wrapper(),
                ..SessionConfiguration::default()
            }
            .efforts(None);
            for row in &mut target.models {
                row.supported_reasoning_efforts.get_or_insert_with(|| {
                    fallback
                        .iter()
                        .map(|effort| crate::config::session::ReasoningChoice {
                            reasoning_effort: effort.clone(),
                            description: None,
                        })
                        .collect()
                });
            }
        }
        let family = provider_family(agent.harness.as_deref());
        let inherits = source.agent_id.as_ref() == Some(&agent.id)
            || (family.is_some() && family == provider_family(source.harness.as_deref()));
        let selected_model = target
            .models
            .iter()
            .find(|row| inherits && row.matches(source.model_override.as_deref()))
            .map(|row| row.value().to_owned());
        let efforts = target.efforts(selected_model.as_deref());
        Self {
            selected_model,
            selected_effort: source
                .effort
                .clone()
                .filter(|effort| inherits && efforts.contains(effort)),
            default_efforts: target.efforts(None),
            models: target.models,
            ..Self::default()
        }
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// A fork may keep a private or cloned agent absent from the new-session catalog.
    /// # Errors
    /// Invalid identifiers and model listing errors.
    pub async fn fork_models(
        &self,
        agent: &CreationAgent,
        source: &SessionConfiguration,
        host_id: Option<&str>,
        provider: Option<&str>,
    ) -> Result<ForkModelCatalog, SessionError> {
        if !agent.supports_model_preview() {
            return Ok(ForkModelCatalog::default());
        }
        let models = if let Some(host_id) = host_id {
            let result = self.models_for(agent, host_id).await;
            self.dispatch();
            result?
        } else {
            if source.inference_configured == Some(true) {
                return Ok(ForkModelCatalog {
                    notice: Some("The fork keeps the original session’s model settings.".into()),
                    ..ForkModelCatalog::default()
                });
            }
            let capabilities = self.creation_capabilities().await;
            self.dispatch();
            let capabilities = capabilities?;
            let provider = provider.or(capabilities.default_sandbox_provider.as_deref());
            let Some(provider) = capabilities
                .default_model_providers
                .iter()
                .find(|candidate| Some(candidate.as_str()) == provider)
            else {
                return Ok(ForkModelCatalog::default());
            };
            let preview = self
                .sandbox_model_preview(provider, &agent.harness_id(), &agent.id)
                .await?;
            match preview.status {
                SandboxModelStatus::Unsupported => {
                    let reason = preview.error.unwrap_or_else(|| {
                        "No models are available here. Choose another agent or host.".into()
                    });
                    return Ok(ForkModelCatalog {
                        blocked_reason: Some(reason),
                        ..ForkModelCatalog::default()
                    });
                }
                SandboxModelStatus::Unavailable => {
                    let message = preview
                        .error
                        .unwrap_or_else(|| "The sandbox model list is unavailable.".into());
                    return Ok(ForkModelCatalog {
                        notice: Some(message),
                        ..ForkModelCatalog::default()
                    });
                }
                _ => preview.models,
            }
        };
        Ok(ForkModelCatalog::for_agent(agent, source, models))
    }
}

fn fork_body(request: &ForkRequest) -> Value {
    let mut body = Map::new();
    let str_val = |value: &Option<String>| value.clone().map(Value::String);
    let arr_val = |values: &Option<Vec<String>>| {
        values
            .as_ref()
            .map(|items| Value::Array(items.iter().cloned().map(Value::String).collect()))
    };
    put_opt(
        &mut body,
        "title",
        request
            .title
            .as_deref()
            .map(str::trim)
            .filter(|t| !t.is_empty())
            .map(|t| Value::String(t.to_owned())),
    );
    put_opt(&mut body, "agent_id", str_val(&request.agent_id));
    put_opt(
        &mut body,
        "up_to_response_id",
        str_val(&request.up_to_response_id),
    );
    put_opt(&mut body, "model_override", str_val(&request.model));
    put_opt(
        &mut body,
        "reasoning_effort",
        str_val(&request.reasoning_effort),
    );
    put_opt(
        &mut body,
        "terminal_launch_args",
        arr_val(&request.terminal_launch_args),
    );
    if request.codex_bypass {
        body.insert("codex_bypass_sandbox".into(), Value::Bool(true));
    }
    if let Some(sandbox) = &request.sandbox {
        body.insert("host_type".into(), Value::String("managed".into()));
        put_opt(&mut body, "sandbox_provider", str_val(&sandbox.provider));
        if let Some((id, revision)) = &sandbox.profile {
            body.insert("sandbox_profile_id".into(), Value::String(id.clone()));
            body.insert(
                "sandbox_profile_revision".into(),
                Value::String(revision.clone()),
            );
        }
        put_opt(&mut body, "host_id", str_val(&sandbox.host_id));
        put_opt(&mut body, "workspaces", arr_val(&sandbox.workspaces));
    }
    Value::Object(body)
}

fn validate_request(request: &ForkRequest) -> Result<(), SessionError> {
    validate_identifier(&request.source_id)?;
    for id in [&request.up_to_response_id, &request.agent_id]
        .into_iter()
        .flatten()
    {
        validate_identifier(id)?;
    }
    if request
        .title
        .as_deref()
        .is_some_and(|title| title.trim().chars().count() > MAX_TITLE_CHARS)
    {
        return Err(SessionError::InvalidTitle);
    }
    if request.start.is_some() && request.sandbox.is_some() {
        return Err(CreationError::Unavailable(
            "Start the copy on a host or a new sandbox, not both.".to_owned(),
        )
        .into());
    }
    if let Some(start) = &request.start {
        validate_identifier(&start.host_id)?;
        if start
            .branch
            .as_deref()
            .is_some_and(|branch| !crate::creation::is_branch_name(branch))
        {
            return Err(CreationError::Unavailable(
                "Use a valid git branch name for the worktree.".to_owned(),
            )
            .into());
        }
        let path = start.workspace.trim();
        if !path.starts_with('/') || path.contains('\0') {
            return Err(CreationError::Unavailable(
                "Enter an absolute workspace path beginning with /.".to_owned(),
            )
            .into());
        }
    }
    Ok(())
}

impl<T: HttpTransport> ClientCore<T> {
    /// Forks `request.source_id`, then starts the fork when `request.start` is set.
    /// # Errors
    /// Before any write: [`SessionError::InvalidIdentifier`], [`SessionError::InvalidTitle`], and [`CreationError::Unavailable`] for a start path that is not absolute or a host that is unknown, offline or another session's sandbox (with the source and host read errors).
    pub async fn fork_session(&self, request: &ForkRequest) -> Result<ForkedSession, SessionError> {
        self.fork_session_reporting(request, |_| async {}).await
    }

    /// Publishes the copy before the host starts its runner, which may take minutes.
    /// # Errors
    /// As for [`Self::fork_session`].
    pub async fn fork_session_reporting<F: Future<Output = ()>>(
        &self,
        request: &ForkRequest,
        created: impl FnOnce(String) -> F,
    ) -> Result<ForkedSession, SessionError> {
        dispatched!(self, {
            validate_request(request)?;
            let epoch = lock(&self.state).epoch;
            if let Some(start) = &request.start {
                let hosts = self.decoded_hosts(CreationHost::from_value).await?;
                let host = hosts.iter().find(|host| host.host_id == start.host_id);
                // Re-read the source binding before reusing its sandbox; another session's is never a target.
                let source_sandbox = if host
                    .is_some_and(|row| row.sandbox_provider.is_some() && row.status == "online")
                    && self.creation_capabilities().await?.sibling_sessions
                {
                    let (source, _) = self.fetch_snapshot(&request.source_id).await?;
                    source.snapshot.host_id.value() == Some(&start.host_id)
                } else {
                    false
                };
                if let Some(reason) = host_unavailable_reason(host, source_sandbox) {
                    return Err(CreationError::Unavailable(reason).into());
                }
            }
            let mut request = request.clone();
            if let Some(sandbox) = request.sandbox.as_mut()
                && sandbox.host_id.is_some()
                && !self.creation_capabilities().await?.mints_sandbox_host_id
            {
                sandbox.host_id = None;
            }
            let request = &request;
            let path = format!("/v1/sessions/{}/fork", request.source_id);
            let acknowledgement = self.fork_post(epoch, &path, &fork_body(request)).await?;
            let receipt = self.accept_fork(acknowledgement)?;
            self.dispatch();
            created(receipt.session_id.clone()).await;
            let launch = match &request.start {
                None => RunnerLaunch::NotRequested,
                Some(start) => match self.launch_runner(start, &receipt.session_id, epoch).await {
                    Ok(runner_id) => RunnerLaunch::Launched { runner_id },
                    Err(error) => RunnerLaunch::Failed(error),
                },
            };
            Ok(ForkedSession { receipt, launch })
        })
    }

    async fn fork_post(&self, epoch: u64, path: &str, body: &Value) -> Result<Value, SessionError> {
        let prepared = self.prepare("POST", path, &[], Some(body))?;
        if prepared.epoch != epoch {
            return Err(SessionError::NotConnected);
        }
        acknowledgement(path, &self.write(prepared).await?)
    }

    pub(super) fn accept_fork(
        &self,
        acknowledgement: Value,
    ) -> Result<CreationReceipt, SessionError> {
        let id = acknowledgement
            .get("id")
            .and_then(Value::as_str)
            .filter(|id| is_identifier(id))
            .map(str::to_owned)
            .ok_or_else(|| uncertain("the fork acknowledgement has no usable session id"))?;
        let mut state = lock(&self.state);
        // The id is the acknowledgement; a snapshot this client cannot read only leaves the
        // summary to the next list refresh, as for a created session.
        let summary = decode_snapshot_value(acknowledgement)
            .ok()
            .and_then(|decoded| {
                let epoch = state.metadata_epoch(&id);
                state.accept_projection(&decoded.projection, epoch).ok()
            });
        if let Some(summary) = &summary {
            state.events.push(ClientEvent::SessionsChanged {
                sessions: vec![summary.clone()],
            });
        }
        state.events.push(ClientEvent::InventoryInvalidated);
        // A list page the server built before the fork keeps its row, as for a created session.
        state.unlisted_creations.insert(id.clone());
        Ok(CreationReceipt {
            session_id: id,
            summary,
        })
    }

    async fn launch_runner(
        &self,
        start: &ForkStart,
        session_id: &str,
        epoch: u64,
    ) -> Result<String, SessionError> {
        let git = start
            .branch
            .as_deref()
            .map(str::trim)
            .map(|branch| CreationGit {
                branch_name: branch.to_owned(),
                ..CreationGit::default()
            });
        self.launch_session_runner_at_epoch(
            &start.host_id,
            session_id,
            &start.workspace,
            git.as_ref(),
            epoch,
        )
        .await
    }

    pub(super) async fn launch_session_runner(
        &self,
        host_id: &str,
        session_id: &str,
        workspace: &str,
        git: Option<&CreationGit>,
    ) -> Result<String, SessionError> {
        let epoch = lock(&self.state).epoch;
        self.launch_session_runner_at_epoch(host_id, session_id, workspace, git, epoch)
            .await
    }

    async fn launch_session_runner_at_epoch(
        &self,
        host_id: &str,
        session_id: &str,
        workspace: &str,
        git: Option<&CreationGit>,
        epoch: u64,
    ) -> Result<String, SessionError> {
        let mut body = Map::new();
        body.insert("session_id".into(), Value::String(session_id.to_owned()));
        body.insert(
            "workspace".into(),
            Value::String(workspace.trim().to_owned()),
        );
        if let Some(git) = git {
            let mut block = Map::new();
            block.insert(
                "branch_name".into(),
                Value::String(git.branch_name.trim().to_owned()),
            );
            if git.existing_worktree {
                block.insert("existing_worktree".into(), Value::Bool(true));
            } else if let Some(base) = git.base_branch.as_deref().map(str::trim)
                && !base.is_empty()
            {
                block.insert("base_branch".into(), Value::String(base.to_owned()));
            }
            body.insert("git".into(), Value::Object(block));
        }
        let path = format!("/v1/hosts/{host_id}/runners");
        let acknowledgement = self.fork_post(epoch, &path, &Value::Object(body)).await;
        {
            let mut state = lock(&self.state);
            if state.epoch == epoch {
                state.request_rehydration(session_id);
            }
        }
        let acknowledgement = acknowledgement?;
        let object = as_object(&acknowledgement, "runner launch").map_err(uncertain)?;
        opt_str(object, "runner_id")
            .map_err(uncertain)?
            .filter(|id| !id.is_empty())
            .ok_or_else(|| uncertain("the runner launch acknowledgement has no runner id"))
    }
}
