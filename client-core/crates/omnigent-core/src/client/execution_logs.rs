//! Execution logs: a session's items as raw JSON, oldest first, as the web's `ExecutionLogsPanel` lists them (`GET /v1/sessions/{id}/items?order=asc`).

use serde_json::Value;

use super::json::Obj;
use super::requests::{cursor_query, session_path};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;
use crate::macros::pub_structs;

const PAGE_SIZE: u32 = 50;

pub_structs! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "RawSessionItem"))] pub struct RawItem => "One raw session item." {
        pub id: Option<String>, pub compact: String, pub pretty: String,
    }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] #[cfg_attr(feature = "uniffi", uniffi(name = "RawSessionItemsPage"))] pub struct RawItemsPage => "Page of raw session items." {
        pub items: Vec<RawItem>, pub next: Option<String>,
    }
}

impl<T: HttpTransport> ClientCore<T> {
    /// A page of `session_id`'s items as raw JSON, oldest first, starting after `after`.
    pub async fn raw_session_items(
        &self,
        session_id: &str,
        after: Option<&str>,
    ) -> Result<RawItemsPage, SessionError> {
        let path = session_path(session_id, "/items")?;
        let mut query = cursor_query(PAGE_SIZE, after);
        query.push(("order", "asc".to_owned()));
        self.get_decoded(&path, &query, raw_items_page).await
    }
}

fn raw_items_page(value: &Value) -> Result<RawItemsPage, String> {
    let obj = Obj::of(value, "items")?;
    let items = obj
        .req_arr("data")?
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
    Ok(RawItemsPage {
        items,
        next: obj.next_last_id()?,
    })
}

#[cfg(test)]
#[path = "execution_logs_tests.rs"]
mod tests;
