//! Shared test support: compact table and assertion macros.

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
#[allow(
    clippy::redundant_pub_crate,
    reason = "shared across crate test modules"
)]
pub(crate) fn dbg_has(val: &impl std::fmt::Debug, wants: &str) {
    let text = format!("{val:?}");
    for want in wants.split('|') {
        assert!(text.contains(want), "got {text}, missing {want}");
    }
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
