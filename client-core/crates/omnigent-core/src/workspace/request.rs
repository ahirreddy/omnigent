//! Typed requests for the session workspace routes, and their decoding.

use serde_json::{Value, json};
use url::Url;

use super::content::{FileContent, file_content};
use super::download::{ByteRange, FileDownload, file_download};
use super::error::{NotFoundMeaning, WorkspaceError, check};
use super::model::{
    ChangesList, DirectoryPage, FileDiffContent, FileWritten, PathSearchResult, SessionFilesPage,
    WorkspaceEnvironment, changes, directory_page, environments, file_diff, file_written,
    path_search, session_files, single_environment,
};
use super::path::WorkspacePath;
use super::search::{
    ContentSearchQuery, ContentSearchResult, PathSearchQuery, content_search, joined_globs,
};
use crate::attachments::policy::is_identifier;
use crate::auth::SecretString;
use crate::auth::endpoint::ServerEndpoint;
use crate::auth::hosted::HostedConnection;
use crate::client::SessionError;
use crate::http::{HttpHeader, HttpRequest, HttpResponse};
use crate::macros::{pub_enums, pub_structs};

/// The environment every session's primary workspace uses.
pub const DEFAULT_ENVIRONMENT_ID: &str = "default";
/// The largest directory page the server returns.
pub const MAX_DIRECTORY_LIMIT: u32 = 1000;

pub_structs! {
    /// One page of a directory.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct DirectoryQuery {
        pub path: WorkspacePath => "The directory; the root lists the environment root.",
        pub limit: u32 => "Entries per page, `1..=1000`.",
        pub after: Option<String> => "The previous page's [`DirectoryPage::next_cursor`].",
    }
}

impl DirectoryQuery {
    /// The first page of `path`, as large as the server allows.
    #[must_use]
    pub const fn first_page(path: WorkspacePath) -> Self {
        Self {
            path,
            limit: MAX_DIRECTORY_LIMIT,
            after: None,
        }
    }
}

pub_structs! {
    /// One page of session files.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct SessionFilesQuery {
        pub limit: u32 => "Files per page, `1..=1000`.",
        pub after: Option<String> => "The previous page's [`SessionFilesPage::next_cursor`].",
    }
    /// A file's new text.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct FileWrite {
        pub path: WorkspacePath => "The file; created with its parent folders when missing.",
        pub content: String => "The whole new content, written as UTF-8.",
    }
    /// A file's raw bytes.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub struct FileDownloadQuery {
        pub path: WorkspacePath => "The file.",
        pub range: Option<ByteRange> => "The bytes wanted; `None` for the whole file.",
    }
}

/// The server-enforced boundary for an automatic chat image read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ChatImageScope {
    /// A file under the displayed session's workspace.
    Workspace,
    /// An absolute path under a same-host worker's workspace, authorized by the server.
    Family,
}

impl ChatImageScope {
    const fn name(self) -> &'static str {
        match self {
            Self::Workspace => "workspace",
            Self::Family => "family",
        }
    }
}

pub_enums! {
    /// What to ask for.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum WorkspaceOperation {
        ListEnvironments => "The session's environments.",
        GetEnvironment => "The request's environment.",
        ListDirectory(DirectoryQuery) => "A directory page.",
        ReadFile(WorkspacePath) => "A file's content.",
        ReadChatImage {
            path: WorkspacePath => "The canonical path segments, without a leading slash.",
            scope: ChatImageScope => "The boundary the server must enforce.",
        } => "An inline image, with a scope the server must acknowledge.",
        WriteFile(FileWrite) => "Replaces a file's content.",
        SearchPaths(PathSearchQuery) => "Files by name.",
        SearchContent(ContentSearchQuery) => "Lines by content.",
        ListChanges => "The session's changed files.",
        FileDiff(WorkspacePath) => "A changed file's before and after text.",
        DownloadFile(FileDownloadQuery) => "A file's raw bytes, whole or one range, without the read cap.",
        ListSessionFiles(SessionFilesQuery) => "Files uploaded to the session. The environment is not used.",
    }
    /// A decoded response.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum WorkspaceResponse {
        Environments(Vec<WorkspaceEnvironment>) => "[`WorkspaceOperation::ListEnvironments`].",
        Environment(WorkspaceEnvironment) => "[`WorkspaceOperation::GetEnvironment`].",
        Directory(DirectoryPage) => "[`WorkspaceOperation::ListDirectory`].",
        File(FileContent) => "[`WorkspaceOperation::ReadFile`].",
        Written(FileWritten) => "[`WorkspaceOperation::WriteFile`].",
        PathSearch(PathSearchResult) => "[`WorkspaceOperation::SearchPaths`].",
        ContentSearch(ContentSearchResult) => "[`WorkspaceOperation::SearchContent`].",
        Changes(ChangesList) => "[`WorkspaceOperation::ListChanges`].",
        FileDiff(FileDiffContent) => "[`WorkspaceOperation::FileDiff`].",
        SessionFiles(SessionFilesPage) => "[`WorkspaceOperation::ListSessionFiles`].",
        Download(FileDownload) => "[`WorkspaceOperation::DownloadFile`].",
    }
}

/// A validated workspace request.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorkspaceRequest {
    session_id: String,
    environment_id: String,
    operation: WorkspaceOperation,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Route {
    pub(super) method: &'static str,
    pub(super) body: Option<Value>,
    pub(super) path: String,
    pub(super) segments: Vec<String>,
    pub(super) query: Vec<(&'static str, String)>,
    /// Headers beyond the connection's own, such as a download's `Range`.
    pub(super) headers: Vec<HttpHeader>,
}

impl Route {
    pub(super) fn with_headers(&self, mut request: HttpRequest) -> HttpRequest {
        request.headers.extend(self.headers.iter().cloned());
        request
    }
}

fn identifier(value: &str) -> Result<(), WorkspaceError> {
    if is_identifier(value) {
        Ok(())
    } else {
        Err(WorkspaceError::InvalidIdentifier {
            value: value.to_owned(),
        })
    }
}

fn page_limit(limit: u32) -> Result<(), WorkspaceError> {
    if (1..=MAX_DIRECTORY_LIMIT).contains(&limit) {
        Ok(())
    } else {
        Err(WorkspaceError::InvalidQuery {
            reason: "Request between 1 and 1,000 entries per page.".to_owned(),
        })
    }
}

fn cursor(after: Option<&str>) -> Result<(), WorkspaceError> {
    if after.is_some_and(str::is_empty) {
        return Err(WorkspaceError::InvalidQuery {
            reason: "The page cursor is empty.".to_owned(),
        });
    }
    Ok(())
}

impl WorkspaceRequest {
    /// Validates the ids and the operation's inputs.
    /// # Errors
    /// [`WorkspaceError::InvalidIdentifier`] for an id that is not one plain path segment, [`WorkspaceError::InvalidPath`] for the root where a file is required, and [`WorkspaceError::InvalidQuery`] for a blank or multi-line query, a limit out of range, an empty cursor or a malformed filter.
    pub fn new(
        session_id: &str,
        environment_id: &str,
        operation: WorkspaceOperation,
    ) -> Result<Self, WorkspaceError> {
        identifier(session_id)?;
        identifier(environment_id)?;
        match &operation {
            WorkspaceOperation::FileDiff(path) | WorkspaceOperation::ReadChatImage { path, .. }
                if path.is_host() =>
            {
                return Err(super::path::PathError::Absolute.into());
            }
            WorkspaceOperation::ListDirectory(DirectoryQuery { limit, after, .. })
            | WorkspaceOperation::ListSessionFiles(SessionFilesQuery { limit, after }) => {
                page_limit(*limit)?;
                cursor(after.as_deref())?;
            }
            WorkspaceOperation::ReadFile(path)
            | WorkspaceOperation::ReadChatImage { path, .. }
            | WorkspaceOperation::FileDiff(path)
            | WorkspaceOperation::WriteFile(FileWrite { path, .. })
            | WorkspaceOperation::DownloadFile(FileDownloadQuery { path, .. })
                if path.is_root() =>
            {
                return Err(super::path::PathError::Root.into());
            }
            WorkspaceOperation::DownloadFile(FileDownloadQuery {
                range: Some(range), ..
            }) if range.length == 0 || range.offset.checked_add(range.length).is_none() => {
                return Err(WorkspaceError::InvalidQuery {
                    reason: "Request at least one byte, within the file.".to_owned(),
                });
            }
            WorkspaceOperation::ReadChatImage {
                scope: ChatImageScope::Family,
                ..
            } if environment_id != DEFAULT_ENVIRONMENT_ID => {
                return Err(WorkspaceError::InvalidQuery {
                    reason: "Family image previews require the primary environment.".to_owned(),
                });
            }
            WorkspaceOperation::SearchPaths(query) => query.validate()?,
            WorkspaceOperation::SearchContent(query) => query.validate()?,
            _ => {}
        }
        Ok(Self {
            session_id: session_id.to_owned(),
            environment_id: environment_id.to_owned(),
            operation,
        })
    }

    /// The session.
    #[must_use]
    pub fn session_id(&self) -> &str {
        &self.session_id
    }

    /// The environment.
    #[must_use]
    pub fn environment_id(&self) -> &str {
        &self.environment_id
    }

    /// The operation.
    #[must_use]
    pub const fn operation(&self) -> &WorkspaceOperation {
        &self.operation
    }

    #[allow(
        clippy::too_many_lines,
        reason = "one arm per route, read top to bottom"
    )]
    pub(super) fn route(&self) -> Result<Route, WorkspaceError> {
        let resources = format!("/v1/sessions/{}/resources", self.session_id);
        let environment = format!("{resources}/environments/{}", self.environment_id);
        let segments = |path: &WorkspacePath| path.segments().map(str::to_owned).collect();
        let route = |path: String, segments: Vec<String>, query| Route {
            method: "GET",
            body: None,
            path,
            segments,
            query,
            headers: vec![],
        };
        let mut resolved = match &self.operation {
            WorkspaceOperation::ListEnvironments => {
                route(format!("{resources}/environments"), vec![], vec![])
            }
            WorkspaceOperation::GetEnvironment => route(environment, vec![], vec![]),
            WorkspaceOperation::ListDirectory(query) => {
                let mut pairs = vec![("limit", query.limit.to_string()), ("order", "asc".into())];
                if let Some(after) = &query.after {
                    pairs.push(("after", after.clone()));
                }
                route(
                    format!("{environment}/filesystem"),
                    segments(&query.path),
                    pairs,
                )
            }
            WorkspaceOperation::ReadFile(path) => {
                route(format!("{environment}/filesystem"), segments(path), vec![])
            }
            WorkspaceOperation::ReadChatImage { path, scope } => {
                let mut query = vec![("scope", scope.name().to_owned())];
                if *scope == ChatImageScope::Family {
                    query.push(("base", "host".to_owned()));
                }
                route(format!("{environment}/filesystem"), segments(path), query)
            }
            WorkspaceOperation::DownloadFile(query) => Route {
                headers: query
                    .range
                    .map(|range| HttpHeader::new("Range", range.header_value()))
                    .into_iter()
                    .collect(),
                ..route(
                    format!("{environment}/filesystem"),
                    segments(&query.path),
                    vec![("download", "true".into())],
                )
            },
            WorkspaceOperation::WriteFile(write) => Route {
                method: "PUT",
                body: Some(json!({"content": write.content, "encoding": "utf-8"})),
                ..route(
                    format!("{environment}/filesystem"),
                    segments(&write.path),
                    vec![],
                )
            },
            WorkspaceOperation::SearchPaths(query) => {
                let mut pairs = vec![
                    ("q", query.query.clone()),
                    ("limit", query.limit.to_string()),
                ];
                let include = joined_globs(&query.include)?;
                let exclude = joined_globs(&query.exclude)?;
                if !include.is_empty() {
                    pairs.push(("include", include));
                }
                if !exclude.is_empty() {
                    pairs.push(("exclude", exclude));
                }
                route(
                    format!("{environment}/search"),
                    segments(&query.under),
                    pairs,
                )
            }
            WorkspaceOperation::SearchContent(query) => route(
                format!("{environment}/content-search"),
                vec![],
                vec![
                    ("q", query.query.clone()),
                    ("case_sensitive", query.case_sensitive.to_string()),
                    ("regex", query.regex.to_string()),
                    ("include", joined_globs(&query.include)?),
                    ("exclude", joined_globs(&query.exclude)?),
                    ("limit", query.limit.to_string()),
                ],
            ),
            WorkspaceOperation::ListChanges => {
                route(format!("{environment}/changes"), vec![], vec![])
            }
            WorkspaceOperation::FileDiff(path) => {
                route(format!("{environment}/diff"), segments(path), vec![])
            }
            WorkspaceOperation::ListSessionFiles(query) => {
                let mut pairs = vec![("limit", query.limit.to_string()), ("order", "desc".into())];
                if let Some(after) = &query.after {
                    pairs.push(("after", after.clone()));
                }
                route(format!("{resources}/files"), vec![], pairs)
            }
        };
        let browse_path = match &self.operation {
            WorkspaceOperation::ListDirectory(DirectoryQuery { path, .. })
            | WorkspaceOperation::ReadFile(path)
            | WorkspaceOperation::DownloadFile(FileDownloadQuery { path, .. })
            | WorkspaceOperation::WriteFile(FileWrite { path, .. })
            | WorkspaceOperation::SearchPaths(PathSearchQuery { under: path, .. }) => Some(path),
            _ => None,
        };
        if browse_path.is_some_and(WorkspacePath::is_host) {
            resolved.query.push(("base", "host".into()));
        }
        Ok(resolved)
    }

    /// The request on `connection`, which must be connected.
    /// # Errors
    /// [`SessionError::NotConnected`] (wrapped) before connecting, then the endpoint's URL and bearer errors.
    pub fn build(&self, connection: &HostedConnection) -> Result<HttpRequest, WorkspaceError> {
        self.build_with(|method, path, pairs| {
            connection
                .request(method, path, pairs, "application/json")
                .map_err(SessionError::from)
        })
    }

    /// The request on `endpoint` with `bearer`, for hosts that manage the connection themselves.
    /// # Errors
    /// The endpoint's URL and bearer errors.
    pub fn build_for_endpoint(
        &self,
        endpoint: &ServerEndpoint,
        bearer: Option<&SecretString>,
    ) -> Result<HttpRequest, WorkspaceError> {
        self.build_with(|method, path, pairs| {
            endpoint
                .request_with(method, path, pairs, "application/json", bearer)
                .map_err(SessionError::from)
        })
    }

    fn build_with(
        &self,
        make: impl FnOnce(&str, &str, &[(&str, &str)]) -> Result<HttpRequest, SessionError>,
    ) -> Result<HttpRequest, WorkspaceError> {
        let route = self.route()?;
        let pairs: Vec<(&str, &str)> = route
            .query
            .iter()
            .map(|(name, value)| (*name, value.as_str()))
            .collect();
        let request = make(route.method, &route.path, &pairs)?;
        with_body(
            with_segments(route.with_headers(request), &route.segments)?,
            route.body.as_ref(),
        )
    }

    const fn not_found_meaning(&self) -> NotFoundMeaning {
        match self.operation {
            WorkspaceOperation::ListDirectory(_)
            | WorkspaceOperation::ReadFile(_)
            | WorkspaceOperation::ReadChatImage { .. }
            | WorkspaceOperation::WriteFile(_)
            | WorkspaceOperation::DownloadFile(_)
            | WorkspaceOperation::SearchPaths(_) => NotFoundMeaning::Path,
            WorkspaceOperation::GetEnvironment => NotFoundMeaning::Environment,
            WorkspaceOperation::FileDiff(_) => NotFoundMeaning::Diff,
            WorkspaceOperation::SearchContent(_) => NotFoundMeaning::ContentSearch,
            _ => NotFoundMeaning::Session,
        }
    }

    fn subject(&self) -> String {
        match &self.operation {
            WorkspaceOperation::ListDirectory(DirectoryQuery { path, .. })
            | WorkspaceOperation::ReadFile(path)
            | WorkspaceOperation::ReadChatImage { path, .. }
            | WorkspaceOperation::WriteFile(FileWrite { path, .. })
            | WorkspaceOperation::FileDiff(path)
            | WorkspaceOperation::DownloadFile(FileDownloadQuery { path, .. })
            | WorkspaceOperation::SearchPaths(PathSearchQuery { under: path, .. }) => {
                path.to_string()
            }
            _ => String::new(),
        }
    }

    /// Decodes `response` to this request.
    /// # Errors
    /// See [`WorkspaceError`].
    pub fn decode(&self, response: &HttpResponse) -> Result<WorkspaceResponse, WorkspaceError> {
        // A download's body is the file, not JSON.
        if let WorkspaceOperation::DownloadFile(query) = &self.operation {
            return file_download(response, &query.path).map(WorkspaceResponse::Download);
        }
        if let WorkspaceOperation::ReadChatImage { scope, .. } = self.operation
            && (200..300).contains(&response.status)
            && response.header("X-Omnigent-File-Scope") != Some(scope.name())
        {
            return Err(WorkspaceError::Unavailable {
                message: "The server could not confirm the image read scope.".to_owned(),
            });
        }
        let subject = self.subject();
        let context = self.context();
        let value = check(response, self.not_found_meaning(), &subject, context)?;
        Ok(match &self.operation {
            WorkspaceOperation::ListEnvironments => {
                WorkspaceResponse::Environments(environments(&value)?)
            }
            WorkspaceOperation::GetEnvironment => {
                WorkspaceResponse::Environment(single_environment(&value)?)
            }
            WorkspaceOperation::ListDirectory(query) => WorkspaceResponse::Directory(
                directory_page(&value, &query.path, query.after.as_deref())?,
            ),
            WorkspaceOperation::ReadChatImage { path, .. } => {
                WorkspaceResponse::File(super::chat_image::content(&value, path)?)
            }
            WorkspaceOperation::ReadFile(path) => {
                WorkspaceResponse::File(file_content(&value, path)?)
            }
            WorkspaceOperation::WriteFile(write) => {
                WorkspaceResponse::Written(file_written(&value, &write.path)?)
            }
            WorkspaceOperation::SearchPaths(query) => {
                WorkspaceResponse::PathSearch(path_search(&value, &query.under)?)
            }
            WorkspaceOperation::SearchContent(_) => {
                WorkspaceResponse::ContentSearch(content_search(&value)?)
            }
            WorkspaceOperation::ListChanges => WorkspaceResponse::Changes(changes(&value)?),
            WorkspaceOperation::FileDiff(path) => {
                WorkspaceResponse::FileDiff(file_diff(&value, path)?)
            }
            WorkspaceOperation::ListSessionFiles(query) => {
                WorkspaceResponse::SessionFiles(session_files(&value, query.after.as_deref())?)
            }
            WorkspaceOperation::DownloadFile(_) => {
                return Err(WorkspaceError::malformed(
                    context,
                    "a download decoded as JSON",
                ));
            }
        })
    }

    const fn context(&self) -> &'static str {
        match self.operation {
            WorkspaceOperation::ListEnvironments => "the environment list",
            WorkspaceOperation::GetEnvironment => "the environment",
            WorkspaceOperation::ListDirectory(_) => "the directory listing",
            WorkspaceOperation::ReadFile(_) | WorkspaceOperation::ReadChatImage { .. } => {
                "the file"
            }
            WorkspaceOperation::WriteFile(_) => "the file save",
            WorkspaceOperation::SearchPaths(_) => "the file search",
            WorkspaceOperation::SearchContent(_) => "the content search",
            WorkspaceOperation::ListChanges => "the changed files",
            WorkspaceOperation::FileDiff(_) => "the file diff",
            WorkspaceOperation::ListSessionFiles(_) => "the session files",
            WorkspaceOperation::DownloadFile(_) => "the file download",
        }
    }
}

pub(super) fn with_body(
    mut request: HttpRequest,
    body: Option<&Value>,
) -> Result<HttpRequest, WorkspaceError> {
    let Some(body) = body else {
        return Ok(request);
    };
    request
        .headers
        .push(HttpHeader::new("Content-Type", "application/json"));
    request.body = Some(
        serde_json::to_vec(body).map_err(|error| WorkspaceError::malformed("request", error))?,
    );
    Ok(request)
}

pub(super) fn with_segments(
    mut request: HttpRequest,
    segments: &[String],
) -> Result<HttpRequest, WorkspaceError> {
    if segments.is_empty() {
        return Ok(request);
    }
    let mut url = Url::parse(&request.url)
        .map_err(|error| WorkspaceError::malformed("request URL", error))?;
    url.path_segments_mut()
        .map_err(|()| WorkspaceError::malformed("request URL", "cannot carry a path"))?
        .extend(segments);
    request.url = url.into();
    Ok(request)
}
