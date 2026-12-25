//! A session's managed sandbox as a client shows it: launch, liveness, and available operations.

use omnigent_protocol::sessions::{SandboxStage, SandboxStatus};
use serde_json::{Map, Value};

use crate::client::json::{as_object, opt_str, put_opt, req_str};
use crate::macros::{build, enum_table, lut, methods, pub_consts, pub_enums, pub_structs};
use crate::session_environment::sandbox_label;

pub_consts! {
    pub const VIEW_ONLY_REASON: &str = "You can view this session but not change it." => "Shown for an operation the viewer may not ask for.";
    pub const OWNER_ONLY_REASON: &str = "Only the session\u{2019}s owner can stop its agent." => "Shown for Stop to someone who does not own the session.";
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum), uniffi(name = "SandboxLaunchStage"))] pub enum LaunchStage { Provisioning, ActionRequired, Cloning, Starting, Connecting, Ready, Failed }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SandboxPhase { Launching, ActionRequired, Failed, Running, Waking, AgentAsleep, Asleep, Offline, Unknown }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SandboxOperation { Wake, Stop }
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum SandboxOperationOutcome { Started, AlreadyRunning, Stopped }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SandboxLaunch { pub stage: LaunchStage, pub provider: Option<String>, pub details: Option<String>, pub error: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SandboxProfileName { pub provider: String, pub name: String }
    #[derive(Debug, Clone, Default, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SandboxSignals {
        pub launch: Option<SandboxLaunch>, pub profile: Option<SandboxProfileName>, pub host_sandbox: Option<String>, pub host_id: Option<String>,
        pub host_online: Option<bool>, pub runner_online: Option<bool>, pub host_resumable: Option<bool>, pub turn_active: bool, pub can_edit: bool, pub is_owner: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SandboxOperationState {
        pub operation: SandboxOperation, pub title: String, pub help: String, pub unavailable_reason: Option<String>, pub is_destructive: bool,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct SandboxState {
        pub phase: SandboxPhase, pub stage: Option<LaunchStage>, pub title: String, pub profile: Option<String>, pub summary: String,
        pub hint: Option<String>, pub details: Option<String>, pub error: Option<String>, pub host_online: Option<bool>, pub runner_online: Option<bool>,
        pub operations: Vec<SandboxOperationState>,
    }
}

enum_table! {
    impl LaunchStage;
    /// The wire value.
    #[must_use] pub const fn wire;
    /// The stage in the web's words.
    #[must_use] pub const fn label;
    {
        Provisioning => ("provisioning", "Provisioning sandbox"),
        ActionRequired => ("action_required", "Provisioning sandbox"),
        Cloning => ("cloning", "Cloning repository"),
        Starting => ("starting", "Connecting host"),
        Connecting => ("connecting", "Starting agent"),
        Ready => ("ready", "Ready"),
        Failed => ("failed", "Sandbox launch failed"),
    }
}

impl LaunchStage {
    methods! {
        #[must_use] pub const fn of(stage: &SandboxStage) -> Option<Self> => "Stage of a wire value; `None` for unknown." {
            lut! { stage;
                SandboxStage::Provisioning => Some(Self::Provisioning); SandboxStage::ActionRequired => Some(Self::ActionRequired);
                SandboxStage::Cloning => Some(Self::Cloning); SandboxStage::Starting => Some(Self::Starting);
                SandboxStage::Connecting => Some(Self::Connecting); SandboxStage::Ready => Some(Self::Ready);
                SandboxStage::Failed => Some(Self::Failed); SandboxStage::Unknown { .. } => None;
            }
        }
        #[must_use] pub const fn is_in_progress(self) -> bool => "Launch is making progress." { !matches!(self, Self::Failed | Self::ActionRequired | Self::Ready) }
    }
}

impl SandboxLaunch {
    methods! {
        #[must_use] pub fn of(status: &SandboxStatus) -> Option<Self> => "Launch a status reports." {
            Some(build! { Self { stage: LaunchStage::of(&status.stage)?, provider: status.provider.clone(), details: status.details.clone(), error: status.error.clone() } })
        }
        #[must_use] pub fn unfinished(self) -> Option<Self> => "Launch while not ready." { (self.stage != LaunchStage::Ready).then_some(self) }
        #[must_use] pub fn to_value(&self) -> Value => "Launch encoded for saved configuration." {
            let mut obj = Map::from_iter([("stage".into(), Value::String(self.stage.wire().to_owned()))]);
            for (k, v) in [("provider", &self.provider), ("details", &self.details), ("error", &self.error)] { put_opt(&mut obj, k, v.clone().map(Value::String)); }
            Value::Object(obj)
        }
        /// Decodes [`Self::to_value`]; `None` for an unknown stage.
        /// # Errors
        /// A description of the first field with the wrong shape.
        pub fn from_value(value: &Value) -> Result<Option<Self>, String> {
            let object = as_object(value, "sandbox launch")?;
            let Some(stage) = LaunchStage::of(&SandboxStage::parse(&req_str(object, "stage")?)) else { return Ok(None); };
            Ok(Some(build! { Self { stage, provider: opt_str(object, "provider")?, details: opt_str(object, "details")?, error: opt_str(object, "error")? } }))
        }
    }
}

impl SandboxProfileName {
    methods! {
        #[must_use] pub fn of(profile: &Value) -> Option<Self> => "Session profile name, when present and non-empty." {
            let text = |k: &str| profile.get(k).and_then(Value::as_str).filter(|t| !t.is_empty()).map(str::to_owned);
            Some(build! { Self { provider: text("provider")?, name: text("name")? } })
        }
    }
}

impl SandboxSignals {
    methods! {
        fn has_host(&self) -> bool { self.host_id.as_deref().is_some_and(|id| !id.is_empty()) }
        fn is_sandboxed(&self) -> bool { self.launch.is_some() || self.profile.is_some() || self.host_sandbox.is_some() || (self.has_host() && self.host_resumable == Some(true)) }
        fn unfinished_launch(&self) -> Option<&SandboxLaunch> { self.launch.as_ref().filter(|l| l.stage != LaunchStage::Ready) }
        fn title(&self) -> String {
            let named = |t: &&str| !t.is_empty();
            let launched = self.launch.as_ref().and_then(|l| l.provider.as_deref()).filter(named);
            let profiled = self.profile.as_ref().map(|p| p.provider.as_str()).filter(named);
            if let Some(p) = launched.or(profiled) { return sandbox_label(Some(p)); }
            self.host_sandbox.as_deref().filter(named).unwrap_or("Sandbox").to_owned()
        }
        fn phase(&self) -> SandboxPhase {
            if let Some(l) = self.unfinished_launch() {
                return lut! { l.stage; LaunchStage::Failed => SandboxPhase::Failed; LaunchStage::ActionRequired => SandboxPhase::ActionRequired; _ => SandboxPhase::Launching; };
            }
            if self.runner_online == Some(true) { return SandboxPhase::Running; }
            if !self.has_host() { return SandboxPhase::Offline; }
            lut! { self.host_online;
                None => SandboxPhase::Unknown; Some(_) if self.turn_active => SandboxPhase::Waking;
                Some(true) => SandboxPhase::AgentAsleep; Some(false) if self.host_resumable == Some(true) => SandboxPhase::Asleep;
                Some(false) => SandboxPhase::Offline;
            }
        }
        fn wake(&self, phase: SandboxPhase) -> SandboxOperationState {
            let title = lut! { phase; SandboxPhase::Failed => "Retry Launch"; SandboxPhase::Offline => "Launch Again"; SandboxPhase::AgentAsleep => "Start Agent"; _ => "Wake"; };
            let unavailable = lut! { phase;
                _ if !self.can_edit => Some(VIEW_ONLY_REASON);
                SandboxPhase::Launching | SandboxPhase::ActionRequired => Some("The sandbox is already launching.");
                SandboxPhase::Waking => Some("The sandbox is already waking.");
                SandboxPhase::Running => Some("The sandbox is already running.");
                SandboxPhase::Unknown => Some("The server has not reported this sandbox yet.");
                _ if !self.has_host() => Some("This session has no sandbox to start. Create a new session instead.");
                _ => None;
            };
            build! { SandboxOperationState { operation: SandboxOperation::Wake, title: title.to_owned(), help: "Brings the sandbox and its agent back, as the next message would.".to_owned(), unavailable_reason: unavailable.map(str::to_owned), is_destructive: false } }
        }
        fn stop(&self, phase: SandboxPhase) -> SandboxOperationState {
            let unavailable = lut! { phase;
                _ if !self.is_owner => Some(OWNER_ONLY_REASON);
                SandboxPhase::Running => None;
                SandboxPhase::Launching | SandboxPhase::ActionRequired | SandboxPhase::Waking => Some("The agent has not started yet.");
                _ => Some("The agent is not running.");
            };
            build! { SandboxOperationState { operation: SandboxOperation::Stop, title: "Stop Agent".to_owned(), help: "Ends the agent\u{2019}s process. The sandbox sleeps on its own when idle.".to_owned(), unavailable_reason: unavailable.map(str::to_owned), is_destructive: true } }
        }
    }
}

methods! {
    #[must_use] #[cfg_attr(feature = "uniffi", uniffi::export)] pub fn sandbox_state(signals: &SandboxSignals) -> Option<SandboxState> => "The sandbox of a session reporting `signals`." {
        if !signals.is_sandboxed() { return None; }
        let (phase, launch) = (signals.phase(), signals.unfinished_launch());
        let stage = launch.map(|l| l.stage);
        let summary = lut! { (phase, stage);
            (_, Some(s)) => s.label(); (SandboxPhase::Running, _) => "Running"; (SandboxPhase::Waking, _) => "Waking";
            (SandboxPhase::AgentAsleep, _) => "Agent asleep"; (SandboxPhase::Asleep, _) => "Asleep";
            (SandboxPhase::Unknown, _) => "Not reported yet"; _ => "Offline";
        };
        let hint = lut! { phase;
            SandboxPhase::AgentAsleep => Some("The next message starts the agent.");
            SandboxPhase::Asleep => Some("The next message wakes it.");
            SandboxPhase::Offline if signals.has_host() => Some("The next message launches a new sandbox.");
            _ => None;
        };
        Some(build! { SandboxState {
            phase, stage, title: signals.title(), profile: signals.profile.as_ref().map(|p| p.name.clone()),
            summary: summary.to_owned(), hint: hint.map(str::to_owned),
            details: launch.filter(|l| l.stage == LaunchStage::ActionRequired).and_then(|l| l.details.clone()),
            error: launch.filter(|l| l.stage == LaunchStage::Failed).and_then(|l| l.error.clone()),
            host_online: signals.host_online, runner_online: signals.runner_online,
            operations: vec![signals.wake(phase), signals.stop(phase)],
        } })
    }
}

#[cfg(test)]
#[path = "sandbox_state_tests.rs"]
mod tests;
