//! The authenticated gadget directories.

use serde::Deserialize;

use super::requests::{malformed, resource_path, validate_identifier};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

/// Which of the viewer's gadget directories to read.
#[derive(Debug, Clone, Copy)]
pub enum GadgetDirectory<'a> {
    Owned,
    Shared,
    Pinned,
    Session(&'a str),
}

pub_structs! {
    #[derive(Debug, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct GadgetEntry => "A gadget this viewer may open." {
        pub id: String, pub name: String, pub write_data: Option<bool>,
        #[cfg_attr(feature = "uniffi", uniffi(default = None))] pub shared_subtitle: Option<String>,
    }
    #[derive(Debug)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct GadgetDirectoryPage => "One cursor page of the gadget directory." {
        pub entries: Vec<GadgetEntry>, pub next_cursor: Option<String>,
    }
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
    /// Reads a page as the connected viewer.
    pub async fn gadget_directory(
        &self,
        directory: GadgetDirectory<'_>,
        after: Option<&str>,
    ) -> Result<GadgetDirectoryPage, SessionError> {
        let (path, limit) = match directory {
            GadgetDirectory::Owned => ("/v1/gadgets".to_owned(), 100),
            GadgetDirectory::Pinned => ("/v1/gadgets/shelf".to_owned(), 50),
            GadgetDirectory::Shared => ("/v1/gadgets/shared".to_owned(), 100),
            GadgetDirectory::Session(id) => (resource_path("/v1/gadgets/sessions", id, "")?, 20),
        };
        let mut query = vec![("limit", limit.to_string())];
        if let Some(after) = after {
            query.push(("cursor", after.to_owned()));
        }
        let response = dispatch!(self, self.get_json(&path, &query).await)?;
        let bad = |error: serde_json::Error| malformed(&path)(error.to_string());
        let (entries, next_cursor) = if matches!(directory, GadgetDirectory::Pinned) {
            let page: ShelfPage = serde_json::from_value(response).map_err(bad)?;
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
            let page: WirePage = serde_json::from_value(response).map_err(bad)?;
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
    use crate::client::test_support::prelude::*;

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
            let page = run(core.gadget_directory(scope, Some("next page"))).unwrap();
            let reqs = core.transport().requests.borrow();
            let req = reqs.last().unwrap();
            let want = GadgetEntry {
                id: "readable".into(),
                name: "Tasks".into(),
                write_data: Some(false),
                shared_subtitle: matches!(scope, GadgetDirectory::Shared)
                    .then(|| "Shared by someone".into()),
            };
            eqs! {
                (page.next_cursor.as_deref(), page.entries) => (Some("more"), vec![want]);
                (path_of(req).as_str(), query_value(req, "cursor").as_deref(), query_value(req, "limit").as_deref()) => (path, Some("next page"), Some(limit));
            }
        }
        core.transport().ok(
            "/v1/gadgets/shelf",
            r#"{"pinned":[{"id":"keep","name":"Pinned"}],"next_cursor":null}"#,
        );
        let shelf = run(core.gadget_directory(GadgetDirectory::Pinned, None)).unwrap();
        assert_eq!(
            (shelf.entries[0].id.as_str(), shelf.entries[0].write_data),
            ("keep", None)
        );
        assert!(run(core.gadget_directory(GadgetDirectory::Session("../sample"), None)).is_err());
    }
}
