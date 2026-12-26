//! Shared test support: compact table, assertion, and fixture-loading helpers.

#![allow(
    clippy::redundant_pub_crate,
    reason = "shared across crate test modules"
)]

/// Runs `$body` for each `;`-separated value bound to `$p` without `rustfmt` expanding rows.
macro_rules! for_cases {
    ($p:pat in { $($v:expr;)+ } $body:block) => {
        for $p in [$($v),+] $body
    };
}

/// Asserts every `left => right;` pair is equal without `rustfmt` multi-line wrapping.
macro_rules! eqs {
    ($($a:expr => $b:expr;)+) => { $(assert_eq!($a, $b);)+ };
}

/// Asserts every `expr => pat;` matches without `rustfmt` multi-line wrapping.
macro_rules! chk {
    (@arm $e:expr => ($($p:tt)+) if $g:expr) => { assert!(matches!($e, $($p)+ if $g)); };
    (@arm $e:expr => ($($p:tt)+)) => { assert!(matches!($e, $($p)+)); };
    (@scan $e:expr => ($($acc:tt)*) if $g:expr; $($rest:tt)*) => {
        $crate::testing::chk!(@arm $e => ($($acc)*) if $g);
        $crate::testing::chk!($($rest)*);
    };
    (@scan $e:expr => ($($acc:tt)*); $($rest:tt)*) => {
        $crate::testing::chk!(@arm $e => ($($acc)*));
        $crate::testing::chk!($($rest)*);
    };
    (@scan $e:expr => ($($acc:tt)*) $t:tt $($rest:tt)*) => {
        $crate::testing::chk!(@scan $e => ($($acc)* $t) $($rest)*);
    };
    () => {};
    ($e:expr => $($rest:tt)+) => { $crate::testing::chk!(@scan $e => () $($rest)+); };
}

/// Asserts every `;`-separated condition holds without `rustfmt` multi-line wrapping.
macro_rules! asserts {
    ($($c:expr;)+) => { $(assert!($c);)+ };
}

/// Asserts that `format!("{val:?}")` contains every `|`-separated needle in `wants`.
pub(crate) fn dbg_has(val: &impl std::fmt::Debug, wants: &str) {
    let text = format!("{val:?}");
    for want in wants.split('|') {
        assert!(text.contains(want), "got {text}, missing {want}");
    }
}

/// Resolves a path relative to `client-core/fixtures/`.
pub(crate) fn fixture_path(rel: &str) -> String {
    format!("{}/../../fixtures/{rel}", env!("CARGO_MANIFEST_DIR"))
}

/// Reads raw bytes of a fixture relative to `client-core/fixtures/`.
pub(crate) fn fixture_bytes(rel: &str) -> Vec<u8> {
    let full = fixture_path(rel);
    std::fs::read(&full).unwrap_or_else(|e| panic!("reading {full}: {e}"))
}

/// Reads UTF-8 text of a fixture relative to `client-core/fixtures/`.
pub(crate) fn fixture_text(rel: &str) -> String {
    let full = fixture_path(rel);
    std::fs::read_to_string(&full).unwrap_or_else(|e| panic!("reading {full}: {e}"))
}

/// Parses a JSON fixture relative to `client-core/fixtures/`.
pub(crate) fn fixture_json(rel: &str) -> serde_json::Value {
    let text = fixture_text(rel);
    serde_json::from_str(&text).unwrap_or_else(|e| panic!("parsing {rel}: {e}"))
}

/// Parses every non-empty line of a JSONL fixture relative to `client-core/fixtures/`.
pub(crate) fn fixture_lines(rel: &str) -> Vec<serde_json::Value> {
    fixture_text(rel)
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| serde_json::from_str(l).unwrap_or_else(|e| panic!("parsing {rel}: {e}")))
        .collect()
}

/// Asserts every `val => wants;` pair via [`dbg_has`] without `rustfmt` wrapping.
macro_rules! dbg_has_all {
    ($($v:expr => $w:expr;)+) => { $($crate::testing::dbg_has(&$v, $w);)+ };
}

pub(crate) use asserts;
pub(crate) use chk;
pub(crate) use dbg_has_all;
pub(crate) use eqs;
pub(crate) use for_cases;
