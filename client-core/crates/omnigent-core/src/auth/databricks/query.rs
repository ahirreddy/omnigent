//! Query-string items with Foundation `URLComponents.queryItems` semantics: `&`-separated, split at the first `=`, percent-decoded, and **no** `+`-as-space rewriting (OAuth codes and states are opaque, and a literal `+` must survive).

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct QueryItem {
    pub(super) name: String,
    pub(super) value: Option<String>,
}

pub(super) fn items(query: &str) -> Option<Vec<QueryItem>> {
    query
        .split('&')
        .map(|item| {
            let (name, value) = match item.split_once('=') {
                Some((name, value)) => (name, Some(value)),
                None => (item, None),
            };
            Some(QueryItem {
                name: percent_decode(name)?,
                value: match value {
                    Some(value) => Some(percent_decode(value)?),
                    None => None,
                },
            })
        })
        .collect()
}

pub(super) fn values<'a>(items: &'a [QueryItem], name: &str) -> Vec<Option<&'a str>> {
    items
        .iter()
        .filter(|item| item.name == name)
        .map(|item| item.value.as_deref())
        .collect()
}

pub(super) fn percent_decode(raw: &str) -> Option<String> {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while let Some(&byte) = bytes.get(index) {
        if byte == b'%' {
            let high = bytes
                .get(index + 1)
                .copied()
                .and_then(crate::deeplink::hex_value)?;
            let low = bytes
                .get(index + 2)
                .copied()
                .and_then(crate::deeplink::hex_value)?;
            out.push((high << 4) | low);
            index += 3;
        } else {
            out.push(byte);
            index += 1;
        }
    }
    String::from_utf8(out).ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn query_items_decode_escapes_and_reject_malformed() {
        let parsed = items("code=code%2bvalue&up=a%2Bb&plus=a+b&bare&empty=&o=1=2").unwrap();
        let pairs: Vec<_> = parsed
            .iter()
            .map(|i| (i.name.as_str(), i.value.as_deref()))
            .collect();
        let want = [
            ("code", Some("code+value")),
            ("up", Some("a+b")),
            ("plus", Some("a+b")),
            ("bare", None),
            ("empty", Some("")),
            ("o", Some("1=2")),
        ];
        assert_eq!(pairs, want);
        assert_eq!(values(&parsed, "bare"), [None]);
        for bad in ["a=%ZZ", "a=%C3", "a=%"] {
            assert_eq!(items(bad), None, "{bad}");
        }
    }
}
