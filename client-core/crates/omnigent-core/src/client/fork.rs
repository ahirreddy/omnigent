//! Forking a session ("Fork from here", "Clone & start").

use serde_json::Value;

use super::json::Obj;
use super::requests::{acknowledgement, host_path, session_path, uncertain, validate_identifier};
use super::sessions::{SessionSummary, decode_snapshot_value};
use super::{ClientCore, SessionError, lock};
use crate::attachments::policy::is_identifier;
use crate::config::session::{
    ModelChoice, SessionConfiguration, canonical_harness, provider_family,
};
use crate::creation::{
    CreationAgent, CreationCatalog, CreationError, CreationGit, CreationHost, CreationReceipt,
    MAX_TITLE_CHARS,
};
use crate::http::HttpTransport;
use crate::macros::pub_structs;
use crate::sandbox::SandboxModelStatus;

pub_structs! {
    #[derive(Debug, Clone, Default, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ForkStart => "Host directory to start a fork in." {
        pub host_id: String, pub workspace: String,
        #[cfg_attr(feature = "uniffi", uniffi(default))] pub branch: Option<String>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct ForkSandbox => "A fork onto a new managed sandbox." {
        pub provider: Option<String>, pub workspaces: Option<Vec<String>>,
        pub profile: Option<(String, String)>, pub host_id: Option<String>,
    }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] pub struct ForkRequest => "What to fork." {
        pub source_id: String, pub up_to_response_id: Option<String>, pub agent_id: Option<String>,
        pub title: Option<String>, pub start: Option<ForkStart>, pub sandbox: Option<ForkSandbox>,
        pub model: Option<String>, pub reasoning_effort: Option<String>,
        pub terminal_launch_args: Option<Vec<String>>, pub codex_bypass: bool,
    }
}

client_enums! {
    #[derive(Debug, Clone, PartialEq)] pub enum RunnerLaunch => "How starting the fork went." {
        NotRequested, Launched { runner_id: String }, Failed(SessionError),
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq)] pub struct ForkedSession => "A created fork and its launch." {
        pub receipt: CreationReceipt, pub launch: RunnerLaunch,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct ForkHost => "Candidate host for starting a fork." {
        pub host_id: String, pub name: String, pub unavailable_reason: Option<String>,
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct ForkPlan => "The fork sheet's choices for one source session." {
        pub agents: Vec<CreationAgent>, pub agent_id: String, pub directory: String,
        pub host_id: Option<String>, pub start_unavailable_reason: Option<String>,
        pub hosts: Vec<ForkHost>, pub offers_sandbox: bool, pub is_coding: bool,
        pub source_sandbox_provider: Option<String>,
    }
}

/// Whether forking into `harness` keeps the source's history.
#[must_use]
pub fn fork_target_carries_history(harness: Option<&str>) -> bool {
    !harness.is_none_or(str::is_empty)
        && is_any!(canonical_harness(harness).as_str();
            "claude-native", "codex-native", "pi-native", "hermes-native", "qwen-native",
            "cursor-native", "devin-native", "opencode-native", "claude-sdk", "codex",
            "openai-agents", "antigravity", "antigravity-native"
        )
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
    #[derive(Debug, Default, PartialEq, Eq)] pub struct ForkModelCatalog => "Destination model choices and inherited original values." {
        pub models: Vec<ModelChoice>, pub selected_model: Option<String>,
        pub selected_effort: Option<String>, pub default_efforts: Vec<String>,
        pub notice: Option<String>, pub blocked_reason: Option<String>,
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
            dispatch!(self, self.models_for(agent, host_id).await)?
        } else {
            if source.inference_configured == Some(true) {
                return Ok(ForkModelCatalog {
                    notice: Some("The fork keeps the original session’s model settings.".into()),
                    ..ForkModelCatalog::default()
                });
            }
            let capabilities = dispatch!(self, self.creation_capabilities().await)?;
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
    let title = request
        .title
        .as_deref()
        .map(str::trim)
        .filter(|t| !t.is_empty());
    let mut body = json_fields!(;
        "title" => title,
        "agent_id" => request.agent_id.as_ref(),
        "up_to_response_id" => request.up_to_response_id.as_ref(),
        "model_override" => request.model.as_ref(),
        "reasoning_effort" => request.reasoning_effort.as_ref(),
        "terminal_launch_args" => request.terminal_launch_args.as_ref(),
        "codex_bypass_sandbox" => request.codex_bypass.then_some(true),
    );
    if let Some(sandbox) = &request.sandbox {
        body.extend(json_fields!(
            "host_type" => "managed";
            "sandbox_provider" => sandbox.provider.as_ref(),
            "sandbox_profile_id" => sandbox.profile.as_ref().map(|(id, _)| id),
            "sandbox_profile_revision" => sandbox.profile.as_ref().map(|(_, rev)| rev),
            "host_id" => sandbox.host_id.as_ref(),
            "workspaces" => sandbox.workspaces.as_ref(),
        ));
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
    pub async fn fork_session(&self, request: &ForkRequest) -> Result<ForkedSession, SessionError> {
        self.fork_session_reporting(request, |_| async {}).await
    }

    /// Publishes the copy before the host starts its runner, which may take minutes.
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
            let path = session_path(&request.source_id, "/fork")?;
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
        // The id is the acknowledgement; an unreadable snapshot leaves the summary to refresh.
        Ok(lock(&self.state).record_created_session(
            id,
            decode_snapshot_value(acknowledgement).ok(),
            false,
        ))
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
        let git_obj = git.map(|git| {
            let base = (!git.existing_worktree)
                .then(|| git.base_branch.as_deref().map(str::trim))
                .flatten()
                .filter(|b| !b.is_empty());
            json_map!(
                "branch_name" => git.branch_name.trim();
                "existing_worktree" => git.existing_worktree.then_some(true),
                "base_branch" => base,
            )
        });
        let body = json_map!(
            "session_id" => session_id, "workspace" => workspace.trim();
            "git" => git_obj,
        );
        let path = host_path(host_id, "/runners")?;
        let acknowledgement = self.fork_post(epoch, &path, &body).await;
        {
            let mut state = lock(&self.state);
            if state.epoch == epoch {
                state.request_rehydration(session_id);
            }
        }
        let ack = acknowledgement?;
        let obj = Obj::of(&ack, "runner launch").map_err(uncertain)?;
        obj.non_empty("runner_id")
            .map_err(uncertain)?
            .ok_or_else(|| uncertain("the runner launch acknowledgement has no runner id"))
    }
}
