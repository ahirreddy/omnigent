//! The authenticated gadget directories. The server-hosted viewer owns rendering and writes.

use serde::Deserialize;

use super::requests::validate_identifier;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;

/// Which of the viewer's gadget directories to read.
#[derive(Debug, Clone, Copy)]
pub enum GadgetDirectory<'a> {
    /// Gadgets created by this viewer.
    Owned,
    /// Gadgets shared with this viewer or their groups.
    Shared,
    /// Gadgets linked to this session for the viewer.
    Session(&'a str),
}

/// A gadget this viewer may open.
#[derive(Debug, PartialEq, Eq)]
pub struct GadgetEntry {
    /// The ID used to open its server-hosted page.
    pub id: String,
    /// Its displayed name.
    pub name: String,
    /// The viewer can update data on its published page.
    pub write_data: bool,
}

/// One cursor page of the directory.
#[derive(Debug)]
pub struct GadgetDirectoryPage {
    /// Readable entries, in server order.
    pub entries: Vec<GadgetEntry>,
    /// Continue after this page.
    pub next_cursor: Option<String>,
}

#[derive(Deserialize)]
struct WirePage {
    items: Vec<WireEntry>,
    next_cursor: Option<String>,
}

#[derive(Deserialize)]
struct WireEntry {
    id: String,
    name: String,
    permissions: Permissions,
}

#[derive(Deserialize)]
struct Permissions {
    read: bool,
    write_data: bool,
}

impl<T: HttpTransport> ClientCore<T> {
    /// Reads a page as the connected viewer. HTTP and shape errors propagate.
    ///
    /// # Errors
    /// Refuses invalid session IDs, malformed rows, and unsuccessful server responses.
    #[allow(
        clippy::future_not_send,
        reason = "the WASM transport need not be Send"
    )]
    pub async fn gadget_directory(
        &self,
        directory: GadgetDirectory<'_>,
        after: Option<&str>,
    ) -> Result<GadgetDirectoryPage, SessionError> {
        let (path, limit) = match directory {
            GadgetDirectory::Owned => ("/v1/gadgets".to_owned(), 100),
            GadgetDirectory::Shared => ("/v1/gadgets/shared".to_owned(), 100),
            GadgetDirectory::Session(id) => {
                validate_identifier(id)?;
                (format!("/v1/gadgets/sessions/{id}"), 20)
            }
        };
        let mut query = vec![("limit", limit.to_string())];
        if let Some(after) = after {
            query.push(("cursor", after.to_owned()));
        }
        let response = self.get_json(&path, &query).await;
        self.dispatch();
        let page: WirePage =
            serde_json::from_value(response?).map_err(|error| SessionError::MalformedResponse {
                detail: format!("{path}: {error}"),
            })?;
        let mut entries = Vec::new();
        for row in page.items.into_iter().filter(|row| row.permissions.read) {
            validate_identifier(&row.id)?;
            entries.push(GadgetEntry {
                id: row.id,
                name: row.name,
                write_data: row.permissions.write_data,
            });
        }
        Ok(GadgetDirectoryPage {
            entries,
            next_cursor: page.next_cursor,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::client::test_support::{RouteTransport, connected, path_of, query_value};
    use futures::executor::block_on;

    #[test]
    fn gadget_directory_uses_viewer_scoped_routes_and_requires_read_access() {
        let core = connected(RouteTransport::local());
        for (scope, path, limit) in [
            (GadgetDirectory::Owned, "/v1/gadgets", "100"),
            (GadgetDirectory::Shared, "/v1/gadgets/shared", "100"),
            (
                GadgetDirectory::Session("sample"),
                "/v1/gadgets/sessions/sample",
                "20",
            ),
        ] {
            core.transport().ok(path, r#"{"items":[{"id":"readable","name":"Tasks","permissions":{"read":true,"write_data":false}},{"id":"private","name":"Private","permissions":{"read":false,"write_data":true}}],"next_cursor":"more"}"#);
            let page = block_on(core.gadget_directory(scope, Some("next page"))).unwrap();
            assert_eq!(page.next_cursor.as_deref(), Some("more"));
            assert_eq!(
                page.entries,
                [GadgetEntry {
                    id: "readable".into(),
                    name: "Tasks".into(),
                    write_data: false
                }]
            );
            let requests = core.transport().requests.borrow();
            let request = requests.last().unwrap();
            assert_eq!(path_of(request), path);
            assert_eq!(query_value(request, "cursor").as_deref(), Some("next page"));
            assert_eq!(query_value(request, "limit").as_deref(), Some(limit));
        }
        assert!(
            block_on(core.gadget_directory(GadgetDirectory::Session("../sample"), None)).is_err()
        );
    }
}
