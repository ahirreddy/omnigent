use std::collections::BTreeMap;

use serde_json::{Value, json};

use super::json::Obj;
use super::requests::{
    host_path, invalid_input, malformed, malformed_detail, rejected, rejection_message,
    validate_identifier, validate_ids,
};
use super::{ClientCore, SessionError};
use crate::harness_accounts::{
    HarnessStartup, HostSnapshot, InstallOutcome, LoginStart, LoginStartOutcome, LoginStatus,
    StartupRead, account_key, busy_login_id,
};
use crate::harness_setup::{
    CredentialInput, DetectedCredential, HarnessAvailability, HarnessSetupCatalog, SetupFeatures,
    SetupHost, acknowledged_availability, credential_body, harness_definitions, ordered_hosts,
};
use crate::http::HttpTransport;

impl<T: HttpTransport> ClientCore<T> {
    /// The setup features, the server's harness setup steps and the hosts.
    pub async fn harness_setup_catalog(&self) -> Result<HarnessSetupCatalog, SessionError> {
        dispatched!(self, {
            let info = self
                .server_info(super::requests::InfoReadMode::Refresh)
                .await?;
            let features = SetupFeatures::from_value(&info).map_err(malformed_detail)?;
            let harnesses = match self.get_json("/v1/harnesses", &[]).await {
                Ok(value) => harness_definitions(&value).map_err(malformed("/v1/harnesses"))?,
                Err(SessionError::HttpStatus { status: 404 }) => Vec::new(),
                Err(error) => return Err(error),
            };
            let hosts = self.decoded_hosts(SetupHost::from_value).await?;
            Ok(HarnessSetupCatalog {
                features,
                harnesses,
                hosts: ordered_hosts(hosts),
            })
        })
    }

    /// Installs `harness` on `host_id`; returns the host's refreshed readiness.
    pub async fn install_harness(
        &self,
        host_id: &str,
        harness: &str,
    ) -> Result<BTreeMap<String, HarnessAvailability>, SessionError> {
        let path = harness_path(host_id, harness, "install")?;
        self.write_acked("POST", &path, &json!({}), acknowledged_availability)
            .await
    }

    /// Writes a credential for `harness` on `host_id`; returns the host's refreshed readiness.
    pub async fn store_harness_credential(
        &self,
        host_id: &str,
        harness: &str,
        input: &CredentialInput,
    ) -> Result<BTreeMap<String, HarnessAvailability>, SessionError> {
        let path = harness_path(host_id, harness, "credential")?;
        let body = credential_body(input).map_err(invalid_input)?;
        self.write_acked("POST", &path, &body, acknowledged_availability)
            .await
    }

    /// The credentials `host_id` already has (non-secret descriptors), for adopting one.
    pub async fn detected_credentials(
        &self,
        host_id: &str,
    ) -> Result<Vec<DetectedCredential>, SessionError> {
        let path = host_path(host_id, "/credentials/detected")?;
        self.get_list(&path, &[], "credentials", DetectedCredential::from_value)
            .await
    }

    /// Installs (or updates) `harness` on `host_id`, keeping the version and accounts the host reported.
    pub async fn install_harness_reporting(
        &self,
        host_id: &str,
        harness: &str,
    ) -> Result<InstallOutcome, SessionError> {
        let path = harness_path(host_id, harness, "install")?;
        self.write_acked("POST", &path, &json!({}), |value| {
            let harnesses = acknowledged_availability(value)?;
            let obj = Obj::of(value, &path)?;
            let mut snapshot = HostSnapshot::from_object(obj.0)?;
            snapshot.harnesses = Some(harnesses);
            Ok(InstallOutcome {
                snapshot,
                version: obj.str("version")?,
            })
        })
        .await
    }

    /// Starts Codex's device-code sign-in on `host_id`; another one in progress is `Busy`.
    pub async fn start_harness_login(
        &self,
        host_id: &str,
        harness: &str,
    ) -> Result<LoginStartOutcome, SessionError> {
        let path = login_path(host_id, harness, "login", None)?;
        match dispatch!(
            self,
            self.write_json_or_conflict("POST", &path, &json!({})).await
        )? {
            Ok(value) => LoginStart::from_value(&value)
                .map(LoginStartOutcome::Started)
                .map_err(malformed(&path)),
            Err(body) => busy_login_id(&body).map_or_else(
                || {
                    Err(rejected(
                        409,
                        rejection_message(body.to_string().as_bytes(), 409),
                    ))
                },
                |login_id| Ok(LoginStartOutcome::Busy { login_id }),
            ),
        }
    }

    /// A device sign-in's status.
    pub async fn harness_login_status(
        &self,
        host_id: &str,
        harness: &str,
        login_id: &str,
    ) -> Result<LoginStatus, SessionError> {
        let path = login_path(host_id, harness, "login", Some(login_id))?;
        self.get_decoded(&path, &[], LoginStatus::from_value).await
    }

    /// Cancels a device sign-in.
    pub async fn cancel_harness_login(
        &self,
        host_id: &str,
        harness: &str,
        login_id: &str,
    ) -> Result<(), SessionError> {
        let path = login_path(host_id, harness, "login", Some(login_id))?;
        self.delete(&path).await
    }

    /// Signs Codex or Claude out on `host_id`; returns the refreshed readiness and accounts.
    pub async fn sign_out_harness(
        &self,
        host_id: &str,
        harness: &str,
    ) -> Result<HostSnapshot, SessionError> {
        let path = login_path(host_id, harness, "logout", None)?;
        self.write_decoded("POST", &path, &json!({}), |value| {
            Obj::of(value, &path).and_then(|obj| HostSnapshot::from_object(obj.0))
        })
        .await
    }

    /// Asks `host_id` to check its harnesses now.
    pub async fn refresh_harnesses(&self, host_id: &str) -> Result<HostSnapshot, SessionError> {
        dispatched!(self, {
            let path = host_path(host_id, "/harnesses/refresh")?;
            match self.write_json_or_conflict("POST", &path, &json!({})).await {
                Ok(Ok(value)) => snapshot(&value, &path),
                // 409 refresh_unsupported, another refusal, or a host too slow to answer (504).
                Ok(Err(_))
                | Err(SessionError::Rejected { .. } | SessionError::DeliveryUncertain { .. }) => {
                    let route = format!("/v1/hosts/{host_id}");
                    snapshot(&self.get_json(&route, &[]).await?, &route)
                }
                Err(error) => Err(error),
            }
        })
    }

    /// Asks `host_id` to probe its harness accounts once (throttled by the server), as Settings does when it shows the host; `None` from a server without the route.
    pub async fn refresh_harness_accounts(
        &self,
        host_id: &str,
    ) -> Result<Option<HostSnapshot>, SessionError> {
        let path = host_path(host_id, "/harnesses/accounts/refresh")?;
        match dispatch!(self, self.write_json("POST", &path, &json!({})).await) {
            Ok(value) => snapshot(&value, &path).map(Some),
            Err(SessionError::Rejected {
                status: 404 | 405, ..
            }) => Ok(None),
            Err(error) => Err(error),
        }
    }

    /// `harness`'s startup command on `host_id` (named `host_name`), or why the host does not report it: `404` (not reported) or `501` (an older host).
    pub async fn harness_startup(
        &self,
        host_id: &str,
        harness: &str,
        host_name: &str,
    ) -> Result<StartupRead, SessionError> {
        let path = harness_path(host_id, harness, "startup")?;
        match dispatch!(self, self.get_json(&path, &[]).await) {
            Ok(value) => HarnessStartup::from_value(&value, harness, host_name)
                .map(StartupRead::Loaded)
                .map_err(malformed(&path)),
            Err(SessionError::HttpStatus { status: 404 }) => Ok(StartupRead::NotReported),
            Err(SessionError::HttpStatus { status: 501 }) => Ok(StartupRead::HostOutdated),
            Err(error) => Err(error),
        }
    }
}

fn harness_path(host_id: &str, harness: &str, suffix: &str) -> Result<String, SessionError> {
    validate_ids(&[host_id, harness])?;
    Ok(format!("/v1/hosts/{host_id}/harnesses/{harness}/{suffix}"))
}

fn login_path(
    host_id: &str,
    harness: &str,
    operation: &str,
    login_id: Option<&str>,
) -> Result<String, SessionError> {
    let base = harness_path(host_id, &account_key(harness), operation)?;
    match login_id {
        Some(id) => {
            validate_identifier(id)?;
            Ok(format!("{base}/{id}"))
        }
        None => Ok(base),
    }
}

fn snapshot(value: &Value, path: &str) -> Result<HostSnapshot, SessionError> {
    Obj::of(value, path)
        .and_then(|obj| HostSnapshot::from_object(obj.0))
        .map_err(malformed(path))
}

#[cfg(test)]
#[path = "harness_setup_tests.rs"]
mod tests;
