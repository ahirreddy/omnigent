//! Execution logs: raw JSON session items (`GET /v1/sessions/{id}/items?order=asc`).

use serde_json::Value;

use super::json::Obj;
use super::requests::{cursor_query, session_path};

const PAGE_SIZE: u32 = 50;

client_records! {
    uniffi("RawSessionItem") pub struct RawItem { id: Option<String>, compact: String, pretty: String }
    uniffi("RawSessionItemsPage") pub struct RawItemsPage { items: Vec<RawItem>, next: Option<String> }
}

fns! {
    fn raw_items_page(value: &Value) -> Result<RawItemsPage, String> => {
        let obj = Obj::of(value, "items")?;
        let items = obj.req_arr("data")?.iter().map(|item| RawItem {
            id: item.get("id").and_then(Value::as_str).filter(|id| !id.is_empty()).map(str::to_owned),
            compact: item.to_string(),
            pretty: serde_json::to_string_pretty(item).unwrap_or_else(|_| item.to_string()),
        }).collect();
        Ok(RawItemsPage { items, next: obj.next_last_id()? })
    };
}

client_methods! {
    pub async fn raw_session_items(&self, session_id: &str, after: Option<&str>) -> RawItemsPage => {
        let path = session_path(session_id, "/items")?;
        let mut query = cursor_query(PAGE_SIZE, after);
        query.push(("order", "asc".into()));
        self.get_decoded(&path, &query, raw_items_page).await
    };
}

#[cfg(test)]
#[path = "execution_logs_tests.rs"]
mod tests;
