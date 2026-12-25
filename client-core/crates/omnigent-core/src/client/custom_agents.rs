use std::collections::BTreeSet;

use serde_json::Value;

use super::SessionError;
use super::create::raw_page;
use super::fork::RunnerLaunch;
use super::requests::{
    Prepared, acknowledgement, invalid_input, malformed, resource_path, uncertain, uncertain_ack,
    validate_identifier,
};
use crate::creation::{CreationError, CreationHost, CreationSelection, is_branch_name};
use crate::custom_agents::{AgentConfig, AgentDraft, AgentRemoval, BundledSession, ManagedAgent};
use crate::http::HttpHeader;

const AGENT_PAGE_LIMIT: usize = 50;
const MAX_AGENT_PAGES: usize = 20;
const MAX_BUNDLE_BYTES: usize = 10 * 1024 * 1024;

pub(super) struct Part<'a> {
    pub(super) name: &'a str,
    pub(super) filename: Option<String>,
    pub(super) content_type: &'a str,
    pub(super) bytes: &'a [u8],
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
fns! {
    fn decode_config(body: &[u8], etag: Option<&str>, path: &str) -> Result<AgentConfig, SessionError> => {
        let value: Value = serde_json::from_slice(body).map_err(|e| malformed(path)(e.to_string()))?;
        AgentConfig::from_value(&value, etag.map(str::to_owned)).map_err(malformed(path))
    };
}
client_methods! {
    pub dispatched managed_agents(&self, mine: bool) -> Vec<ManagedAgent> => {
        let mut query = vec![("limit", AGENT_PAGE_LIMIT.to_string())];
        if mine { query.push(("scope", "user".to_owned())); }
        self.collect_pages("/v1/agents", &query, MAX_AGENT_PAGES, |value, after| {
            let page = raw_page(value, "/v1/agents")?;
            let next = page.next_cursor(after, &mut BTreeSet::new())?;
            let rows = page.data.iter().map(ManagedAgent::from_value).collect::<Result<Vec<_>, _>>().map_err(malformed("/v1/agents"))?;
            Ok((rows, next))
        }).await
    };
    pub async fn install_agent_bundle(&self, bundle: &[u8], filename: &str, boundary: &str) -> ManagedAgent => {
        if bundle.is_empty() { return Err(invalid_input("The bundle is empty.")); }
        if bundle.len() > MAX_BUNDLE_BYTES { return Err(invalid_input("The bundle is larger than 10 MB.")); }
        let prepared = self.prepare_multipart("/v1/agents", &[Part::bundle(filename, bundle)], boundary)?;
        let value = acknowledgement("/v1/agents", &dispatch!(self, self.write(prepared).await)?)?;
        ManagedAgent::from_value(&value).map_err(uncertain_ack("/v1/agents"))
    };
    pub async fn agent_config(&self, agent_id: &str) -> AgentConfig => {
        let path = resource_path("/v1/agents", agent_id, "/config")?;
        let response = dispatch!(self, self.read(self.prepare("GET", &path, &[], None)?).await)?;
        decode_config(&response.body, response.header("ETag"), &path)
    };
    pub async fn update_agent_config(&self, agent_id: &str, etag: Option<&str>, patch: &Value) -> AgentConfig => {
        let route = resource_path("/v1/agents", agent_id, "")?;
        let mut prepared = self.prepare("PATCH", &route, &[], Some(patch))?;
        if let Some(etag) = etag { prepared.request.headers.push(HttpHeader::new("If-Match", etag)); }
        let response = dispatch!(self, self.write(prepared).await)?;
        decode_config(&response.body, response.header("ETag"), &route).map_err(|e| uncertain(e.to_string()))
    };
    pub async fn remove_agent(&self, agent_id: &str, force: bool) -> AgentRemoval => {
        let path = resource_path("/v1/agents", agent_id, "")?;
        let query: Vec<_> = force.then(|| ("force", "true".to_owned())).into_iter().collect();
        match dispatch!(self, self.write(self.prepare("DELETE", &path, &query, None)?).await) {
            Ok(_) => Ok(AgentRemoval::Removed),
            Err(SessionError::Rejected { status: 409, message }) if !force => Ok(AgentRemoval::InUse { message }),
            Err(error) => Err(error),
        }
    };
    pub(super) fn prepare_multipart(&self, path: &str, parts: &[Part<'_>], boundary: &str) -> Result<Prepared, SessionError> => {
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
