//! Decode errors shared by every wire model in this crate.

use std::fmt;

use crate::wire_enum::pub_enums;
use serde_json::{Map, Value};

pub_enums! {
    /// Why a wire payload could not be decoded.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum DecodeError {
        #[error("not valid JSON: {message}")] Syntax { message: String => "The parser's message." } => "The bytes are not valid JSON.",
        #[error("{context} is not a JSON object")] NotAnObject { context: String => "What was being decoded, for example `item` or `event`." } => "A value that must be a JSON object is something else.",
        #[error("{context} has no usable `{field}`")] MissingField {
            context: String => "What was being decoded, for example ``item `error` ``.",
            field: String => "The field name.",
        } => "A required field is missing, empty, blank or not a string.",
        #[error("invalid {context}: {message}")] Invalid {
            context: String => "What was being decoded, for example ``event `session.status` ``.",
            message: String => "The decoder's message.",
        } => "A known shape failed to decode.",
    }
}

impl DecodeError {
    pub(crate) fn missing(context: impl Into<String>, field: &str) -> Self {
        Self::MissingField {
            context: context.into(),
            field: field.to_owned(),
        }
    }

    pub(crate) fn invalid(context: impl Into<String>, error: &impl fmt::Display) -> Self {
        Self::Invalid {
            context: context.into(),
            message: error.to_string(),
        }
    }
}

/// A wire model decoded from a JSON value, with typed errors.
pub trait FromWire: Sized {
    /// Decodes an already-parsed JSON value.
    /// # Errors
    /// The value does not have this model's shape.
    fn from_value(value: Value) -> Result<Self, DecodeError>;

    /// Decodes a JSON body.
    /// # Errors
    /// The bytes are not JSON, or do not have this model's shape.
    fn from_json(bytes: &[u8]) -> Result<Self, DecodeError> {
        let value = serde_json::from_slice(bytes).map_err(|error| DecodeError::Syntax {
            message: error.to_string(),
        })?;
        Self::from_value(value)
    }
}

pub(crate) fn serialized_object<E: serde::ser::Error>(
    value: Value,
    what: &str,
) -> Result<Map<String, Value>, E> {
    match value {
        Value::Object(fields) => Ok(fields),
        _ => Err(E::custom(format!("{what} must serialise as an object"))),
    }
}

pub(crate) fn decode_as<T: serde::de::DeserializeOwned>(
    value: Value,
    context: impl FnOnce() -> String,
) -> Result<T, DecodeError> {
    serde_json::from_value(value).map_err(|error| DecodeError::invalid(context(), &error))
}
