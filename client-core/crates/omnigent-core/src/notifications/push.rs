//! Push device registration: `/v1/notifications/{capabilities,devices}`.

use std::collections::BTreeSet;

use serde_json::{Value, json};

use super::route::is_valid_identifier;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::errors::HostedAuthError;
use crate::http::{HttpHeader, HttpRequest, HttpResponse, TransportError};
use crate::macros::{build, fmt, lut, methods, pub_enums, pub_structs};

/// Whether the server has the push routes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PushSupport<T> {
    /// The route answered.
    Supported(T),
    /// HTTP 404: this server has no push registration routes.
    Unsupported,
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum PushError {
        #[error("{0}")] Endpoint(HostedAuthError),
        #[error("invalid push identifier {value:?}")] InvalidIdentifier { value: String },
        #[error("the push registration has an empty {field}")] EmptyField { field: &'static str },
        #[error("{0}")] Transport(TransportError),
        #[error("the server redirected the push request (HTTP {status})")] Redirect { status: u16 },
        #[error("not signed in")] Unauthorized,
        #[error("not allowed to manage push notifications")] Forbidden,
        #[error("push request failed with HTTP {status}: {body}")] HttpStatus { status: u16, body: String },
        #[error("malformed push capabilities: {message}")] Decode { message: String },
    }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PushCapabilities { pub available: bool, pub missing_configuration: Vec<String>, pub server_url: Option<String>, pub environment: Option<String>, pub topic: Option<String>, pub workspace_id: String, pub local_development: Option<bool> }
    /// `PUT /v1/notifications/devices`.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PushRegistration { installation_id: String, device_token: String, environment: String, topic: String, session_ids: Vec<String> }
}

impl PushCapabilities {
    methods! {
        /// Decodes the capabilities body.
        /// # Errors
        /// [`PushError::Decode`] for missing or mistyped fields.
        pub fn from_json(value: &Value) -> Result<Self, PushError> {
            let obj = value.as_object().ok_or_else(|| decode("expected an object"))?;
            let opt_s = |k: &str| lut! { obj.get(k); None | Some(Value::Null) => Ok(None); Some(Value::String(v)) => Ok(Some(v.clone())); Some(_) => Err(decode(&fmt! { "{k} is not a string" })); };
            let missing_configuration = lut! { obj.get("missing_configuration");
                None | Some(Value::Null) => Vec::new();
                Some(Value::Array(vs)) => vs.iter().map(|v| v.as_str().map(str::to_owned).ok_or_else(|| decode("missing_configuration has a non-string entry"))).collect::<Result<_, _>>()?;
                Some(_) => return Err(decode("missing_configuration is not an array"));
            };
            let local_development = lut! { obj.get("local_development");
                None | Some(Value::Null) => None; Some(Value::Bool(v)) => Some(*v);
                Some(_) => return Err(decode("local_development is not a boolean"));
            };
            Ok(build! { Self {
                available: obj.get("available").and_then(Value::as_bool).ok_or_else(|| decode("available is not a boolean"))?,
                missing_configuration, server_url: opt_s("server_url")?, environment: opt_s("environment")?, topic: opt_s("topic")?,
                workspace_id: opt_s("workspace_id")?.ok_or_else(|| decode("workspace_id is missing"))?, local_development,
            } })
        }
    }
}

impl PushRegistration {
    methods! {
        /// A registration for the watched `session_ids`, sorted and unique.
        /// # Errors
        /// [`PushError::InvalidIdentifier`] or [`PushError::EmptyField`].
        pub fn new(installation_id: &str, device_token: &str, environment: &str, topic: &str, session_ids: impl IntoIterator<Item = String>) -> Result<Self, PushError> {
            let check_id = |v: &str| if is_valid_identifier(v) { Ok(()) } else { Err(PushError::InvalidIdentifier { value: v.to_owned() }) };
            check_id(installation_id)?;
            for (field, val) in [("device_token", device_token), ("environment", environment), ("topic", topic)] {
                if val.is_empty() { return Err(PushError::EmptyField { field }); }
            }
            let session_ids: BTreeSet<String> = session_ids.into_iter().collect();
            session_ids.iter().try_for_each(|id| check_id(id))?;
            Ok(build! { Self {
                installation_id: installation_id.to_owned(), device_token: device_token.to_owned(),
                environment: environment.to_owned(), topic: topic.to_owned(), session_ids: session_ids.into_iter().collect(),
            } })
        }
        #[must_use] pub fn installation_id(&self) -> &str => "The installation id." { &self.installation_id }
        #[must_use] pub fn session_ids(&self) -> &[String] => "Sorted, unique session ids." { &self.session_ids }
        #[must_use] pub fn body(&self) -> Value => "Request body without user id." {
            json!({"installation_id": self.installation_id, "device_token": self.device_token, "environment": self.environment, "topic": self.topic, "session_ids": self.session_ids})
        }
    }
}

methods! {
    fn decode(message: &str) -> PushError { PushError::Decode { message: message.to_owned() } }
    fn request(endpoint: &ServerEndpoint, bearer: Option<&SecretString>, method: &str, path: &str, body: Option<&Value>) -> Result<HttpRequest, PushError> {
        let mut req = endpoint.request_with(method, path, &[], "application/json", bearer).map_err(PushError::Endpoint)?;
        if let Some(body) = body {
            req.headers.push(HttpHeader::new("Content-Type", "application/json"));
            req.body = Some(body.to_string().into_bytes());
        }
        Ok(req)
    }
    /// `GET /v1/notifications/capabilities`.
    /// # Errors
    /// [`PushError::Endpoint`].
    pub fn capabilities_request(endpoint: &ServerEndpoint, bearer: Option<&SecretString>) -> Result<HttpRequest, PushError> {
        request(endpoint, bearer, "GET", "/v1/notifications/capabilities", None)
    }
    /// `PUT /v1/notifications/devices`.
    /// # Errors
    /// [`PushError::Endpoint`].
    pub fn register_request(endpoint: &ServerEndpoint, bearer: Option<&SecretString>, registration: &PushRegistration) -> Result<HttpRequest, PushError> {
        request(endpoint, bearer, "PUT", "/v1/notifications/devices", Some(&registration.body()))
    }
    /// `DELETE /v1/notifications/devices/{installation_id}`.
    /// # Errors
    /// [`PushError::InvalidIdentifier`] or [`PushError::Endpoint`].
    pub fn unregister_request(endpoint: &ServerEndpoint, bearer: Option<&SecretString>, installation_id: &str) -> Result<HttpRequest, PushError> {
        if !is_valid_identifier(installation_id) { return Err(PushError::InvalidIdentifier { value: installation_id.to_owned() }); }
        request(endpoint, bearer, "DELETE", &fmt! { "/v1/notifications/devices/{installation_id}" }, None)
    }
    fn supported(result: Result<HttpResponse, TransportError>) -> Result<PushSupport<HttpResponse>, PushError> {
        let resp = result.map_err(PushError::Transport)?;
        lut! { resp.status;
            200..=299 => Ok(PushSupport::Supported(resp)); 404 => Ok(PushSupport::Unsupported);
            status @ 300..=399 => Err(PushError::Redirect { status });
            401 => Err(PushError::Unauthorized); 403 => Err(PushError::Forbidden);
            status => Err(build! { PushError::HttpStatus { status, body: String::from_utf8_lossy(&resp.body).into_owned() } });
        }
    }
    /// Maps the result of [`capabilities_request`].
    /// # Errors
    /// See [`PushError`].
    pub fn capabilities_response(result: Result<HttpResponse, TransportError>) -> Result<PushSupport<PushCapabilities>, PushError> {
        lut! { supported(result)?;
            PushSupport::Unsupported => Ok(PushSupport::Unsupported);
            PushSupport::Supported(r) => PushCapabilities::from_json(&serde_json::from_slice::<Value>(&r.body).map_err(|e| decode(&e.to_string()))?).map(PushSupport::Supported);
        }
    }
    /// Maps the result of [`register_request`] or [`unregister_request`].
    /// # Errors
    /// See [`PushError`].
    pub fn mutation_response(result: Result<HttpResponse, TransportError>) -> Result<PushSupport<()>, PushError> {
        Ok(lut! { supported(result)?; PushSupport::Supported(_) => PushSupport::Supported(()); PushSupport::Unsupported => PushSupport::Unsupported; })
    }
}
