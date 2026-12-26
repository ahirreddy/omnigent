//! Crate-internal macros for compact documented struct and enum declarations.

/// Declares one or more structs with optional inline field documentation.
macro_rules! pub_structs {
    ($( $(#[$m:meta])* $sv:vis struct $n:ident $(<$($gp:ident),+>)? $(=> $sd:literal)? { $( $(#[$fm:meta])* $v:vis $f:ident : $t:ty $(=> $d:literal)? ),* $(,)? } )+) => {
        $(
            $(#[doc = $sd])?
            #[allow(missing_docs, reason = "struct/field names are self-documenting where omitted")]
            $(#[$m])*
            $sv struct $n $(<$($gp),+>)? { $($(#[doc = $d])? $(#[$fm])* $v $f: $t,)* }
        )+
    };
}

/// Declares one enum with optional inline variant and field documentation.
macro_rules! pub_enum {
    (@v $(#[$m:meta])* $ev:vis enum $n:ident { $($a:tt)* }) => {
        #[allow(missing_docs, reason = "enum/variant names are self-documenting where omitted")]
        $(#[$m])*
        $ev enum $n { $($a)* }
    };
    (@v $(#[$m:meta])* $ev:vis enum $n:ident { $($a:tt)* } $(#[$vm:meta])* $v:ident { $( $(#[$fm:meta])* $f:ident : $t:ty $(=> $fd:literal)? ),* $(,)? } $(=> $d:literal)? $(, $($r:tt)*)?) => {
        $crate::macros::pub_enum! { @v $(#[$m])* $ev enum $n { $($a)* $(#[doc = $d])? $(#[$vm])* $v { $($(#[doc = $fd])? $(#[$fm])* $f: $t,)* }, } $($($r)*)? }
    };
    (@v $(#[$m:meta])* $ev:vis enum $n:ident { $($a:tt)* } $(#[$vm:meta])* $v:ident ( $( $(#[$fm:meta])* $t:ty ),+ $(,)? ) $(=> $d:literal)? $(, $($r:tt)*)?) => {
        $crate::macros::pub_enum! { @v $(#[$m])* $ev enum $n { $($a)* $(#[doc = $d])? $(#[$vm])* $v($($(#[$fm])* $t),+), } $($($r)*)? }
    };
    (@v $(#[$m:meta])* $ev:vis enum $n:ident { $($a:tt)* } $(#[$vm:meta])* $v:ident $(=> $d:literal)? $(, $($r:tt)*)?) => {
        $crate::macros::pub_enum! { @v $(#[$m])* $ev enum $n { $($a)* $(#[doc = $d])? $(#[$vm])* $v, } $($($r)*)? }
    };
    ($(#[$m:meta])* $ev:vis enum $n:ident $(=> $ed:literal)? { $($body:tt)* }) => {
        $crate::macros::pub_enum! { @v $(#[doc = $ed])? $(#[$m])* $ev enum $n {} $($body)* }
    };
}

/// Declares one or more enums with inline variant and field documentation.
macro_rules! pub_enums {
    ($( $(#[$m:meta])* $ev:vis enum $n:ident $(=> $ed:literal)? { $($body:tt)* } )+) => {
        $($crate::macros::pub_enum! { $(#[$m])* $ev enum $n $(=> $ed)? { $($body)* } })+
    };
}

/// Generates string-lookup methods (`const fn`, optional `ALL`, optional `from_*`, optional `Display`) from a single variant table.
macro_rules! enum_table {
    (@emit $n:ident [$($all:tt)*] [$($to:tt)*] [$($from:tt)*] [$($disp:tt)*] { $($v:ident => $s:literal),+ $(,)? }) => {
        $crate::macros::enum_table!(@all $n [$($v),+] $($all)*);
        $crate::macros::enum_table!(@to1 $n [$($v => $s),+] $($to)*);
        $crate::macros::enum_table!(@from $n [$($v => $s),+] $($from)*);
        $crate::macros::enum_table!(@display $n [$($to)*] $($disp)*);
    };
    (@emit $n:ident [$($all:tt)*] [$($to:tt)*] [$($from:tt)*] [$($disp:tt)*] { $($v:ident => ($s1:literal, $s2:expr)),+ $(,)? }) => {
        $crate::macros::enum_table!(@all $n [$($v),+] $($all)*);
        $crate::macros::enum_table!(@to2 $n [$($v => ($s1, $s2)),+] $($to)*);
        $crate::macros::enum_table!(@from $n [$($v => $s1),+] $($from)*);
        $crate::macros::enum_table!(@display $n [$($to)*] $($disp)*);
    };
    (@all $n:ident [$($v:ident),+]) => {};
    (@all $n:ident [$($v:ident),+] $(#[$m:meta])* $vis:vis const ALL: [Self; $k:expr];) => {
        impl $n { $(#[$m])* $vis const ALL: [Self; $k] = [$(Self::$v),+]; }
    };
    (@to1 $n:ident [$($v:ident => $s:literal),+] $(#[$tm:meta])* $tv:vis const fn $to:ident;) => {
        impl $n { $(#[$tm])* $tv const fn $to(self) -> &'static str { match self { $(Self::$v => $s,)+ } } }
    };
    (@to2 $n:ident [$($v:ident => ($s1:literal, $s2:expr)),+] $(#[$tm:meta])* $tv:vis const fn $to:ident;) => {
        impl $n { $(#[$tm])* $tv const fn $to(self) -> &'static str { match self { $(Self::$v => $s2,)+ } } }
    };
    (@to2 $n:ident [$($v:ident => ($s1:literal, $s2:expr)),+] $(#[$t1m:meta])* $t1v:vis const fn $t1:ident; $(#[$t2m:meta])* $t2v:vis const fn $t2:ident;) => {
        impl $n {
            $(#[$t1m])* $t1v const fn $t1(self) -> &'static str { match self { $(Self::$v => $s1,)+ } }
            $(#[$t2m])* $t2v const fn $t2(self) -> &'static str { match self { $(Self::$v => $s2,)+ } }
        }
    };
    (@from $n:ident [$($v:ident => $s:literal),+]) => {};
    (@from $n:ident [$($v:ident => $s:literal),+] $(#[$m:meta])* $vis:vis fn $f:ident;) => {
        impl $n {
            $(#[$m])*
            $vis fn $f(value: &str) -> Option<Self> {
                match value { $($s => Some(Self::$v),)+ _ => None }
            }
        }
    };
    (@display $n:ident [$($to:tt)*]) => {};
    (@display $n:ident [$(#[$t1m:meta])* $t1v:vis const fn $t1:ident; $($rest:tt)*] impl $disp:ident;) => {
        impl ::std::fmt::Display for $n {
            fn fmt(&self, f: &mut ::std::fmt::Formatter<'_>) -> ::std::fmt::Result {
                f.write_str(self.$t1())
            }
        }
    };
    (@parse $n:ident [$($all:tt)*] [$($to:tt)*] [$($from:tt)*] [$($disp:tt)*] $(#[$m:meta])* $v:vis const ALL: [Self; $k:expr]; $($rest:tt)*) => {
        $crate::macros::enum_table!(@parse $n [$(#[$m])* $v const ALL: [Self; $k];] [$($to)*] [$($from)*] [$($disp)*] $($rest)*);
    };
    (@parse $n:ident [$($all:tt)*] [$($to:tt)*] [$($from:tt)*] [$($disp:tt)*] $(#[$m:meta])* $v:vis const fn $f:ident; $($rest:tt)*) => {
        $crate::macros::enum_table!(@parse $n [$($all)*] [$($to)* $(#[$m])* $v const fn $f;] [$($from)*] [$($disp)*] $($rest)*);
    };
    (@parse $n:ident [$($all:tt)*] [$($to:tt)*] [$($from:tt)*] [$($disp:tt)*] $(#[$m:meta])* $v:vis fn $f:ident; $($rest:tt)*) => {
        $crate::macros::enum_table!(@parse $n [$($all)*] [$($to)*] [$(#[$m])* $v fn $f;] [$($disp)*] $($rest)*);
    };
    (@parse $n:ident [$($all:tt)*] [$($to:tt)*] [$($from:tt)*] [$($disp:tt)*] impl $d:ident; $($rest:tt)*) => {
        $crate::macros::enum_table!(@parse $n [$($all)*] [$($to)*] [$($from)*] [impl $d;] $($rest)*);
    };
    (@parse $n:ident [$($all:tt)*] [$($to:tt)*] [$($from:tt)*] [$($disp:tt)*] { $($body:tt)* }) => {
        $crate::macros::enum_table!(@emit $n [$($all)*] [$($to)*] [$($from)*] [$($disp)*] { $($body)* });
    };
    (impl $n:ident; $($rest:tt)*) => {
        $crate::macros::enum_table!(@parse $n [] [] [] [] $($rest)*);
    };
}

/// Expands a compact string-keyed `match` expression returning `Option<_>`.
macro_rules! str_table {
    ($val:expr; $($($k:literal)|+ => $out:expr,)+) => {
        match $val { $($($k)|+ => Some($out),)+ _ => None }
    };
}

/// Expands a compact `match` expression without `rustfmt` one-arm-per-line expansion.
macro_rules! lut {
    ($val:expr; $($p:pat $(if $g:expr)? => $out:expr;)+) => {
        match $val { $($p $(if $g)? => $out,)+ }
    };
}

/// Expands a compact `if`/`else` expression without `rustfmt` multi-line expansion.
macro_rules! choose {
    (let $p:pat = $e:expr => $t:expr; $f:expr) => {
        if let $p = $e { $t } else { $f }
    };
    ($c:expr => $t:expr; $f:expr) => {
        if $c { $t } else { $f }
    };
}

/// Expands a compact struct literal without `rustfmt` one-field-per-line expansion.
macro_rules! build {
    ($($seg:ident)::+ { $($f:ident $(: $v:expr)?),* , .. $base:expr }) => {
        $($seg)::+ { $($f $(: $v)?,)* .. $base }
    };
    ($($seg:ident)::+ { $($f:ident $(: $v:expr)?),* $(,)? }) => {
        $($seg)::+ { $($f $(: $v)?,)* }
    };
}

/// Expands `format!` without `rustfmt` multi-line argument wrapping.
macro_rules! fmt {
    ($($t:tt)*) => {
        format!($($t)*)
    };
}

/// Declares one or more constants with optional inline documentation.
macro_rules! pub_consts {
    ($( $(#[$m:meta])* $v:vis const $n:ident : $t:ty = $val:expr $(=> $d:literal)?; )+) => {
        $(
            $(#[doc = $d])?
            #[allow(missing_docs, reason = "constant names are self-documenting where omitted")]
            $(#[$m])*
            $v const $n: $t = $val;
        )+
    };
}

/// Declares concise methods with optional inline documentation without vertical boilerplate.
macro_rules! methods {
    () => {};
    ($(#[$m:meta])* $v:vis const fn $n:ident $(<$($g:ident),+>)? ($($a:tt)*) $(-> $r:ty)? $(=> $d:literal)? $b:block $($rest:tt)*) => {
        $(#[doc = $d])?
        #[allow(missing_docs, reason = "method names are self-documenting where omitted")]
        $(#[$m])* $v const fn $n $(<$($g),+>)? ($($a)*) $(-> $r)? $b
        $crate::macros::methods! { $($rest)* }
    };
    ($(#[$m:meta])* $v:vis async fn $n:ident $(<$($g:ident),+>)? ($($a:tt)*) $(-> $r:ty)? $(=> $d:literal)? $b:block $($rest:tt)*) => {
        $(#[doc = $d])?
        #[allow(missing_docs, reason = "method names are self-documenting where omitted")]
        $(#[$m])* $v async fn $n $(<$($g),+>)? ($($a)*) $(-> $r)? $b
        $crate::macros::methods! { $($rest)* }
    };
    ($(#[$m:meta])* $v:vis fn $n:ident $(<$($g:ident),+>)? ($($a:tt)*) $(-> $r:ty)? $(=> $d:literal)? $b:block $($rest:tt)*) => {
        $(#[doc = $d])?
        #[allow(missing_docs, reason = "method names are self-documenting where omitted")]
        $(#[$m])* $v fn $n $(<$($g),+>)? ($($a)*) $(-> $r)? $b
        $crate::macros::methods! { $($rest)* }
    };
}

/// Expands a compact array literal without `rustfmt` one-item-per-line expansion.
macro_rules! table {
    ($($item:expr),+ $(,)?) => { [$($item),+] };
}

/// Decodes struct fields from a [`crate::json::Obj`].
macro_rules! decode_obj {
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* }) => { Ok::<_, String>($($ty)::+ { $($out)* }) };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } ..$rest:expr $(,)?) => { Ok::<_, String>($($ty)::+ { $($out)* ..$rest }) };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } = $field:ident $(, $($tail:tt)*)?) => {
        $crate::macros::decode_obj!(@init $obj; $($ty)::+; { $($out)* $field, } $($($tail)*)?)
    };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } $field:ident = $expr:expr $(, $($tail:tt)*)?) => {
        $crate::macros::decode_obj!(@init $obj; $($ty)::+; { $($out)* $field: $expr, } $($($tail)*)?)
    };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } $field:ident : $method:ident ($($arg:expr),+ $(,)?) $(, $($tail:tt)*)?) => {
        $crate::macros::decode_obj!(@init $obj; $($ty)::+; { $($out)* $field: $obj.$method($($arg),+)?, } $($($tail)*)?)
    };
    (@init $obj:expr; $($ty:ident)::+; { $($out:tt)* } $field:ident : $method:ident $(, $($tail:tt)*)?) => {
        $crate::macros::decode_obj!(@init $obj; $($ty)::+; { $($out)* $field: $obj.$method(stringify!($field))?, } $($($tail)*)?)
    };
    ($obj:expr => $($ty:ident)::+ { $($body:tt)* }) => { $crate::macros::decode_obj!(@init $obj; $($ty)::+; {} $($body)*) };
}

/// Generates one or more `fn(&Value) -> Result<T, String>` decoders backed by [`decode_obj!`].
macro_rules! decoders {
    ($( $v:vis fn $n:ident($o:ident, $ctx:expr) -> $($ty:ident)::+ { $($body:tt)* } )+) => {
        $($v fn $n(value: &::serde_json::Value) -> Result<$($ty)::+, String> {
            let $o = $crate::json::Obj::of(value, $ctx)?;
            $crate::macros::decode_obj! { $o => $($ty)::+ { $($body)* } }
        })+
    };
}

pub(crate) use build;
pub(crate) use choose;
pub(crate) use decode_obj;
pub(crate) use decoders;
pub(crate) use enum_table;
pub(crate) use fmt;
pub(crate) use lut;
pub(crate) use methods;
pub(crate) use pub_consts;
pub(crate) use pub_enum;
pub(crate) use pub_enums;
pub(crate) use pub_structs;
pub(crate) use str_table;
pub(crate) use table;
