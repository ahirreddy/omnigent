//! Decode errors shared by every wire model in this crate.

use std::fmt;

use serde_json::{Map, Value};

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum DecodeError {
    #[error("not valid JSON: {message}")]
    Syntax { message: String },
    #[error("{context} is not a JSON object")]
    NotAnObject { context: String },
    #[error("{context} has no usable `{field}`")]
    MissingField { context: String, field: String },
    #[error("invalid {context}: {message}")]
    Invalid { context: String, message: String },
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

pub trait FromWire: Sized {
    fn from_value(value: Value) -> Result<Self, DecodeError>;

    fn from_json(bytes: &[u8]) -> Result<Self, DecodeError> {
        let value = serde_json::from_slice(bytes).map_err(|e| DecodeError::Syntax {
            message: e.to_string(),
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
    serde_json::from_value(value).map_err(|e| DecodeError::invalid(context(), &e))
}
