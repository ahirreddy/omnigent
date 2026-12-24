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
    /// The viewer's pinned gadgets, already filtered by server access.
    Pinned,
    /// Gadgets linked to this session for the viewer.
    Session(&'a str),
}

/// A gadget this viewer may open.
#[derive(Debug, PartialEq, Eq)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
pub struct GadgetEntry {
    /// The ID used to open its server-hosted page.
    pub id: String,
    /// Its displayed name.
    pub name: String,
    /// The viewer can update its data; the pin list omits this permission.
    pub write_data: Option<bool>,
    /// Describes who shared this gadget with the viewer.
    #[cfg_attr(feature = "uniffi", uniffi(default = None))]
    pub shared_subtitle: Option<String>,
}

/// One cursor page of the directory.
#[derive(Debug)]
#[cfg_attr(feature = "uniffi", derive(uniffi::Record))]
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
struct ShelfPage {
    pinned: Vec<ShelfEntry>,
    next_cursor: Option<String>,
}

#[derive(Deserialize)]
struct ShelfEntry {
    id: String,
    name: String,
}

#[derive(Deserialize)]
struct WireEntry {
    id: String,
    name: String,
    permissions: Permissions,
    owner_email: Option<String>,
    shared_via: Option<String>,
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
            GadgetDirectory::Pinned => ("/v1/gadgets/shelf".to_owned(), 50),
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
        let response = response?;
        let malformed = |error: serde_json::Error| SessionError::MalformedResponse {
            detail: format!("{path}: {error}"),
        };
        let (entries, next_cursor) = if matches!(directory, GadgetDirectory::Pinned) {
            let page: ShelfPage = serde_json::from_value(response).map_err(malformed)?;
            (
                page.pinned
                    .into_iter()
                    .map(|row| GadgetEntry {
                        id: row.id,
                        name: row.name,
                        write_data: None,
                        shared_subtitle: None,
                    })
                    .collect::<Vec<_>>(),
                page.next_cursor,
            )
        } else {
            let page: WirePage = serde_json::from_value(response).map_err(malformed)?;
            (
                page.items
                    .into_iter()
                    .filter(|row| row.permissions.read)
                    .map(|row| GadgetEntry {
                        id: row.id,
                        name: row.name,
                        write_data: Some(row.permissions.write_data),
                        shared_subtitle: matches!(directory, GadgetDirectory::Shared).then(|| {
                            let owner = row.owner_email.as_deref().unwrap_or("someone");
                            if row.shared_via.as_deref() == Some("group") {
                                format!("Shared by {owner} with a group you’re in")
                            } else {
                                format!("Shared by {owner}")
                            }
                        }),
                    })
                    .collect(),
                page.next_cursor,
            )
        };
        for entry in &entries {
            validate_identifier(&entry.id)?;
        }
        Ok(GadgetDirectoryPage {
            entries,
            next_cursor,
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
        let page_json = r#"{"items":[{"id":"readable","name":"Tasks","permissions":{"read":true,"write_data":false}},{"id":"private","name":"Private","permissions":{"read":false,"write_data":true}}],"next_cursor":"more"}"#;
        for (scope, path, limit) in [
            (GadgetDirectory::Owned, "/v1/gadgets", "100"),
            (GadgetDirectory::Shared, "/v1/gadgets/shared", "100"),
            (
                GadgetDirectory::Session("sample"),
                "/v1/gadgets/sessions/sample",
                "20",
            ),
        ] {
            core.transport().ok(path, page_json);
            let page = block_on(core.gadget_directory(scope, Some("next page"))).unwrap();
            assert_eq!(page.next_cursor.as_deref(), Some("more"));
            let sub = matches!(scope, GadgetDirectory::Shared).then(|| "Shared by someone".into());
            let want = GadgetEntry {
                id: "readable".into(),
                name: "Tasks".into(),
                write_data: Some(false),
                shared_subtitle: sub,
            };
            assert_eq!(page.entries, [want]);
            let reqs = core.transport().requests.borrow();
            let req = reqs.last().unwrap();
            assert_eq!(path_of(req), path);
            assert_eq!(query_value(req, "cursor").as_deref(), Some("next page"));
            assert_eq!(query_value(req, "limit").as_deref(), Some(limit));
        }
        let shelf_json = r#"{"pinned":[{"id":"keep","name":"Pinned"}],"next_cursor":null}"#;
        core.transport().ok("/v1/gadgets/shelf", shelf_json);
        let shelf = block_on(core.gadget_directory(GadgetDirectory::Pinned, None)).unwrap();
        assert_eq!(
            (shelf.entries[0].id.as_str(), shelf.entries[0].write_data),
            ("keep", None)
        );
        assert!(
            block_on(core.gadget_directory(GadgetDirectory::Session("../sample"), None)).is_err()
        );
    }
}
