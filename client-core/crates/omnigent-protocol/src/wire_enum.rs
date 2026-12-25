//! String enums whose unrecognised values are kept verbatim instead of failing or mapping onto a known value.

/// Declares one or more string wire enums with an `Unknown { value }` variant, plus `parse`, `as_str`, `Display`, `Serialize` and `Deserialize`.
macro_rules! wire_enum {
    ($( $(#[$meta:meta])* pub enum $name:ident $(=> $ed:literal)? { $( $(#[$vm:meta])* $v:ident = $w:literal $(=> $doc:literal)?, )+ } )+) => {
        $(
            $(#[doc = $ed])?
            $(#[$meta])*
            #[derive(Debug, Clone, PartialEq, Eq, Hash)]
            pub enum $name {
                $($(#[$vm])* $(#[doc = $doc])? $v,)+
                /// A value newer than this client, kept verbatim.
                Unknown {
                    /// The value as sent.
                    value: String,
                },
            }
            impl $name {
                /// Maps a wire value; anything unrecognised becomes `Unknown`.
                #[must_use]
                pub fn parse(value: &str) -> Self {
                    match value {
                        $($w => Self::$v,)+
                        other => Self::Unknown { value: other.to_owned() },
                    }
                }
                /// The wire value.
                #[must_use]
                pub fn as_str(&self) -> &str {
                    match self {
                        $(Self::$v => $w,)+
                        Self::Unknown { value } => value,
                    }
                }
                /// True for a value this client does not know.
                #[must_use]
                pub const fn is_unknown(&self) -> bool {
                    matches!(self, Self::Unknown { .. })
                }
            }
            impl ::std::fmt::Display for $name {
                fn fmt(&self, f: &mut ::std::fmt::Formatter<'_>) -> ::std::fmt::Result {
                    f.write_str(self.as_str())
                }
            }
            impl ::serde::Serialize for $name {
                fn serialize<S: ::serde::Serializer>(&self, s: S) -> Result<S::Ok, S::Error> {
                    s.serialize_str(self.as_str())
                }
            }
            impl<'de> ::serde::Deserialize<'de> for $name {
                fn deserialize<D: ::serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
                    Ok(Self::parse(&<String as ::serde::Deserialize>::deserialize(d)?))
                }
            }
        )+
    };
}

/// Declares a serde wire struct using compact field shorthands (`opt`, `tri`, `def`, `flag`, `req`, or attributed fields).
macro_rules! wire_struct {
    (@fields $(#[$m:meta])* pub struct $n:ident { $($a:tt)* }) => {
        $(#[$m])*
        pub struct $n { $($a)* }
    };
    (@fields $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } opt $f:ident : $t:ty => $d:literal, $($r:tt)*) => {
        $crate::wire_enum::wire_struct! { @fields $(#[$m])* pub struct $n { $($a)* #[doc = $d] #[serde(default, skip_serializing_if = "Option::is_none")] pub $f: Option<$t>, } $($r)* }
    };
    (@fields $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } tri $f:ident : $t:ty => $d:literal, $($r:tt)*) => {
        $crate::wire_enum::wire_struct! { @fields $(#[$m])* pub struct $n { $($a)* #[doc = $d] #[serde(default, skip_serializing_if = "crate::field::Field::is_absent")] pub $f: $crate::field::Field<$t>, } $($r)* }
    };
    (@fields $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } def $f:ident : $t:ty => $d:literal, $($r:tt)*) => {
        $crate::wire_enum::wire_struct! { @fields $(#[$m])* pub struct $n { $($a)* #[doc = $d] #[serde(default, deserialize_with = "crate::field::null_as_default")] pub $f: $t, } $($r)* }
    };
    (@fields $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } flag $f:ident => $d:literal, $($r:tt)*) => {
        $crate::wire_enum::wire_struct! { @fields $(#[$m])* pub struct $n { $($a)* #[doc = $d] #[serde(default, deserialize_with = "crate::field::null_as_default", skip_serializing_if = "crate::field::is_false")] pub $f: bool, } $($r)* }
    };
    (@fields $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } req $f:ident : $t:ty => $d:literal, $($r:tt)*) => {
        $crate::wire_enum::wire_struct! { @fields $(#[$m])* pub struct $n { $($a)* #[doc = $d] pub $f: $t, } $($r)* }
    };
    (@fields $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } #[$fm0:meta] $(#[$fm:meta])* $f:ident : $t:ty, $($r:tt)*) => {
        $crate::wire_enum::wire_struct! { @fields $(#[$m])* pub struct $n { $($a)* #[$fm0] $(#[$fm])* pub $f: $t, } $($r)* }
    };
    ($(#[$m:meta])* pub struct $n:ident $(=> $sd:literal)? { $($body:tt)* }) => {
        $crate::wire_enum::wire_struct! { @fields $(#[doc = $sd])? $(#[$m])* pub struct $n {} $($body)* }
    };
}

/// Declares multiple wire structs in one block.
macro_rules! wire_structs {
    ($( $(#[$m:meta])* pub struct $n:ident $(=> $sd:literal)? { $($body:tt)* } )+) => {
        $($crate::wire_enum::wire_struct! { $(#[$m])* pub struct $n $(=> $sd)? { $($body)* } })+
    };
}

/// Declares multiple `#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]` wire structs.
macro_rules! eq_structs {
    ($( $(#[$m:meta])* pub struct $n:ident $(=> $sd:literal)? { $($body:tt)* } )+) => {
        $($crate::wire_enum::wire_struct! { $(#[$m])* #[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)] pub struct $n $(=> $sd)? { $($body)* } })+
    };
}

/// Declares one or more public structs with inline field documentation.
macro_rules! pub_structs {
    ($( $(#[$m:meta])* pub struct $n:ident $(=> $sd:literal)? { $( $(#[$fm:meta])* $v:vis $f:ident : $t:ty $(=> $d:literal)? ),* $(,)? } )+) => {
        $($(#[doc = $sd])? $(#[$m])* pub struct $n { $($(#[doc = $d])? $(#[$fm])* $v $f: $t,)* })+
    };
}

/// Declares one public enum with inline variant and field documentation.
macro_rules! pub_enum {
    (@v $(#[$m:meta])* pub enum $n:ident { $($a:tt)* }) => { $(#[$m])* pub enum $n { $($a)* } };
    (@v $(#[$m:meta])* pub enum $n:ident { $($a:tt)* } $(#[$vm:meta])* $v:ident { $( $(#[$fm:meta])* $f:ident : $t:ty $(=> $fd:literal)? ),* $(,)? } => $d:literal, $($r:tt)*) => {
        $crate::wire_enum::pub_enum! { @v $(#[$m])* pub enum $n { $($a)* #[doc = $d] $(#[$vm])* $v { $($(#[doc = $fd])? $(#[$fm])* $f: $t,)* }, } $($r)* }
    };
    (@v $(#[$m:meta])* pub enum $n:ident { $($a:tt)* } $(#[$vm:meta])* $v:ident ( $( $(#[$fm:meta])* $t:ty ),+ $(,)? ) => $d:literal, $($r:tt)*) => {
        $crate::wire_enum::pub_enum! { @v $(#[$m])* pub enum $n { $($a)* #[doc = $d] $(#[$vm])* $v($($(#[$fm])* $t),+), } $($r)* }
    };
    (@v $(#[$m:meta])* pub enum $n:ident { $($a:tt)* } $(#[$vm:meta])* $v:ident => $d:literal, $($r:tt)*) => {
        $crate::wire_enum::pub_enum! { @v $(#[$m])* pub enum $n { $($a)* #[doc = $d] $(#[$vm])* $v, } $($r)* }
    };
    ($(#[$m:meta])* pub enum $n:ident $(=> $ed:literal)? { $($body:tt)* }) => {
        $crate::wire_enum::pub_enum! { @v $(#[doc = $ed])? $(#[$m])* pub enum $n {} $($body)* }
    };
}

/// Declares one or more public enums with inline variant and field documentation.
macro_rules! pub_enums {
    ($( $(#[$m:meta])* pub enum $n:ident $(=> $ed:literal)? { $($body:tt)* } )+) => {
        $($crate::wire_enum::pub_enum! { $(#[$m])* pub enum $n $(=> $ed)? { $($body)* } })+
    };
}

pub(crate) use eq_structs;
pub(crate) use pub_enum;
pub(crate) use pub_enums;
pub(crate) use pub_structs;
pub(crate) use wire_enum;
pub(crate) use wire_struct;
pub(crate) use wire_structs;
