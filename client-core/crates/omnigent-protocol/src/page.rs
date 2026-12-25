//! Cursor pages (`GET /v1/sessions`, `GET /v1/sessions/{id}/items`).

use serde::{Deserialize, Deserializer, Serialize};
use serde_json::Value;

use crate::error::{DecodeError, FromWire};

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Page<T> {
    pub data: Vec<T>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub first_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub last_id: Option<String>,
    pub has_more: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub page_boundary: Option<PageBoundary>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PageBoundary {
    pub id: String,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum PageCursorError {
    #[error("page has more rows but no cursor")]
    MissingCursor,
    #[error("page repeated cursor {cursor:?}")]
    RepeatedCursor { cursor: String },
}

impl<T> Page<T> {
    #[must_use]
    pub fn selected_rows(&self, id_of: impl Fn(&T) -> &str) -> usize {
        self.page_boundary
            .as_ref()
            .map(|b| b.id.as_str())
            .or(self.last_id.as_deref())
            .and_then(|id| self.data.iter().position(|row| id_of(row) == id))
            .map_or(self.data.len(), |index| index + 1)
    }

    pub fn next_cursor(
        &self,
        requested_after: Option<&str>,
    ) -> Result<Option<&str>, PageCursorError> {
        if !self.has_more {
            return Ok(None);
        }
        match self.last_id.as_deref() {
            None | Some("") => Err(PageCursorError::MissingCursor),
            Some(c) if Some(c) == requested_after => Err(PageCursorError::RepeatedCursor {
                cursor: c.to_owned(),
            }),
            Some(c) => Ok(Some(c)),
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
            .map(|(i, row)| {
                T::from_value(row).map_err(|e| DecodeError::Invalid {
                    context: format!("page row {i}"),
                    message: e.to_string(),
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
        Self::from_value(Value::deserialize(deserializer)?).map_err(serde::de::Error::custom)
    }
}
