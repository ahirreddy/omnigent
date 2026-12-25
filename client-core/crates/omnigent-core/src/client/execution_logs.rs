//! Execution logs: a session's items as raw JSON, oldest first, as the web's `ExecutionLogsPanel` lists them (`GET /v1/sessions/{id}/items?order=asc`).

use serde_json::Value;

use super::json::{as_object, opt_bool, opt_str_non_empty, req_array};
use super::requests::validate_identifier;
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

const PAGE_SIZE: &str = "50";

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "RawSessionItem"))] pub struct RawItem => "One item as the server stores it." {
        pub id: Option<String> => "Its id, when it has one.",
        pub compact: String => "The item on one line.",
        pub pretty: String => "The item indented two spaces per level.",
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "RawSessionItemsPage"))] pub struct RawItemsPage => "A page of items." {
        pub items: Vec<RawItem> => "The items, oldest first.",
        pub next: Option<String> => "Where the next page starts; `None` on the last page.",
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// A page of `session_id`'s items as raw JSON, oldest first, starting after `after`.
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the read errors; [`SessionError::MalformedResponse`].
    pub async fn raw_session_items(
        &self,
        session_id: &str,
        after: Option<&str>,
    ) -> Result<RawItemsPage, SessionError> {
        validate_identifier(session_id)?;
        let path = format!("/v1/sessions/{session_id}/items");
        let mut query = vec![("limit", PAGE_SIZE.to_owned()), ("order", "asc".to_owned())];
        if let Some(after) = after {
            query.push(("after", after.to_owned()));
        }
        self.get_decoded(&path, &query, raw_items_page).await
    }
}

fn raw_items_page(value: &Value) -> Result<RawItemsPage, String> {
    let object = as_object(value, "items")?;
    let items = req_array(object, "data")?
        .iter()
        .map(|item| RawItem {
            id: item
                .get("id")
                .and_then(Value::as_str)
                .filter(|id| !id.is_empty())
                .map(str::to_owned),
            compact: item.to_string(),
            pretty: serde_json::to_string_pretty(item).unwrap_or_else(|_| item.to_string()),
        })
        .collect();
    // `has_more` says more exist; `last_id` is where they start.
    let next = if opt_bool(object, "has_more")? == Some(true) {
        opt_str_non_empty(object, "last_id")?
    } else {
        None
    };
    Ok(RawItemsPage { items, next })
}

#[cfg(test)]
#[path = "execution_logs_tests.rs"]
mod tests;
