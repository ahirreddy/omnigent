use super::SessionError;
use super::fork::RunnerLaunch;
use super::requests::{
    Prepared, acknowledgement, invalid_input, uncertain_ack, validate_identifier,
};
use crate::creation::{CreationError, CreationHost, CreationSelection, is_branch_name};
use crate::custom_agents::{AgentDraft, BundledSession, ManagedAgent};
use crate::http::{HttpHeader, MultipartPart, multipart_body};

const MAX_BUNDLE_BYTES: usize = 10 * 1024 * 1024;

fn bundle_filename(filename: &str) -> String {
    filename.replace(['"', '\r', '\n'], "_")
}
client_methods! {
    pub async fn install_agent_bundle(&self, bundle: &[u8], filename: &str, boundary: &str) -> ManagedAgent => {
        if bundle.is_empty() { return Err(invalid_input("The bundle is empty.")); }
        if bundle.len() > MAX_BUNDLE_BYTES { return Err(invalid_input("The bundle is larger than 10 MB.")); }
        let safe = bundle_filename(filename);
        let prepared = self.prepare_multipart("/v1/agents", &[MultipartPart { name: "bundle", filename: Some(&safe), content_type: "application/gzip", bytes: bundle }], boundary)?;
        let value = acknowledgement("/v1/agents", &dispatch!(self, self.write(prepared).await)?)?;
        ManagedAgent::from_value(&value).map_err(uncertain_ack("/v1/agents"))
    };
    fn prepare_multipart(&self, path: &str, parts: &[MultipartPart<'_>], boundary: &str) -> Result<Prepared, SessionError> => {
        let body = multipart_body(parts, boundary).map_err(|_| invalid_input("The upload could not be prepared. Try again."))?;
        let mut prepared = self.prepare("POST", path, &[], None)?;
        prepared.request.headers.push(HttpHeader::new("Content-Type", format!("multipart/form-data; boundary={boundary}")));
        prepared.request.body = Some(body);
        Ok(prepared)
    };
    pub dispatched create_session_with_agent(&self, draft: &AgentDraft, selection: &CreationSelection, title: &str, boundary: &str) -> BundledSession => {
        if let Some(reason) = draft.problem() { return Err(invalid_input(reason)); }
        validate_identifier(&selection.host_id)?;
        let hosts = self.decoded_hosts(CreationHost::from_value).await?;
        if !hosts.iter().find(|h| h.host_id == selection.host_id).is_some_and(CreationHost::is_available) {
            return Err(CreationError::Unavailable("Connect this host before starting a session.".into()).into());
        }
        let workspace = selection.workspace.trim();
        if !workspace.starts_with('/') || workspace.contains('\0') {
            return Err(CreationError::Unavailable("Enter an absolute workspace path beginning with /.".into()).into());
        }
        if let Some(git) = &selection.git && !is_branch_name(&git.branch_name) {
            return Err(CreationError::Unavailable("Enter a branch name without spaces, `..` or a leading `-`.".into()).into());
        }
        if let Some(project) = &selection.project_id { validate_identifier(project)?; }
        let title = title.trim();
        let metadata = json_map!(
            "workspace" => workspace;
            "project_id" => selection.project_id.as_deref(),
            "title" => (!title.is_empty()).then_some(title),
        ).to_string();
        let bundle = draft.bundle();
        let safe = bundle_filename(&format!("{}.tar.gz", draft.name.trim()));
        let parts = [
            MultipartPart { name: "metadata", filename: None, content_type: "application/json", bytes: metadata.as_bytes() },
            MultipartPart { name: "bundle", filename: Some(&safe), content_type: "application/gzip", bytes: &bundle },
        ];
        let receipt = self.submit_prepared_creation(self.prepare_multipart("/v1/sessions", &parts, boundary)?).await?;
        let launch = match self.launch_session_runner(&selection.host_id, &receipt.session_id, workspace, selection.git.as_ref()).await {
            Ok(runner_id) => RunnerLaunch::Launched { runner_id },
            Err(error) => RunnerLaunch::Failed(error),
        };
        Ok(BundledSession { receipt, launch })
    };
}
