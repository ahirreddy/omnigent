use serde_json::{Map, Value};

use super::requests::{malformed, session_path};
use super::{ClientCore, SessionError};
use crate::http::HttpTransport;

const EXPORT_PAGE_LIMIT: u32 = 500;

pub(super) fn record(kind: &str, value: Value, path: &str) -> Result<String, SessionError> {
    let Value::Object(fields) = value else {
        return Err(SessionError::MalformedResponse {
            detail: format!("{path}: not an object"),
        });
    };
    let mut line = Map::new();
    line.insert("record_type".to_owned(), Value::from(kind));
    line.extend(fields);
    Ok(Value::Object(line).to_string())
}

impl<T: HttpTransport> ClientCore<T> {
    /// `session_id`'s metadata and full history as JSON Lines (`.jsonl`), as the web exports it.
    ///
    /// # Errors
    /// [`SessionError::InvalidIdentifier`] before any request; the read errors; [`SessionError::MalformedResponse`] for a page that is not the expected shape, and [`SessionError::InvalidPagination`] for a page that would repeat itself.
    pub async fn export_transcript(&self, session_id: &str) -> Result<String, SessionError> {
        dispatched!(self, {
            let path = session_path(session_id, "")?;
            let meta = self
                .get_json(
                    &path,
                    &[
                        ("include_items", "false".to_owned()),
                        ("include_liveness", "false".to_owned()),
                    ],
                )
                .await?;
            let mut lines = vec![record("session_meta", meta, &path)?];
            let items_path = format!("{path}/items");
            let query = [
                ("limit", EXPORT_PAGE_LIMIT.to_string()),
                ("order", "asc".to_owned()),
            ];
            let item_lines = self
                .collect_pages(&items_path, &query, usize::MAX, |page, _| {
                    let items = page
                        .get("data")
                        .and_then(Value::as_array)
                        .ok_or_else(|| malformed(&items_path)("`data` is not an array".into()))?;
                    let batch = items
                        .iter()
                        .map(|item| record("item", item.clone(), &items_path))
                        .collect::<Result<Vec<_>, _>>()?;
                    let has_more = page.get("has_more").and_then(Value::as_bool) == Some(true);
                    let next = has_more
                        .then(|| {
                            page.get("last_id")
                                .and_then(Value::as_str)
                                .map(str::to_owned)
                        })
                        .flatten();
                    Ok((batch, next))
                })
                .await?;
            lines.extend(item_lines);
            let mut text = lines.join("\n");
            text.push('\n');
            Ok(text)
        })
    }
}
