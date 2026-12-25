use serde_json::{Map, Value};

#[derive(Clone, Copy)]
pub(crate) struct Obj<'a>(pub(crate) &'a Map<String, Value>);

macro_rules! opt_field {
    ($self:expr, $key:expr, $expected:literal, $pat:pat => $ok:expr) => {
        match $self.0.get($key) {
            None | Some(Value::Null) => Ok(None),
            Some($pat) => Ok(Some($ok)),
            Some(other) => Err(format!("`{}` is not {}: {}", $key, $expected, kind(other))),
        }
    };
}

impl<'a> Obj<'a> {
    pub(crate) fn of(value: &'a Value, context: &str) -> Result<Self, String> {
        value
            .as_object()
            .map(Self)
            .ok_or_else(|| format!("{context} is not an object: {}", kind(value)))
    }
    pub(crate) fn str(self, key: &str) -> Result<Option<String>, String> {
        opt_field!(self, key, "a string", Value::String(value) => value.clone())
    }
    pub(crate) fn str_or(self, key: &str) -> Result<String, String> {
        Ok(self.str(key)?.unwrap_or_default())
    }
    pub(crate) fn non_empty(self, key: &str) -> Result<Option<String>, String> {
        Ok(self.str(key)?.filter(|value| !value.is_empty()))
    }
    pub(crate) fn trimmed(self, key: &str) -> Result<Option<String>, String> {
        Ok(self.str(key)?.filter(|value| !value.trim().is_empty()))
    }
    pub(crate) fn req_str(self, key: &str) -> Result<String, String> {
        self.str(key)?.ok_or_else(|| format!("`{key}` is missing"))
    }
    pub(crate) fn opt_bool(self, key: &str) -> Result<Option<bool>, String> {
        opt_field!(self, key, "a boolean", Value::Bool(value) => *value)
    }
    pub(crate) fn bool(self, key: &str) -> Result<bool, String> {
        self.bool_or(key, false)
    }
    pub(crate) fn bool_or(self, key: &str, default: bool) -> Result<bool, String> {
        Ok(self.opt_bool(key)?.unwrap_or(default))
    }
    pub(crate) fn opt_u64(self, key: &str) -> Result<Option<u64>, String> {
        match self.0.get(key) {
            None | Some(Value::Null) => Ok(None),
            Some(value) => value
                .as_u64()
                .map(Some)
                .ok_or_else(|| format!("`{key}` is not an unsigned integer: {}", kind(value))),
        }
    }
    pub(crate) fn u64(self, key: &str) -> Result<u64, String> {
        Ok(self.opt_u64(key)?.unwrap_or_default())
    }
    pub(crate) fn req_u64(self, key: &str) -> Result<u64, String> {
        self.opt_u64(key)?
            .ok_or_else(|| format!("`{key}` is missing"))
    }
    pub(crate) fn req_i64(self, key: &str) -> Result<i64, String> {
        self.0
            .get(key)
            .and_then(Value::as_i64)
            .ok_or_else(|| format!("`{key}` is not an integer"))
    }
    pub(crate) fn opt_f64(self, key: &str) -> Result<Option<f64>, String> {
        match self.0.get(key) {
            None | Some(Value::Null) => Ok(None),
            Some(Value::Number(number)) => number
                .as_f64()
                .map(Some)
                .ok_or_else(|| format!("`{key}` is not a number")),
            Some(_) => Err(format!("`{key}` is not a number")),
        }
    }
    pub(crate) fn opt_arr(self, key: &str) -> Result<Option<&'a Vec<Value>>, String> {
        opt_field!(self, key, "an array", Value::Array(values) => values)
    }
    pub(crate) fn req_arr(self, key: &str) -> Result<&'a Vec<Value>, String> {
        self.opt_arr(key)?
            .ok_or_else(|| format!("`{key}` is missing"))
    }
    pub(crate) fn strs(self, key: &str) -> Result<Vec<String>, String> {
        self.opt_arr(key)?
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
    pub(crate) fn obj(self, key: &str) -> Result<Option<Self>, String> {
        opt_field!(self, key, "an object", Value::Object(value) => Self(value))
    }
    pub(crate) fn nested(self, outer: &str, inner: &str) -> Result<Option<String>, String> {
        Ok(self
            .obj(outer)?
            .map(|child| child.str(inner))
            .transpose()?
            .flatten())
    }
    pub(crate) fn list<R>(
        self,
        key: &str,
        decode: impl Fn(&'a Value) -> Result<R, String>,
    ) -> Result<Vec<R>, String> {
        self.opt_arr(key)?
            .into_iter()
            .flatten()
            .map(decode)
            .collect()
    }
    pub(crate) fn req_list<R>(
        self,
        key: &str,
        decode: impl Fn(&'a Value) -> Result<R, String>,
    ) -> Result<Vec<R>, String> {
        self.req_arr(key)?.iter().map(decode).collect()
    }
    pub(crate) fn map_objs<R>(
        self,
        key: &str,
        decode: impl Fn(Self) -> Result<R, String>,
    ) -> Result<Vec<R>, String> {
        self.list(key, |value| Self::of(value, key).and_then(&decode))
    }
    pub(crate) fn has(self, key: &str) -> bool {
        self.0.contains_key(key)
    }
    pub(crate) fn get(self, key: &str) -> Option<&'a Value> {
        self.0.get(key)
    }
    pub(crate) fn next_last_id(self) -> Result<Option<String>, String> {
        if self.opt_bool("has_more")? == Some(true) {
            self.non_empty("last_id")
        } else {
            Ok(None)
        }
    }
}

macro_rules! map_fns {
    ($( $name:ident ($($lt:lifetime)?) -> $ret:ty => $method:ident );+ $(;)?) => {
        $(pub(crate) fn $name<$($lt)?>(object: &$($lt)? Map<String, Value>, key: &str) -> $ret { Obj(object).$method(key) })+
    };
}
map_fns! {
    opt_str() -> Result<Option<String>, String> => str;
    req_str() -> Result<String, String> => req_str;
    opt_bool() -> Result<Option<bool>, String> => opt_bool;
    opt_u64() -> Result<Option<u64>, String> => opt_u64;
    opt_array('a) -> Result<Option<&'a Vec<Value>>, String> => opt_arr;
}

pub(crate) fn opt_object<'a>(
    object: &'a Map<String, Value>,
    key: &str,
) -> Result<Option<&'a Map<String, Value>>, String> {
    Ok(Obj(object).obj(key)?.map(|o| o.0))
}

pub(crate) fn as_object<'a>(
    value: &'a Value,
    context: &str,
) -> Result<&'a Map<String, Value>, String> {
    Obj::of(value, context).map(|o| o.0)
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
    use super::*;
    use serde_json::json;

    #[test]
    fn json_kind_and_typed_field_extractors() {
        assert_eq!(
            (kind(&json!(null)), kind(&json!({})), kind(&json!(true))),
            ("null", "object", "boolean")
        );
        let v = json!({"s": "x", "n": null, "b": true, "i": -3, "u": 4, "a": [], "o": {}});
        let o = Obj(v.as_object().unwrap());
        assert_eq!(
            (o.str("s"), o.str("n"), o.str("missing")),
            (Ok(Some("x".into())), Ok(None), Ok(None))
        );
        assert_eq!(
            (o.opt_bool("b"), o.opt_u64("u")),
            (Ok(Some(true)), Ok(Some(4)))
        );
        assert!(o.opt_arr("a").unwrap().is_some() && o.obj("o").unwrap().is_some());
        assert!(o.str("b").is_err() && o.opt_bool("s").is_err() && o.opt_u64("i").is_err());
        assert!(o.obj("a").is_err() && o.req_str("n").is_err());
    }
}
