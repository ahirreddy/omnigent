//! Query-string items with Foundation `URLComponents.queryItems` semantics: `&`-separated, split at the first `=`, percent-decoded, and **no** `+`-as-space rewriting (OAuth codes and states are opaque, and a literal `+` must survive).

use crate::macros::{methods, pub_structs};

pub_structs! { #[derive(Debug, Clone, PartialEq, Eq)] pub(super) struct QueryItem { pub(super) name: String, pub(super) value: Option<String> } }

pub(super) fn values<'a>(items: &'a [QueryItem], name: &str) -> Vec<Option<&'a str>> {
    items
        .iter()
        .filter(|i| i.name == name)
        .map(|i| i.value.as_deref())
        .collect()
}

methods! {
    pub(super) fn items(query: &str) -> Option<Vec<QueryItem>> {
        query.split('&').map(|item| {
            let (name, value) = item.split_once('=').map_or((item, None), |(n, v)| (n, Some(v)));
            Some(QueryItem { name: percent_decode(name)?, value: match value { Some(v) => Some(percent_decode(v)?), None => None } })
        }).collect()
    }
    pub(super) fn percent_decode(raw: &str) -> Option<String> {
        let (bytes, mut index) = (raw.as_bytes(), 0);
        let mut out = Vec::with_capacity(bytes.len());
        while let Some(&byte) = bytes.get(index) {
            if byte == b'%' {
                let high = bytes.get(index + 1).copied().and_then(crate::deeplink::hex_value)?;
                let low = bytes.get(index + 2).copied().and_then(crate::deeplink::hex_value)?;
                out.push((high << 4) | low);
                index += 3;
            } else {
                out.push(byte);
                index += 1;
            }
        }
        String::from_utf8(out).ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::eqs;

    #[test]
    fn query_items_decode_escapes_and_reject_malformed() {
        let parsed = items("code=code%2bvalue&up=a%2Bb&plus=a+b&bare&empty=&o=1=2").unwrap();
        let pairs: Vec<_> = parsed
            .iter()
            .map(|i| (i.name.as_str(), i.value.as_deref()))
            .collect();
        eqs! {
            pairs => [("code", Some("code+value")), ("up", Some("a+b")), ("plus", Some("a+b")), ("bare", None), ("empty", Some("")), ("o", Some("1=2"))];
            values(&parsed, "bare") => [None];
        }
        for bad in ["a=%ZZ", "a=%C3", "a=%"] {
            assert_eq!(items(bad), None, "{bad}");
        }
    }
}
