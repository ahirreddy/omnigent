use super::SessionError;
use super::fork::RunnerLaunch;
use super::requests::{
    Prepared, acknowledgement, invalid_input, uncertain_ack, validate_identifier,
};
use crate::creation::{CreationError, CreationHost, CreationSelection, is_branch_name};
use crate::custom_agents::{AgentDraft, BundledSession, ManagedAgent};
use crate::http::HttpHeader;

const MAX_BUNDLE_BYTES: usize = 10 * 1024 * 1024;

struct Part<'a> {
    name: &'a str,
    filename: Option<String>,
    content_type: &'a str,
    bytes: &'a [u8],
}
impl<'a> Part<'a> {
    fn bundle(filename: &str, bytes: &'a [u8]) -> Self {
        Self {
            name: "bundle",
            filename: Some(filename.replace(['"', '\r', '\n'], "_")),
            content_type: "application/gzip",
            bytes,
        }
    }
}
client_methods! {
    pub async fn install_agent_bundle(&self, bundle: &[u8], filename: &str, boundary: &str) -> ManagedAgent => {
        if bundle.is_empty() { return Err(invalid_input("The bundle is empty.")); }
        if bundle.len() > MAX_BUNDLE_BYTES { return Err(invalid_input("The bundle is larger than 10 MB.")); }
        let prepared = self.prepare_multipart("/v1/agents", &[Part::bundle(filename, bundle)], boundary)?;
        let value = acknowledgement("/v1/agents", &dispatch!(self, self.write(prepared).await)?)?;
        ManagedAgent::from_value(&value).map_err(uncertain_ack("/v1/agents"))
    };
    fn prepare_multipart(&self, path: &str, parts: &[Part<'_>], boundary: &str) -> Result<Prepared, SessionError> => {
        let delimiter = format!("--{boundary}");
        if boundary.is_empty() || parts.iter().any(|p| p.bytes.windows(delimiter.len()).any(|w| w == delimiter.as_bytes())) {
            return Err(invalid_input("The upload could not be prepared. Try again."));
        }
        let mut body = Vec::new();
        for part in parts {
            let filename = part.filename.as_ref().map(|n| format!("; filename=\"{n}\"")).unwrap_or_default();
            body.extend_from_slice(format!("{delimiter}\r\nContent-Disposition: form-data; name=\"{}\"{filename}\r\nContent-Type: {}\r\n\r\n", part.name, part.content_type).as_bytes());
            body.extend_from_slice(part.bytes);
            body.extend_from_slice(b"\r\n");
        }
        body.extend_from_slice(format!("{delimiter}--\r\n").as_bytes());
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
        let parts = [
            Part { name: "metadata", filename: None, content_type: "application/json", bytes: metadata.as_bytes() },
            Part::bundle(&format!("{}.tar.gz", draft.name.trim()), &bundle),
        ];
        let receipt = self.submit_prepared_creation(self.prepare_multipart("/v1/sessions", &parts, boundary)?).await?;
        let launch = match self.launch_session_runner(&selection.host_id, &receipt.session_id, workspace, selection.git.as_ref()).await {
            Ok(runner_id) => RunnerLaunch::Launched { runner_id },
            Err(error) => RunnerLaunch::Failed(error),
        };
        Ok(BundledSession { receipt, launch })
    };
}

#[cfg(test)]
#[path = "custom_agents_tests.rs"]
mod tests;
