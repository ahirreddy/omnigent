//! Forking a session ("Fork from here", "Clone & start").
//!
//! `POST /v1/sessions/{id}/fork`, optionally truncated after one response, then optionally
//! `POST /v1/hosts/{host_id}/runners` to start the copy in a directory on a host.
//!
//! The fork `POST` is not idempotent: a 4xx is a definite rejection, while a lost connection, a
//! 5xx or an acknowledgement without a usable id is [`SessionError::DeliveryUncertain`] (the
//! fork may exist) and is never retried. Once the fork exists the result is `Ok`; a failed
//! runner launch is reported in [`ForkedSession::launch`], so the caller opens the fork and
//! shows the launch error instead of forking again.
//!
//! [`fork_plan`] derives the fork sheet's choices from the source session and the creation
//! catalog, mirroring the web's `ForkSessionDialog`: the source's own agent first, then the
//! catalog agents whose harness keeps the copied history (`forkTargetCarriesHistory`).

use serde_json::{Map, Value};

use super::json::{as_object, opt_str};
use super::requests::{acknowledgement, validate_identifier};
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
use crate::sandbox::SandboxModelStatus;

/// Native harnesses whose runner rebuilds a resumable transcript from the copied items. Mirrors
/// the server's `_FORK_HISTORY_NATIVE_HARNESSES`.
const NATIVE_REBUILD_HARNESSES: [&str; 5] = [
    "claude-native",
    "codex-native",
    "pi-native",
    "hermes-native",
    "qwen-native",
];

/// Native harnesses that replay the copied history as a preamble on the first message.
const PREAMBLE_HARNESSES: [&str; 3] = ["cursor-native", "devin-native", "opencode-native"];

/// Harnesses with a known provider family, which replay the transcript as model context.
const FAMILY_HARNESSES: [&str; 6] = [
    "claude-sdk",
    "codex",
    "openai-agents",
    "antigravity",
    "antigravity-native",
    "claude-native",
];

/// Where to start a fork: a directory on a host.
#[derive(Debug, Clone, Default, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct ForkStart {
    /// The host.
    pub host_id: String,
    /// Absolute directory on the host.
    pub workspace: String,
    /// A new git worktree branch to start in; `None` starts in the directory itself.
    #[cfg_attr(feature = "uniffi", uniffi(default))]
    pub branch: Option<String>,
}

/// A fork onto a new sandbox the server provisions (`host_type: "managed"`).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ForkSandbox {
    /// The sandbox provider; `None` takes the server's default.
    pub provider: Option<String>,
    /// `<url>[#<branch>]` repositories to clone; `None` inherits the source's.
    pub workspaces: Option<Vec<String>>,
    /// The profile to launch with, by id and revision.
    pub profile: Option<(String, String)>,
    /// A fresh 32-hex id for the sandbox host, for servers that ask clients to name it.
    pub host_id: Option<String>,
}

/// What to fork.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ForkRequest {
    /// The session to copy.
    pub source_id: String,
    /// Copy history up to and including this response; `None` copies all of it.
    pub up_to_response_id: Option<String>,
    /// Agent to bind the fork to; `None` (or the source's own agent) keeps the source's.
    pub agent_id: Option<String>,
    /// Title; blank lets the server derive `Fork of <title>`.
    pub title: Option<String>,
    /// Start the fork on a host; `None` leaves it unbound.
    pub start: Option<ForkStart>,
    /// Fork onto a new sandbox instead of a host; never with `start`.
    pub sandbox: Option<ForkSandbox>,
    /// The fork's model (`model_override`); `None` keeps the source's.
    pub model: Option<String>,
    /// The fork's reasoning effort; `None` keeps the source's.
    pub reasoning_effort: Option<String>,
    /// The launch flags for an approval mode (from `launch_approval_args`); `None` keeps the
    /// harness default.
    pub terminal_launch_args: Option<Vec<String>>,
    /// Launch Codex with approvals and its sandbox bypassed (`codex_bypass_sandbox`).
    pub codex_bypass: bool,
}

/// How starting the fork went.
#[derive(Debug, Clone, PartialEq)]
pub enum RunnerLaunch {
    /// No start was asked for; the fork is unbound.
    NotRequested,
    /// The host accepted the launch.
    Launched {
        /// The runner the host is starting.
        runner_id: String,
    },
    /// The launch failed or its outcome is unknown. The fork exists: open it, never fork again.
    Failed(SessionError),
}

/// A created fork and its launch.
#[derive(Debug, Clone, PartialEq)]
pub struct ForkedSession {
    /// The fork's acknowledgement.
    pub receipt: CreationReceipt,
    /// The runner launch's outcome.
    pub launch: RunnerLaunch,
}

/// A host the fork sheet offers to start the copy on.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct ForkHost {
    /// Host id.
    pub host_id: String,
    /// Display name.
    pub name: String,
    /// Why the copy cannot start there, or `None` when it can.
    pub unavailable_reason: Option<String>,
}

/// The fork sheet's choices for one source session.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ForkPlan {
    /// The source's agent first (`<name> (same as original)`), then the switch targets.
    pub agents: Vec<CreationAgent>,
    /// The preselected agent: the source's.
    pub agent_id: String,
    /// The preselected directory: the source's workspace when it is a path, else empty.
    pub directory: String,
    /// The host "Clone & start" launches on.
    pub host_id: Option<String>,
    /// Why "Clone & start" is unavailable, or `None` when it is available.
    pub start_unavailable_reason: Option<String>,
    /// The hosts the copy can start on, including its own reusable online sandbox.
    pub hosts: Vec<ForkHost>,
    /// The server can fork onto a new managed sandbox.
    pub offers_sandbox: bool,
    /// Sessions with a workspace need a destination even when that workspace is a label.
    pub is_coding: bool,
    /// Reuse a managed provider by default when it is still offered.
    pub source_sandbox_provider: Option<String>,
}

/// Whether forking into `harness` keeps the source's history. Unknown harnesses do not.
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

/// The destination's visible choices and any original values they still support.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct ForkModelCatalog {
    /// Visible model rows for this agent and destination.
    pub models: Vec<ModelChoice>,
    /// Displayed selection only. Untouched values stay out of the fork request.
    pub selected_model: Option<String>,
    /// Supported original effort for the initially displayed model.
    pub selected_effort: Option<String>,
    /// Efforts offered without choosing an explicit model.
    pub default_efforts: Vec<String>,
    /// An advisory listing or inheritance message.
    pub notice: Option<String>,
    /// A provider's definitive refusal, distinct from an unavailable listing.
    pub blocked_reason: Option<String>,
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
    /// Read the chosen host's harness directly, or the new sandbox's advertised defaults.
    ///
    /// # Errors
    ///
    /// Invalid identifiers and model listing errors. A failed read is advisory.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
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

/// The `POST /v1/sessions/{id}/fork` body.
fn fork_body(request: &ForkRequest) -> Value {
    let mut body = Map::new();
    if let Some(title) = request
        .title
        .as_deref()
        .map(str::trim)
        .filter(|t| !t.is_empty())
    {
        body.insert("title".into(), Value::String(title.to_owned()));
    }
    if let Some(agent_id) = &request.agent_id {
        body.insert("agent_id".into(), Value::String(agent_id.clone()));
    }
    if let Some(response_id) = &request.up_to_response_id {
        body.insert(
            "up_to_response_id".into(),
            Value::String(response_id.clone()),
        );
    }
    if let Some(model) = &request.model {
        body.insert("model_override".into(), Value::String(model.clone()));
    }
    if let Some(effort) = &request.reasoning_effort {
        body.insert("reasoning_effort".into(), Value::String(effort.clone()));
    }
    if let Some(args) = &request.terminal_launch_args {
        body.insert(
            "terminal_launch_args".into(),
            Value::Array(args.iter().cloned().map(Value::String).collect()),
        );
    }
    if request.codex_bypass {
        body.insert("codex_bypass_sandbox".into(), Value::Bool(true));
    }
    if let Some(sandbox) = &request.sandbox {
        body.insert("host_type".into(), Value::String("managed".into()));
        if let Some(provider) = &sandbox.provider {
            body.insert("sandbox_provider".into(), Value::String(provider.clone()));
        }
        if let Some((id, revision)) = &sandbox.profile {
            body.insert("sandbox_profile_id".into(), Value::String(id.clone()));
            body.insert(
                "sandbox_profile_revision".into(),
                Value::String(revision.clone()),
            );
        }
        if let Some(host_id) = &sandbox.host_id {
            body.insert("host_id".into(), Value::String(host_id.clone()));
        }
        if let Some(workspaces) = &sandbox.workspaces {
            body.insert(
                "workspaces".into(),
                Value::Array(workspaces.iter().cloned().map(Value::String).collect()),
            );
        }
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
    /// Forks `request.source_id`, then starts the fork when `request.start` is set. A start is
    /// checked against a fresh host list first, so an offline host forks nothing.
    ///
    /// # Errors
    ///
    /// Before any write: [`SessionError::InvalidIdentifier`], [`SessionError::InvalidTitle`],
    /// and [`CreationError::Unavailable`] for a start path that is not absolute or a host that
    /// is unknown, offline or another session's sandbox (with the source and host read errors). The fork `POST`:
    /// [`SessionError::Rejected`] (nothing was created), [`SessionError::Forbidden`],
    /// [`SessionError::Unauthorized`] (the connection ends), and
    /// [`SessionError::DeliveryUncertain`] when the fork may exist. A failed launch is
    /// [`RunnerLaunch::Failed`], not an error.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    pub async fn fork_session(&self, request: &ForkRequest) -> Result<ForkedSession, SessionError> {
        self.fork_session_reporting(request, |_| async {}).await
    }

    /// Publishes the copy before the host starts its runner, which may take minutes.
    ///
    /// # Errors
    ///
    /// As for [`Self::fork_session`]. An uncertain or rejected copy never calls `created`.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    pub async fn fork_session_reporting<F: Future<Output = ()>>(
        &self,
        request: &ForkRequest,
        created: impl FnOnce(String) -> F,
    ) -> Result<ForkedSession, SessionError> {
        let result = self.fork(request, created).await;
        self.dispatch();
        result
    }

    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
    async fn fork<F: Future<Output = ()>>(
        &self,
        request: &ForkRequest,
        created: impl FnOnce(String) -> F,
    ) -> Result<ForkedSession, SessionError> {
        validate_request(request)?;
        let epoch = lock(&self.state).epoch;
        if let Some(start) = &request.start {
            let hosts = self
                .host_rows()
                .await?
                .iter()
                .map(CreationHost::from_value)
                .collect::<Result<Vec<_>, String>>()
                .map_err(|detail| SessionError::MalformedResponse { detail })?;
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
    }

    /// Keep the clone and its runner on the connection that authorized the destination.
    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
    async fn fork_post(&self, epoch: u64, path: &str, body: &Value) -> Result<Value, SessionError> {
        let prepared = self.prepare("POST", path, &[], Some(body))?;
        if prepared.epoch != epoch {
            return Err(SessionError::NotConnected);
        }
        acknowledgement(path, &self.write(prepared).await?)
    }

    /// Records the fork's snapshot. An acknowledgement without a usable id is uncertain.
    pub(super) fn accept_fork(
        &self,
        acknowledgement: Value,
    ) -> Result<CreationReceipt, SessionError> {
        let id = acknowledgement
            .get("id")
            .and_then(Value::as_str)
            .filter(|id| is_identifier(id))
            .map(str::to_owned)
            .ok_or_else(|| SessionError::DeliveryUncertain {
                detail: "the fork acknowledgement has no usable session id".into(),
            })?;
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

    /// `POST /v1/hosts/{host_id}/runners` for `session_id`; returns the runner id.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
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

    /// `POST /v1/hosts/{host_id}/runners` for `session_id` in `workspace`, with a worktree's
    /// `git` block; returns the runner id. An unclear acknowledgement is `DeliveryUncertain`.
    #[allow(
        clippy::future_not_send,
        reason = "Send-ness follows the host transport; WASM transports are !Send by design"
    )]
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

    #[allow(clippy::future_not_send, reason = "WASM transports are !Send")]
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
        let object = as_object(&acknowledgement, "runner launch")
            .map_err(|detail| SessionError::DeliveryUncertain { detail })?;
        opt_str(object, "runner_id")
            .map_err(|detail| SessionError::DeliveryUncertain { detail })?
            .filter(|id| !id.is_empty())
            .ok_or_else(|| SessionError::DeliveryUncertain {
                detail: "the runner launch acknowledgement has no runner id".into(),
            })
    }
}
