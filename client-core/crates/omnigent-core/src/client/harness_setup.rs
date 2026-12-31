use serde_json::{Value, json};

use super::SessionError;
use super::json::Obj;
use super::requests::{
    host_path, invalid_input, malformed, malformed_detail, rejected, rejection_message,
    validate_identifier, validate_ids,
};
use crate::harness_accounts::{
    HostSnapshot, LoginStart, LoginStartOutcome, LoginStatus, account_key, busy_login_id,
};
use crate::harness_setup::{
    CredentialInput, DetectedCredential, HarnessAvailabilityEntry, HarnessSetupCatalog, SetupHost,
    acknowledged_availability, credential_body, harness_definitions, ordered_hosts,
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
        let (info, harnesses, hosts) = futures::future::try_join3(
            self.server_info(super::requests::InfoReadMode::Refresh),
            async {
                match self.get_json("/v1/harnesses", &[]).await {
                    Ok(v) => harness_definitions(&v).map_err(malformed("/v1/harnesses")),
                    Err(SessionError::HttpStatus { status: 404 }) => Ok(Vec::new()),
                    Err(e) => Err(e),
                }
            },
            self.decoded_hosts(SetupHost::from_value),
        ).await?;
        let mut catalog = HarnessSetupCatalog::from_info(&info).map_err(malformed_detail)?;
        catalog.harnesses = harnesses;
        catalog.hosts = ordered_hosts(hosts);
        Ok(catalog)
    };
    pub write_ack install_harness(&self, host_id: &str, harness: &str) -> Vec<HarnessAvailabilityEntry> =>
        ("POST", &harness_path(host_id, harness, "install")?, &json!({}), acknowledged_availability);
    pub write_ack store_harness_credential(&self, host_id: &str, harness: &str, input: &CredentialInput) -> Vec<HarnessAvailabilityEntry> =>
        ("POST", &harness_path(host_id, harness, "credential")?, &credential_body(input).map_err(invalid_input)?, acknowledged_availability);
    pub get_list detected_credentials(&self, host_id: &str) -> DetectedCredential =>
        (&host_path(host_id, "/credentials/detected")?, &[], "credentials", DetectedCredential::from_value);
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
}
