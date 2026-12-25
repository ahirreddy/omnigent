//! The workspace API's error taxonomy and the status policy that produces it.

use serde_json::Value;

use super::path::PathError;
use crate::client::SessionError;
use crate::http::HttpResponse;
use crate::macros::pub_enums;

const MAX_MESSAGE_CHARS: usize = 1000;

pub_enums! {
    /// Why a workspace operation failed.
    #[derive(Debug, Clone, PartialEq, thiserror::Error)]
    pub enum WorkspaceError {
        #[error("{0}")] InvalidPath(PathError) => "A path that cannot be sent. Nothing was sent.",
        #[error("The session or environment identifier is invalid.")] InvalidIdentifier { value: String => "The rejected value." } => "A session or environment id that cannot be a path segment. Nothing was sent.",
        #[error("{reason}")] InvalidQuery { reason: String => "What to fix." } => "A query, limit or glob the server would refuse. Nothing was sent.",
        #[error("{0}")] Session(SessionError) => "Connection, transport, redirect and authentication failures, with the session client's meaning.",
        #[error("{message}")] Rejected {
            status: u16 => "The status.",
            code: Option<String> => "The server's machine code, when it sent one.",
            message: String => "The server's explanation.",
        } => "The server refused the path or query (400 or 422).",
        #[error("{message}")] Forbidden { message: String => "The server's explanation." } => "HTTP 403 without reachable roots.",
        #[error("{message}")] PathUnreachable {
            message: String => "The server's explanation.",
            reachable_roots: Vec<String> => "Absolute roots the environment can reach.",
        } => "HTTP 403 for a path outside everything the environment can reach.",
        #[error("{message}")] NotFound {
            path: String => "The path asked for.",
            message: String => "The server's explanation.",
        } => "HTTP 404 for a file or directory.",
        #[error("This file has no changes in this session.")] NotChanged { path: String => "The path asked for." } => "HTTP 404 from the diff route: the file has no changes this session.",
        #[error("{message}")] Unavailable { message: String => "The server's explanation." } => "HTTP 404 meaning the session has no filesystem (no `os_env`), or the session is gone.",
        #[error("Content search is not enabled on this server.")] ContentSearchDisabled => "The server has content search turned off (`workspace_content_search`).",
        #[error("{message}")] SearchFailed { message: String => "The server's explanation." } => "Content search ran but failed, for example an invalid regular expression.",
        #[error("{message}")] ChangesUnavailable { message: String => "The server's explanation." } => "The change list could not be computed (500 `git_status_failed`).",
        #[error("{message}")] RunnerOffline { message: String => "The server's explanation." } => "The session has no connected runner to serve this read.",
        #[error("{message}")] Server {
            status: u16 => "The status.",
            code: Option<String> => "The server's machine code, when it sent one.",
            message: String => "The server's explanation, or a generic one.",
        } => "Any other status.",
        #[error("{path} is a {actual}, not a {expected}.")] UnexpectedKind {
            path: String => "The path asked for.",
            expected: &'static str => "What the operation needs.",
            actual: &'static str => "What the server returned.",
        } => "A directory came back where a file was asked for, or the reverse.",
        #[error("The server returned workspace data this app could not read. Check the server version.")] MalformedResponse { detail: String => "What was wrong, for logs." } => "The body is not the shape the contract promises.",
    }
}

impl From<PathError> for WorkspaceError {
    fn from(error: PathError) -> Self {
        Self::InvalidPath(error)
    }
}

impl From<SessionError> for WorkspaceError {
    fn from(error: SessionError) -> Self {
        Self::Session(error)
    }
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

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub(super) struct ServerFailure {
    pub(super) code: Option<String>,
    pub(super) message: Option<String>,
    pub(super) reachable_roots: Vec<String>,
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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum NotFoundMeaning {
    Path,
    Diff,
    ContentSearch,
    Environment,
    Session,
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
        use NotFoundMeaning as M;
        use WorkspaceError as E;

        assert_eq!(
            ServerFailure::from_body(br#"{"detail":"nope"}"#)
                .message
                .as_deref(),
            Some("nope")
        );
        let long = format!(r#"{{"detail":"{}"}}"#, "x".repeat(5000));
        assert_eq!(
            ServerFailure::from_body(long.as_bytes())
                .message
                .unwrap()
                .chars()
                .count(),
            MAX_MESSAGE_CHARS
        );

        assert!(fail(401, r#"{"error":"expired"}"#, M::Path).ends_connection());
        assert_eq!(
            fail(302, "", M::Path),
            E::Session(SessionError::RedirectNotAllowed { status: 302 })
        );
        assert!(matches!(
            fail(
                403,
                r#"{"error":{"message":"no","reachable_roots":["/w"]}}"#,
                M::Path
            ),
            E::PathUnreachable { .. }
        ));
        assert_eq!(
            fail(
                404,
                r#"{"error":{"code":"not_found","message":"x"}}"#,
                M::Diff
            ),
            E::NotChanged {
                path: "src/a.rs".into()
            }
        );
        assert_eq!(
            fail(
                404,
                r#"{"detail":"Workspace content search is disabled"}"#,
                M::ContentSearch
            ),
            E::ContentSearchDisabled
        );
        assert!(matches!(
            fail(
                409,
                r#"{"error":{"code":"conflict","message":"not bound to a runner"}}"#,
                M::Session
            ),
            E::RunnerOffline { .. }
        ));
        assert!(matches!(
            fail(
                500,
                r#"{"error":{"code":"git_status_failed","message":"t"}}"#,
                M::Session
            ),
            E::ChangesUnavailable { .. }
        ));
        assert!(matches!(
            fail(503, r#"{"error":{"code":"runner_unavailable"}}"#, M::Path),
            E::RunnerOffline { .. }
        ));
        assert!(matches!(
            fail(200, "not json", M::Path),
            E::MalformedResponse { .. }
        ));
    }
}
