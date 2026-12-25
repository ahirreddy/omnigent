#![allow(
    clippy::redundant_pub_crate,
    reason = "crate-internal helpers of a private module; `pub` would trip rustc's unreachable_pub"
)]

use serde_json::{Map, Value};

pub(crate) fn opt_str(object: &Map<String, Value>, key: &str) -> Result<Option<String>, String> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(value)) => Ok(Some(value.clone())),
        Some(other) => Err(format!("`{key}` is not a string: {}", kind(other))),
    }
}

pub(crate) fn opt_str_non_empty(
    object: &Map<String, Value>,
    key: &str,
) -> Result<Option<String>, String> {
    Ok(opt_str(object, key)?.filter(|value| !value.is_empty()))
}

pub(crate) fn opt_str_trimmed(
    object: &Map<String, Value>,
    key: &str,
) -> Result<Option<String>, String> {
    Ok(opt_str(object, key)?.filter(|value| !value.trim().is_empty()))
}

pub(crate) fn req_str(object: &Map<String, Value>, key: &str) -> Result<String, String> {
    opt_str(object, key)?.ok_or_else(|| format!("`{key}` is missing"))
}

pub(crate) fn opt_bool(object: &Map<String, Value>, key: &str) -> Result<Option<bool>, String> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Bool(value)) => Ok(Some(*value)),
        Some(other) => Err(format!("`{key}` is not a boolean: {}", kind(other))),
    }
}

pub(crate) fn opt_bool_or(
    object: &Map<String, Value>,
    key: &str,
    default: bool,
) -> Result<bool, String> {
    Ok(opt_bool(object, key)?.unwrap_or(default))
}

pub(crate) fn opt_u64(object: &Map<String, Value>, key: &str) -> Result<Option<u64>, String> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(value) => value
            .as_u64()
            .map(Some)
            .ok_or_else(|| format!("`{key}` is not an unsigned integer: {}", kind(value))),
    }
}

pub(crate) fn req_u64(object: &Map<String, Value>, key: &str) -> Result<u64, String> {
    opt_u64(object, key)?.ok_or_else(|| format!("`{key}` is missing"))
}

pub(crate) fn opt_f64(object: &Map<String, Value>, key: &str) -> Result<Option<f64>, String> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Number(number)) => number
            .as_f64()
            .map(Some)
            .ok_or_else(|| format!("`{key}` is not a number")),
        Some(_) => Err(format!("`{key}` is not a number")),
    }
}

pub(crate) fn opt_array<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<Option<&'a Vec<Value>>, String> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Array(values)) => Ok(Some(values)),
        Some(other) => Err(format!("`{key}` is not an array: {}", kind(other))),
    }
}

pub(crate) fn req_array<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<&'a Vec<Value>, String> {
    opt_array(object, key)?.ok_or_else(|| format!("`{key}` is missing"))
}

pub(crate) fn opt_strings(object: &Map<String, Value>, key: &str) -> Result<Vec<String>, String> {
    opt_array(object, key)?
        .into_iter()
        .flatten()
        .map(|value| {
            value
                .as_str()
                .map(str::to_owned)
                .ok_or_else(|| format!("`{key}` holds a non-string"))
        })
        .collect()
}

pub(crate) fn opt_objects<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<Vec<&'a Map<String, Value>>, String> {
    opt_array(object, key)?
        .into_iter()
        .flatten()
        .map(|value| as_object(value, key))
        .collect()
}

pub(crate) fn opt_object<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<Option<&'a Map<String, Value>>, String> {
    match object.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Object(value)) => Ok(Some(value)),
        Some(other) => Err(format!("`{key}` is not an object: {}", kind(other))),
    }
}

pub(crate) fn nested_str(
    object: &Map<String, Value>,
    outer: &str,
    inner: &str,
) -> Result<Option<String>, String> {
    Ok(opt_object(object, outer)?
        .map(|child| opt_str(child, inner))
        .transpose()?
        .flatten())
}

pub(crate) fn as_object<'a>(
    value: &'a Value,
    context: &str,
) -> Result<&'a Map<String, Value>, String> {
    value
        .as_object()
        .ok_or_else(|| format!("{context} is not an object: {}", kind(value)))
}

pub(crate) fn put_opt(object: &mut Map<String, Value>, key: &str, value: Option<Value>) {
    if let Some(value) = value {
        object.insert(key.to_owned(), value);
    }
}

pub(crate) const fn kind(value: &Value) -> &'static str {
    match value {
        Value::Null => "null",
        Value::Bool(_) => "boolean",
        Value::Number(_) => "number",
        Value::String(_) => "string",
        Value::Array(_) => "array",
        Value::Object(_) => "object",
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn json_kind_and_typed_field_extractors() {
        assert_eq!(
            (kind(&json!(null)), kind(&json!({})), kind(&json!(true))),
            ("null", "object", "boolean")
        );
        let v = json!({"s": "x", "n": null, "b": true, "i": -3, "u": 4, "a": [], "o": {}});
        let o = v.as_object().unwrap();
        assert_eq!(
            (opt_str(o, "s"), opt_str(o, "n"), opt_str(o, "missing")),
            (Ok(Some("x".into())), Ok(None), Ok(None))
        );
        assert_eq!(
            (opt_bool(o, "b"), opt_u64(o, "u")),
            (Ok(Some(true)), Ok(Some(4)))
        );
        assert!(opt_array(o, "a").unwrap().is_some() && opt_object(o, "o").unwrap().is_some());
        assert!(opt_str(o, "b").is_err() && opt_bool(o, "s").is_err() && opt_u64(o, "i").is_err());
        assert!(opt_object(o, "a").is_err() && req_str(o, "n").is_err());
    }
}
