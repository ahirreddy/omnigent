//! A session's managed sandbox as a view shows it: the launch, whether it is up, and the
//! operations that apply. The rules are `omnigent_core::sandbox_state`'s.

pub use omnigent_core::sandbox_state::{
    LaunchStage as SandboxLaunchStage, SandboxLaunch, SandboxOperation, SandboxOperationOutcome,
    SandboxOperationState, SandboxPhase, SandboxProfileName, SandboxSignals, SandboxState,
};

use crate::client::ClientCore;
use crate::errors::CoreError;

/// A launch stage in words: "Provisioning sandbox", "Cloning repository", "Connecting host",
/// "Starting agent", "Ready" or "Sandbox launch failed".
#[must_use]
#[uniffi::export]
pub fn sandbox_launch_label(stage: SandboxLaunchStage) -> String {
    stage.label().to_owned()
}

#[uniffi::export]
impl ClientCore {
    /// Revalidate this owned Sandbox, including while stopped, before changing its runtime.
    ///
    /// # Errors
    ///
    /// The connection changed or a session or host lookup failed.
    pub async fn sandbox_runtime_host(
        &self,
        session_id: String,
        account_id: String,
        expected_host_id: String,
        provider: String,
    ) -> Result<Option<String>, CoreError> {
        Ok(self
            .sessions()
            .sandbox_runtime_host(&session_id, &account_id, &expected_host_id, &provider)
            .await?)
    }

    /// Asks the server to wake `session_id`'s sandbox and start its agent, or to stop the
    /// agent: one request, never retried.
    ///
    /// # Errors
    ///
    /// [`CoreError::Session`]: the preflight and write errors, the server's refusal with its
    /// reason, and `DeliveryUncertain` when its answer cannot be read.
    pub async fn sandbox_operation(
        &self,
        session_id: String,
        operation: SandboxOperation,
    ) -> Result<SandboxOperationOutcome, CoreError> {
        self.sessions()
            .sandbox_operation(&session_id, operation)
            .await
            .map_err(CoreError::from)
    }
}
