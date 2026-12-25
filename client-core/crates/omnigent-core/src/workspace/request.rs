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
use crate::macros::{build, choose, lut, methods, pub_consts, pub_enums, pub_structs};

pub_consts! {
    pub const DEFAULT_ENVIRONMENT_ID: &str = "default" => "The environment every session's primary workspace uses.";
    pub const MAX_DIRECTORY_LIMIT: u32 = 1000 => "The largest directory page the server returns.";
}

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct DirectoryQuery { pub path: WorkspacePath, pub limit: u32, pub after: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct SessionFilesQuery { pub limit: u32, pub after: Option<String> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct FileWrite { pub path: WorkspacePath, pub content: String }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct FileDownloadQuery { pub path: WorkspacePath, pub range: Option<ByteRange> }
    /// A validated workspace request.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct WorkspaceRequest { session_id: String, environment_id: String, operation: WorkspaceOperation }
    #[derive(Debug, Clone, PartialEq, Eq)] pub(super) struct Route {
        pub(super) method: &'static str, pub(super) body: Option<Value>, pub(super) path: String,
        pub(super) segments: Vec<String>, pub(super) query: Vec<(&'static str, String)>, pub(super) headers: Vec<HttpHeader>,
    }
}

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum ChatImageScope { Workspace, Family }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum WorkspaceOperation {
        ListEnvironments, GetEnvironment, ListDirectory(DirectoryQuery), ReadFile(WorkspacePath),
        ReadChatImage { path: WorkspacePath, scope: ChatImageScope },
        WriteFile(FileWrite), SearchPaths(PathSearchQuery), SearchContent(ContentSearchQuery),
        ListChanges, FileDiff(WorkspacePath), DownloadFile(FileDownloadQuery), ListSessionFiles(SessionFilesQuery),
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum WorkspaceResponse {
        Environments(Vec<WorkspaceEnvironment>), Environment(WorkspaceEnvironment),
        Directory(DirectoryPage), File(FileContent), Written(FileWritten),
        PathSearch(PathSearchResult), ContentSearch(ContentSearchResult), Changes(ChangesList),
        FileDiff(FileDiffContent), SessionFiles(SessionFilesPage), Download(FileDownload),
    }
}

impl DirectoryQuery {
    methods! { #[must_use] pub const fn first_page(path: WorkspacePath) -> Self => "The first page of `path`, as large as the server allows." { Self { path, limit: MAX_DIRECTORY_LIMIT, after: None } } }
}
impl ChatImageScope {
    methods! { const fn name(self) -> &'static str { lut! { self; Self::Workspace => "workspace"; Self::Family => "family"; } } }
}
impl Route {
    methods! { pub(super) fn with_headers(&self, mut request: HttpRequest) -> HttpRequest { request.headers.extend(self.headers.iter().cloned()); request } }
}

impl WorkspaceRequest {
    methods! {
        pub fn new(session_id: &str, environment_id: &str, operation: WorkspaceOperation) -> Result<Self, WorkspaceError> => "Validates the ids and the operation's inputs.\n# Errors\n[`WorkspaceError::InvalidIdentifier`], [`WorkspaceError::InvalidPath`], or [`WorkspaceError::InvalidQuery`]." {
            identifier(session_id)?;
            identifier(environment_id)?;
            match &operation {
                WorkspaceOperation::FileDiff(p) | WorkspaceOperation::ReadChatImage { path: p, .. } if p.is_host() => return Err(super::path::PathError::Absolute.into()),
                WorkspaceOperation::ListDirectory(DirectoryQuery { limit, after, .. }) | WorkspaceOperation::ListSessionFiles(SessionFilesQuery { limit, after }) => { page_limit(*limit)?; cursor(after.as_deref())?; }
                WorkspaceOperation::ReadFile(p) | WorkspaceOperation::ReadChatImage { path: p, .. } | WorkspaceOperation::FileDiff(p) | WorkspaceOperation::WriteFile(FileWrite { path: p, .. }) | WorkspaceOperation::DownloadFile(FileDownloadQuery { path: p, .. }) if p.is_root() => return Err(super::path::PathError::Root.into()),
                WorkspaceOperation::DownloadFile(FileDownloadQuery { range: Some(r), .. }) if r.length == 0 || r.offset.checked_add(r.length).is_none() => return Err(WorkspaceError::InvalidQuery { reason: "Request at least one byte, within the file.".to_owned() }),
                WorkspaceOperation::ReadChatImage { scope: ChatImageScope::Family, .. } if environment_id != DEFAULT_ENVIRONMENT_ID => return Err(WorkspaceError::InvalidQuery { reason: "Family image previews require the primary environment.".to_owned() }),
                WorkspaceOperation::SearchPaths(q) => q.validate()?,
                WorkspaceOperation::SearchContent(q) => q.validate()?,
                _ => {}
            }
            Ok(Self { session_id: session_id.to_owned(), environment_id: environment_id.to_owned(), operation })
        }
        #[must_use] pub fn session_id(&self) -> &str => "The session." { &self.session_id }
        #[must_use] pub fn environment_id(&self) -> &str => "The environment." { &self.environment_id }
        #[must_use] pub const fn operation(&self) -> &WorkspaceOperation => "The operation." { &self.operation }
        pub(super) fn route(&self) -> Result<Route, WorkspaceError> {
            use WorkspaceOperation as Op;
            let resources = format!("/v1/sessions/{}/resources", self.session_id);
            let env = format!("{resources}/environments/{}", self.environment_id);
            let segs = |p: &WorkspacePath| p.segments().map(str::to_owned).collect();
            let route = |path: String, segments: Vec<String>, query| build! { Route { method: "GET", body: None, path, segments, query, headers: vec![] } };
            let mut resolved = match &self.operation {
                Op::ListEnvironments => route(format!("{resources}/environments"), vec![], vec![]),
                Op::GetEnvironment => route(env, vec![], vec![]),
                Op::ListDirectory(q) => {
                    let mut pairs = vec![("limit", q.limit.to_string()), ("order", "asc".into())];
                    if let Some(a) = &q.after { pairs.push(("after", a.clone())); }
                    route(format!("{env}/filesystem"), segs(&q.path), pairs)
                }
                Op::ReadFile(p) => route(format!("{env}/filesystem"), segs(p), vec![]),
                Op::ReadChatImage { path, scope } => {
                    let mut query = vec![("scope", scope.name().to_owned())];
                    if *scope == ChatImageScope::Family { query.push(("base", "host".to_owned())); }
                    route(format!("{env}/filesystem"), segs(path), query)
                }
                Op::DownloadFile(q) => build! { Route { headers: q.range.map(|r| HttpHeader::new("Range", r.header_value())).into_iter().collect(), ..route(format!("{env}/filesystem"), segs(&q.path), vec![("download", "true".into())]) } },
                Op::WriteFile(w) => build! { Route { method: "PUT", body: Some(json!({"content": w.content, "encoding": "utf-8"})), ..route(format!("{env}/filesystem"), segs(&w.path), vec![]) } },
                Op::SearchPaths(q) => {
                    let mut pairs = vec![("q", q.query.clone()), ("limit", q.limit.to_string())];
                    let (inc, exc) = (joined_globs(&q.include)?, joined_globs(&q.exclude)?);
                    if !inc.is_empty() { pairs.push(("include", inc)); }
                    if !exc.is_empty() { pairs.push(("exclude", exc)); }
                    route(format!("{env}/search"), segs(&q.under), pairs)
                }
                Op::SearchContent(q) => route(format!("{env}/content-search"), vec![], vec![("q", q.query.clone()), ("case_sensitive", q.case_sensitive.to_string()), ("regex", q.regex.to_string()), ("include", joined_globs(&q.include)?), ("exclude", joined_globs(&q.exclude)?), ("limit", q.limit.to_string())]),
                Op::ListChanges => route(format!("{env}/changes"), vec![], vec![]),
                Op::FileDiff(p) => route(format!("{env}/diff"), segs(p), vec![]),
                Op::ListSessionFiles(q) => {
                    let mut pairs = vec![("limit", q.limit.to_string()), ("order", "desc".into())];
                    if let Some(a) = &q.after { pairs.push(("after", a.clone())); }
                    route(format!("{resources}/files"), vec![], pairs)
                }
            };
            let browse = match &self.operation {
                Op::ListDirectory(DirectoryQuery { path, .. }) | Op::ReadFile(path) | Op::DownloadFile(FileDownloadQuery { path, .. }) | Op::WriteFile(FileWrite { path, .. }) | Op::SearchPaths(PathSearchQuery { under: path, .. }) => Some(path),
                _ => None,
            };
            if browse.is_some_and(WorkspacePath::is_host) { resolved.query.push(("base", "host".into())); }
            Ok(resolved)
        }
        pub fn build(&self, connection: &HostedConnection) -> Result<HttpRequest, WorkspaceError> => "The request on `connection`, which must be connected.\n# Errors\n[`SessionError::NotConnected`] (wrapped) before connecting, then the endpoint's URL and bearer errors." {
            self.build_with(|m, p, q| connection.request(m, p, q, "application/json").map_err(SessionError::from))
        }
        pub fn build_for_endpoint(&self, endpoint: &ServerEndpoint, bearer: Option<&SecretString>) -> Result<HttpRequest, WorkspaceError> => "The request on `endpoint` with `bearer`, for hosts that manage the connection themselves.\n# Errors\nThe endpoint's URL and bearer errors." {
            self.build_with(|m, p, q| endpoint.request_with(m, p, q, "application/json", bearer).map_err(SessionError::from))
        }
        fn build_with(&self, make: impl FnOnce(&str, &str, &[(&str, &str)]) -> Result<HttpRequest, SessionError>) -> Result<HttpRequest, WorkspaceError> {
            let route = self.route()?;
            let pairs: Vec<(&str, &str)> = route.query.iter().map(|(n, v)| (*n, v.as_str())).collect();
            with_body(with_segments(route.with_headers(make(route.method, &route.path, &pairs)?), &route.segments)?, route.body.as_ref())
        }
        const fn not_found_meaning(&self) -> NotFoundMeaning {
            use WorkspaceOperation as Op;
            lut! { self.operation;
                Op::ListDirectory(_) | Op::ReadFile(_) | Op::ReadChatImage { .. } | Op::WriteFile(_) | Op::DownloadFile(_) | Op::SearchPaths(_) => NotFoundMeaning::Path;
                Op::GetEnvironment => NotFoundMeaning::Environment;
                Op::FileDiff(_) => NotFoundMeaning::Diff;
                Op::SearchContent(_) => NotFoundMeaning::ContentSearch;
                _ => NotFoundMeaning::Session;
            }
        }
        fn subject(&self) -> String {
            use WorkspaceOperation as Op;
            match &self.operation {
                Op::ListDirectory(DirectoryQuery { path, .. }) | Op::ReadFile(path) | Op::ReadChatImage { path, .. } | Op::WriteFile(FileWrite { path, .. }) | Op::FileDiff(path) | Op::DownloadFile(FileDownloadQuery { path, .. }) | Op::SearchPaths(PathSearchQuery { under: path, .. }) => path.to_string(),
                _ => String::new(),
            }
        }
        pub fn decode(&self, response: &HttpResponse) -> Result<WorkspaceResponse, WorkspaceError> => "Decodes `response` to this request.\n# Errors\nSee [`WorkspaceError`]." {
            use {WorkspaceOperation as Op, WorkspaceResponse as Res};
            if let Op::DownloadFile(query) = &self.operation { return file_download(response, &query.path).map(Res::Download); }
            if let Op::ReadChatImage { scope, .. } = self.operation && (200..300).contains(&response.status) && response.header("X-Omnigent-File-Scope") != Some(scope.name()) {
                return Err(WorkspaceError::Unavailable { message: "The server could not confirm the image read scope.".to_owned() });
            }
            let (subject, context) = (self.subject(), self.context());
            let v = check(response, self.not_found_meaning(), &subject, context)?;
            Ok(match &self.operation {
                Op::ListEnvironments => Res::Environments(environments(&v)?),
                Op::GetEnvironment => Res::Environment(single_environment(&v)?),
                Op::ListDirectory(q) => Res::Directory(directory_page(&v, &q.path, q.after.as_deref())?),
                Op::ReadChatImage { path, .. } => Res::File(super::chat_image::content(&v, path)?),
                Op::ReadFile(path) => Res::File(file_content(&v, path)?),
                Op::WriteFile(w) => Res::Written(file_written(&v, &w.path)?),
                Op::SearchPaths(q) => Res::PathSearch(path_search(&v, &q.under)?),
                Op::SearchContent(_) => Res::ContentSearch(content_search(&v)?),
                Op::ListChanges => Res::Changes(changes(&v)?),
                Op::FileDiff(path) => Res::FileDiff(file_diff(&v, path)?),
                Op::ListSessionFiles(q) => Res::SessionFiles(session_files(&v, q.after.as_deref())?),
                Op::DownloadFile(_) => return Err(WorkspaceError::malformed(context, "a download decoded as JSON")),
            })
        }
        const fn context(&self) -> &'static str {
            use WorkspaceOperation as Op;
            lut! { self.operation;
                Op::ListEnvironments => "the environment list"; Op::GetEnvironment => "the environment";
                Op::ListDirectory(_) => "the directory listing"; Op::ReadFile(_) | Op::ReadChatImage { .. } => "the file";
                Op::WriteFile(_) => "the file save"; Op::SearchPaths(_) => "the file search";
                Op::SearchContent(_) => "the content search"; Op::ListChanges => "the changed files";
                Op::FileDiff(_) => "the file diff"; Op::ListSessionFiles(_) => "the session files";
                Op::DownloadFile(_) => "the file download";
            }
        }
    }
}

methods! {
    fn identifier(value: &str) -> Result<(), WorkspaceError> { choose! { is_identifier(value) => Ok(()); Err(WorkspaceError::InvalidIdentifier { value: value.to_owned() }) } }
    fn page_limit(limit: u32) -> Result<(), WorkspaceError> { choose! { (1..=MAX_DIRECTORY_LIMIT).contains(&limit) => Ok(()); Err(WorkspaceError::InvalidQuery { reason: "Request between 1 and 1,000 entries per page.".to_owned() }) } }
    fn cursor(after: Option<&str>) -> Result<(), WorkspaceError> { choose! { after.is_some_and(str::is_empty) => Err(WorkspaceError::InvalidQuery { reason: "The page cursor is empty.".to_owned() }); Ok(()) } }
    pub(super) fn with_body(mut request: HttpRequest, body: Option<&Value>) -> Result<HttpRequest, WorkspaceError> {
        let Some(body) = body else { return Ok(request); };
        request.headers.push(HttpHeader::new("Content-Type", "application/json"));
        request.body = Some(serde_json::to_vec(body).map_err(|e| WorkspaceError::malformed("request", e))?);
        Ok(request)
    }
    pub(super) fn with_segments(mut request: HttpRequest, segments: &[String]) -> Result<HttpRequest, WorkspaceError> {
        if segments.is_empty() { return Ok(request); }
        let mut url = Url::parse(&request.url).map_err(|e| WorkspaceError::malformed("request URL", e))?;
        url.path_segments_mut().map_err(|()| WorkspaceError::malformed("request URL", "cannot carry a path"))?.extend(segments);
        request.url = url.into();
        Ok(request)
    }
}
