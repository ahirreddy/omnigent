//! The workspace API's error taxonomy and the status policy that produces it.

use serde_json::Value;

use super::path::PathError;
use crate::client::SessionError;
use crate::http::HttpResponse;
use crate::macros::{pub_enums, pub_structs};

const MAX_MESSAGE_CHARS: usize = 1000;

pub_enums! {
    #[derive(Debug, Clone, PartialEq, thiserror::Error)] pub enum WorkspaceError {
        #[error("{0}")] InvalidPath(#[from] PathError),
        #[error("The session or environment identifier is invalid.")] InvalidIdentifier { value: String },
        #[error("{reason}")] InvalidQuery { reason: String },
        #[error("{0}")] Session(#[from] SessionError),
        #[error("{message}")] Rejected { status: u16, code: Option<String>, message: String },
        #[error("{message}")] Forbidden { message: String },
        #[error("{message}")] PathUnreachable { message: String, reachable_roots: Vec<String> },
        #[error("{message}")] NotFound { path: String, message: String },
        #[error("This file has no changes in this session.")] NotChanged { path: String },
        #[error("{message}")] Unavailable { message: String },
        #[error("Content search is not enabled on this server.")] ContentSearchDisabled,
        #[error("{message}")] SearchFailed { message: String },
        #[error("{message}")] ChangesUnavailable { message: String },
        #[error("{message}")] RunnerOffline { message: String },
        #[error("{message}")] Server { status: u16, code: Option<String>, message: String },
        #[error("{path} is a {actual}, not a {expected}.")] UnexpectedKind { path: String, expected: &'static str, actual: &'static str },
        #[error("The server returned workspace data this app could not read. Check the server version.")] MalformedResponse { detail: String },
    }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub(super) enum NotFoundMeaning { Path, Diff, ContentSearch, Environment, Session }
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Default)] pub(super) struct ServerFailure { pub(super) code: Option<String>, pub(super) message: Option<String>, pub(super) reachable_roots: Vec<String> }
}

impl WorkspaceError {
    pub(super) fn malformed(context: &str, detail: impl std::fmt::Display) -> Self {
        Self::MalformedResponse {
            detail: format!("{context}: {detail}"),
        }
    }

    /// Whether this error ended the connection (a `401`), so the caller must disconnect.
    #[must_use]
    pub const fn ends_connection(&self) -> bool {
        matches!(self, Self::Session(SessionError::Unauthorized { .. }))
    }
}

impl ServerFailure {
    pub(super) fn from_body(body: &[u8]) -> Self {
        let Ok(value) = serde_json::from_slice::<Value>(body) else {
            return Self::default();
        };
        Self::from_value(&value)
    }

    pub(super) fn from_value(value: &Value) -> Self {
        let text = |value: Option<&Value>| {
            value
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|text| !text.is_empty())
                .map(|text| text.chars().take(MAX_MESSAGE_CHARS).collect::<String>())
        };
        match value.get("error") {
            Some(Value::Object(error)) => Self {
                code: text(error.get("code")),
                message: text(error.get("message")),
                reachable_roots: error
                    .get("reachable_roots")
                    .and_then(Value::as_array)
                    .map(|roots| {
                        roots
                            .iter()
                            .filter_map(Value::as_str)
                            .map(str::to_owned)
                            .collect()
                    })
                    .unwrap_or_default(),
            },
            Some(error @ Value::String(_)) => Self {
                message: text(Some(error)),
                ..Self::default()
            },
            _ => Self {
                message: text(value.get("detail")),
                ..Self::default()
            },
        }
    }

    fn message_or(&self, fallback: impl FnOnce() -> String) -> String {
        self.message.clone().unwrap_or_else(fallback)
    }
}

pub(super) fn check(
    response: &HttpResponse,
    meaning: NotFoundMeaning,
    path: &str,
    context: &str,
) -> Result<Value, WorkspaceError> {
    let status = response.status;
    if status == 200 {
        return serde_json::from_slice(&response.body)
            .map_err(|error| WorkspaceError::malformed(context, error));
    }
    if (300..=399).contains(&status) {
        return Err(SessionError::RedirectNotAllowed { status }.into());
    }
    let failure = ServerFailure::from_body(&response.body);
    let generic = || format!("The server returned HTTP {status} for {context}.");
    Err(match status {
        401 => SessionError::Unauthorized {
            reason: failure.message,
        }
        .into(),
        403 if !failure.reachable_roots.is_empty() => WorkspaceError::PathUnreachable {
            message: failure.message_or(|| "This path is outside the session's reach.".into()),
            reachable_roots: failure.reachable_roots,
        },
        403 => WorkspaceError::Forbidden {
            message: failure
                .message_or(|| "The server denied access to this session's files.".into()),
        },
        400 | 422 => WorkspaceError::Rejected {
            status,
            message: failure.message_or(generic),
            code: failure.code,
        },
        404 => not_found(meaning, path, &failure),
        409 if failure.code.as_deref() == Some("conflict")
            && failure
                .message
                .as_deref()
                .is_some_and(|text| text.contains("not bound to a runner")) =>
        {
            WorkspaceError::RunnerOffline {
                message: failure.message_or(generic),
            }
        }
        500 if meaning != NotFoundMeaning::Environment
            && failure.code.as_deref() == Some("git_status_failed") =>
        {
            WorkspaceError::ChangesUnavailable {
                message: failure.message_or(generic),
            }
        }
        503 if failure.code.as_deref() == Some("runner_unavailable") => {
            WorkspaceError::RunnerOffline {
                message: failure.message_or(|| {
                    "The session's runner is offline. Reconnect it and try again.".into()
                }),
            }
        }
        _ => WorkspaceError::Server {
            status,
            message: failure.message_or(generic),
            code: failure.code,
        },
    })
}

fn not_found(meaning: NotFoundMeaning, path: &str, failure: &ServerFailure) -> WorkspaceError {
    let path_missing = failure.code.as_deref() == Some("not_found");
    match meaning {
        NotFoundMeaning::Diff if path_missing => WorkspaceError::NotChanged {
            path: path.to_owned(),
        },
        NotFoundMeaning::Path if path_missing => WorkspaceError::NotFound {
            path: path.to_owned(),
            message: failure.message_or(|| format!("{path} was not found.")),
        },
        NotFoundMeaning::ContentSearch
            if failure
                .message
                .as_deref()
                .is_some_and(|message| message.contains("content search is disabled")) =>
        {
            WorkspaceError::ContentSearchDisabled
        }
        _ => WorkspaceError::Unavailable {
            message: failure.message_or(|| "This session has no workspace files.".into()),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::http::HttpHeader;
    use crate::testing::{chk, eqs};
    fn fail(status: u16, body: &str, m: NotFoundMeaning) -> WorkspaceError {
        let resp = HttpResponse {
            status,
            headers: vec![HttpHeader::new("Content-Type", "application/json")],
            body: body.as_bytes().to_vec(),
        };
        check(&resp, m, "src/a.rs", "test").unwrap_err()
    }

    #[test]
    fn failure_parsing_and_status_policy() {
        use {NotFoundMeaning as M, WorkspaceError as E};
        let long = format!(r#"{{"detail":"{}"}}"#, "x".repeat(5000));
        assert!(fail(401, r#"{"error":"expired"}"#, M::Path).ends_connection());
        eqs! {
            ServerFailure::from_body(br#"{"detail":"nope"}"#).message.as_deref() => Some("nope");
            ServerFailure::from_body(long.as_bytes()).message.unwrap().chars().count() => MAX_MESSAGE_CHARS;
            fail(302, "", M::Path) => E::Session(SessionError::RedirectNotAllowed { status: 302 });
            fail(404, r#"{"error":{"code":"not_found","message":"x"}}"#, M::Diff) => E::NotChanged { path: "src/a.rs".into() };
            fail(404, r#"{"detail":"Workspace content search is disabled"}"#, M::ContentSearch) => E::ContentSearchDisabled;
        }
        chk! {
            fail(403, r#"{"error":{"message":"no","reachable_roots":["/w"]}}"#, M::Path) => E::PathUnreachable { .. };
            fail(409, r#"{"error":{"code":"conflict","message":"not bound to a runner"}}"#, M::Session) => E::RunnerOffline { .. };
            fail(500, r#"{"error":{"code":"git_status_failed","message":"t"}}"#, M::Session) => E::ChangesUnavailable { .. };
            fail(503, r#"{"error":{"code":"runner_unavailable"}}"#, M::Path) => E::RunnerOffline { .. };
            fail(200, "not json", M::Path) => E::MalformedResponse { .. };
        }
    }
}
