//! Cursor pages (`GET /v1/sessions`, `GET /v1/sessions/{id}/items`).

use serde::{Deserialize, Deserializer, Serialize};
use serde_json::Value;

use crate::error::{DecodeError, FromWire};
use crate::wire_enum::{pub_enums, pub_structs};

/// One page of a cursor-paginated list: `{object, data, first_id, last_id, has_more}`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Page<T> {
    /// Rows in server order.
    pub data: Vec<T>,
    /// Id of the first row, when sent.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub first_id: Option<String>,
    /// Id of the last row: the `after` cursor for the next page.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_id: Option<String>,
    /// Whether another page follows.
    pub has_more: bool,
    /// The last row the page selected, before the members of its session families were appended (`GET /v1/sessions` with `expand_families`); `None` when not sent or empty.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub page_boundary: Option<PageBoundary>,
}

pub_structs! {
    /// Where a session list page stopped selecting rows (`page_boundary`).
    #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
    pub struct PageBoundary {
        pub id: String => "The row's id.",
        pub created_at: i64 => "Its creation time, Unix seconds.",
        pub updated_at: i64 => "Its last activity, Unix seconds.",
    }
}

impl<T> Page<T> {
    /// How many leading rows the page selected itself: those up to [`Self::page_boundary`], else up to the `last_id` row, else all of them.
    #[must_use]
    pub fn selected_rows(&self, id_of: impl Fn(&T) -> &str) -> usize {
        let boundary = self
            .page_boundary
            .as_ref()
            .map(|boundary| boundary.id.as_str())
            .or(self.last_id.as_deref());
        boundary
            .and_then(|id| self.data.iter().position(|row| id_of(row) == id))
            .map_or(self.data.len(), |index| index + 1)
    }
}

pub_enums! {
    /// A page that claims more rows but gives no usable cursor.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum PageCursorError {
        #[error("page has more rows but no cursor")] MissingCursor => "`has_more` is true and `last_id` is missing or empty.",
        #[error("page repeated cursor {cursor:?}")] RepeatedCursor { cursor: String => "The repeated cursor." } => "`has_more` is true and `last_id` repeats the cursor this page was requested with.",
    }
}

impl<T> Page<T> {
    /// The `after` cursor for the next page, or `None` on the last page.
    /// # Errors
    /// More rows are claimed but the cursor is missing, empty, or equal to `requested_after` (which would loop forever).
    pub fn next_cursor(
        &self,
        requested_after: Option<&str>,
    ) -> Result<Option<&str>, PageCursorError> {
        if !self.has_more {
            return Ok(None);
        }
        match self.last_id.as_deref() {
            None | Some("") => Err(PageCursorError::MissingCursor),
            Some(cursor) if Some(cursor) == requested_after => {
                Err(PageCursorError::RepeatedCursor {
                    cursor: cursor.to_owned(),
                })
            }
            Some(cursor) => Ok(Some(cursor)),
        }
    }
}

#[derive(Deserialize)]
struct RawPage {
    data: Vec<Value>,
    #[serde(default)]
    first_id: Option<String>,
    #[serde(default)]
    last_id: Option<String>,
    has_more: bool,
    #[serde(default)]
    page_boundary: Option<PageBoundary>,
}

impl<T: FromWire> FromWire for Page<T> {
    fn from_value(value: Value) -> Result<Self, DecodeError> {
        if !value.is_object() {
            return Err(DecodeError::NotAnObject {
                context: "page".to_owned(),
            });
        }
        let raw: RawPage = crate::error::decode_as(value, || "page".to_owned())?;
        let data = raw
            .data
            .into_iter()
            .enumerate()
            .map(|(index, row)| {
                T::from_value(row).map_err(|error| DecodeError::Invalid {
                    context: format!("page row {index}"),
                    message: error.to_string(),
                })
            })
            .collect::<Result<_, _>>()?;
        Ok(Self {
            data,
            first_id: raw.first_id,
            last_id: raw.last_id,
            has_more: raw.has_more,
            page_boundary: raw.page_boundary,
        })
    }
}

impl<'de, T: FromWire> Deserialize<'de> for Page<T> {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let value = Value::deserialize(deserializer)?;
        Self::from_value(value).map_err(serde::de::Error::custom)
    }
}
