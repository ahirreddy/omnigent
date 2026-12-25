//! Shared fixture loading and compact assertion macros for this crate's tests (`client-core/fixtures`).

use serde_json::Value;
macro_rules! for_cases { ($p:pat in { $($v:expr;)+ } $body:block) => { for $p in [$($v),+] $body }; }
macro_rules! eqs { ($($a:expr => $b:expr;)+) => { $(assert_eq!($a, $b);)+ }; }
macro_rules! chk {
    (@arm $e:expr => ($($p:tt)+) if $g:expr) => { assert!(matches!($e, $($p)+ if $g)); };
    (@arm $e:expr => ($($p:tt)+)) => { assert!(matches!($e, $($p)+)); };
    (@scan $e:expr => ($($acc:tt)*) if $g:expr; $($rest:tt)*) => {
        $crate::test_support::chk!(@arm $e => ($($acc)*) if $g);
        $crate::test_support::chk!($($rest)*);
    };
    (@scan $e:expr => ($($acc:tt)*); $($rest:tt)*) => {
        $crate::test_support::chk!(@arm $e => ($($acc)*));
        $crate::test_support::chk!($($rest)*);
    };
    (@scan $e:expr => ($($acc:tt)*) $t:tt $($rest:tt)*) => {
        $crate::test_support::chk!(@scan $e => ($($acc)* $t) $($rest)*);
    };
    () => {};
    ($e:expr => $($rest:tt)+) => { $crate::test_support::chk!(@scan $e => () $($rest)+); };
}
macro_rules! asserts { ($($c:expr;)+) => { $(assert!($c);)+ }; }
pub(crate) use {asserts, chk, eqs, for_cases};
/// The text of `client-core/fixtures/<path>`.
pub(crate) fn fixture_text(path: &str) -> String {
    let full = format!("{}/../../fixtures/{path}", env!("CARGO_MANIFEST_DIR"));
    std::fs::read_to_string(&full).unwrap_or_else(|e| panic!("reading {full}: {e}"))
}
/// A `.json` fixture.
pub(crate) fn fixture(path: &str) -> Value {
    parse_json(&fixture_text(path))
}
/// The values of a `.jsonl` fixture, one per non-empty line.
pub(crate) fn fixture_lines(path: &str) -> Vec<Value> {
    fixture_text(path)
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(parse_json)
        .collect()
}
/// Parses an inline JSON literal.
pub(crate) fn parse_json(raw: &str) -> Value {
    serde_json::from_str(raw).unwrap_or_else(|e| panic!("{raw}: {e}"))
}
/// The `response` body of an HTTP-envelope fixture value.
pub(crate) fn response(envelope: &Value) -> Value {
    envelope
        .get("response")
        .cloned()
        .unwrap_or_else(|| panic!("no response in {envelope}"))
}
/// Every fixture file under `client-core/fixtures`, as `(relative path, values)`.
pub(crate) fn all_fixtures() -> Vec<(String, Vec<Value>)> {
    let root = format!("{}/../../fixtures", env!("CARGO_MANIFEST_DIR"));
    let (mut out, mut dirs) = (Vec::new(), vec![std::path::PathBuf::from(&root)]);
    while let Some(dir) = dirs.pop() {
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
                dirs.push(path);
                continue;
            }
            let rel = path
                .strip_prefix(&root)
                .unwrap()
                .to_string_lossy()
                .into_owned();
            match path.extension().and_then(std::ffi::OsStr::to_str) {
                Some("jsonl") => out.push((rel.clone(), fixture_lines(&rel))),
                Some("json") => out.push((rel.clone(), vec![fixture(&rel)])),
                _ => {}
            }
        }
    }
    out.sort_by(|a, b| a.0.cmp(&b.0));
    out
}
