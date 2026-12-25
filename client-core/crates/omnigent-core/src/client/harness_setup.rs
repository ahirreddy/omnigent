use std::collections::BTreeMap;

use serde_json::{Value, json};

use super::SessionError;
use super::json::Obj;
use super::requests::{
    host_path, invalid_input, malformed, malformed_detail, rejected, rejection_message,
    validate_identifier, validate_ids,
};
use crate::harness_accounts::{
    HarnessStartup, HostSnapshot, InstallOutcome, LoginStart, LoginStartOutcome, LoginStatus,
    StartupRead, account_key, busy_login_id,
};
use crate::harness_setup::{
    CredentialInput, DetectedCredential, HarnessAvailability, HarnessSetupCatalog, SetupFeatures,
    SetupHost, acknowledged_availability, credential_body, harness_definitions, ordered_hosts,
};

fns! {
    fn harness_path(host_id: &str, harness: &str, suffix: &str) -> Result<String, SessionError> => {
        validate_ids(&[host_id, harness])?;
        Ok(format!("/v1/hosts/{host_id}/harnesses/{harness}/{suffix}"))
    };
    fn login_path(host_id: &str, harness: &str, op: &str, login_id: Option<&str>) -> Result<String, SessionError> => {
        let base = harness_path(host_id, &account_key(harness), op)?;
        match login_id { Some(id) => { validate_identifier(id)?; Ok(format!("{base}/{id}")) } None => Ok(base) }
    };
    fn snapshot(value: &Value, path: &str) -> Result<HostSnapshot, SessionError> =>
        Obj::of(value, path).and_then(|o| HostSnapshot::from_object(o.0)).map_err(malformed(path));
}
client_methods! {
    pub dispatched harness_setup_catalog(&self) -> HarnessSetupCatalog => {
        let info = self.server_info(super::requests::InfoReadMode::Refresh).await?;
        let features = SetupFeatures::from_value(&info).map_err(malformed_detail)?;
        let harnesses = match self.get_json("/v1/harnesses", &[]).await {
            Ok(v) => harness_definitions(&v).map_err(malformed("/v1/harnesses"))?,
            Err(SessionError::HttpStatus { status: 404 }) => Vec::new(),
            Err(e) => return Err(e),
        };
        let hosts = ordered_hosts(self.decoded_hosts(SetupHost::from_value).await?);
        Ok(HarnessSetupCatalog { features, harnesses, hosts })
    };
    pub write_ack install_harness(&self, host_id: &str, harness: &str) -> BTreeMap<String, HarnessAvailability> =>
        ("POST", &harness_path(host_id, harness, "install")?, &json!({}), acknowledged_availability);
    pub write_ack store_harness_credential(&self, host_id: &str, harness: &str, input: &CredentialInput) -> BTreeMap<String, HarnessAvailability> =>
        ("POST", &harness_path(host_id, harness, "credential")?, &credential_body(input).map_err(invalid_input)?, acknowledged_availability);
    pub get_list detected_credentials(&self, host_id: &str) -> DetectedCredential =>
        (&host_path(host_id, "/credentials/detected")?, &[], "credentials", DetectedCredential::from_value);
    pub async fn install_harness_reporting(&self, host_id: &str, harness: &str) -> InstallOutcome => {
        let path = harness_path(host_id, harness, "install")?;
        self.write_acked("POST", &path, &json!({}), |value| {
            let harnesses = acknowledged_availability(value)?;
            let obj = Obj::of(value, &path)?;
            let mut snapshot = HostSnapshot::from_object(obj.0)?;
            snapshot.harnesses = Some(harnesses);
            Ok(InstallOutcome { snapshot, version: obj.str("version")? })
        }).await
    };
    pub async fn start_harness_login(&self, host_id: &str, harness: &str) -> LoginStartOutcome => {
        let path = login_path(host_id, harness, "login", None)?;
        match dispatch!(self, self.write_json_or_conflict("POST", &path, &json!({})).await)? {
            Ok(value) => LoginStart::from_value(&value).map(LoginStartOutcome::Started).map_err(malformed(&path)),
            Err(body) => busy_login_id(&body).map_or_else(
                || Err(rejected(409, rejection_message(body.to_string().as_bytes(), 409))),
                |login_id| Ok(LoginStartOutcome::Busy { login_id }),
            ),
        }
    };
    pub get harness_login_status(&self, host_id: &str, harness: &str, login_id: &str) -> LoginStatus =>
        (&login_path(host_id, harness, "login", Some(login_id))?, &[], LoginStatus::from_value);
    pub delete cancel_harness_login(&self, host_id: &str, harness: &str, login_id: &str) =>
        &login_path(host_id, harness, "login", Some(login_id))?;
    pub async fn sign_out_harness(&self, host_id: &str, harness: &str) -> HostSnapshot => {
        let path = login_path(host_id, harness, "logout", None)?;
        self.write_decoded("POST", &path, &json!({}), |v| Obj::of(v, &path).and_then(|o| HostSnapshot::from_object(o.0))).await
    };
    pub dispatched refresh_harnesses(&self, host_id: &str) -> HostSnapshot => {
        let path = host_path(host_id, "/harnesses/refresh")?;
        match self.write_json_or_conflict("POST", &path, &json!({})).await {
            Ok(Ok(value)) => snapshot(&value, &path),
            Ok(Err(_)) | Err(SessionError::Rejected { .. } | SessionError::DeliveryUncertain { .. }) => {
                let route = format!("/v1/hosts/{host_id}");
                snapshot(&self.get_json(&route, &[]).await?, &route)
            }
            Err(error) => Err(error),
        }
    };
    pub async fn refresh_harness_accounts(&self, host_id: &str) -> Option<HostSnapshot> => {
        let path = host_path(host_id, "/harnesses/accounts/refresh")?;
        match dispatch!(self, self.write_json("POST", &path, &json!({})).await) {
            Ok(value) => snapshot(&value, &path).map(Some),
            Err(SessionError::Rejected { status: 404 | 405, .. }) => Ok(None),
            Err(error) => Err(error),
        }
    };
    pub async fn harness_startup(&self, host_id: &str, harness: &str, host_name: &str) -> StartupRead => {
        let path = harness_path(host_id, harness, "startup")?;
        match dispatch!(self, self.get_json(&path, &[]).await) {
            Ok(v) => HarnessStartup::from_value(&v, harness, host_name).map(StartupRead::Loaded).map_err(malformed(&path)),
            Err(SessionError::HttpStatus { status: 404 }) => Ok(StartupRead::NotReported),
            Err(SessionError::HttpStatus { status: 501 }) => Ok(StartupRead::HostOutdated),
            Err(error) => Err(error),
        }
    };
}

#[cfg(test)]
#[path = "harness_setup_tests.rs"]
mod tests;
