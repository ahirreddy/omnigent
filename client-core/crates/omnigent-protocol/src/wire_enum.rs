//! Macros for string wire enums and serde wire structs/enums.

macro_rules! wire_enum {
    ($( $(#[$meta:meta])* pub enum $name:ident { $( $(#[$vm:meta])* $v:ident = $w:literal ),+ $(,)? } )+) => {
        $(
            $(#[$meta])*
            #[derive(Debug, Clone, PartialEq, Eq, Hash)]
            pub enum $name { $($(#[$vm])* $v,)+ Unknown { value: String } }
            impl $name {
                #[must_use]
                pub fn parse(value: &str) -> Self {
                    match value { $($w => Self::$v,)+ other => Self::Unknown { value: other.to_owned() } }
                }
                #[must_use]
                pub fn as_str(&self) -> &str {
                    match self { $(Self::$v => $w,)+ Self::Unknown { value } => value }
                }
                #[must_use]
                pub const fn is_unknown(&self) -> bool { matches!(self, Self::Unknown { .. }) }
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

macro_rules! closed_wire_enum {
    ($( $(#[$meta:meta])* pub enum $name:ident { $( $(#[$vm:meta])* $v:ident = $w:literal ),+ $(,)? } )+) => {
        $(
            $(#[$meta])*
            #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
            pub enum $name { $($(#[$vm])* $v,)+ }
            impl $name {
                #[must_use]
                pub fn parse(value: &str) -> Option<Self> {
                    match value { $($w => Some(Self::$v),)+ _ => None }
                }
                #[must_use]
                pub const fn as_str(self) -> &'static str {
                    match self { $(Self::$v => $w,)+ }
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
                    let raw = <String as ::serde::Deserialize>::deserialize(d)?;
                    Self::parse(&raw).ok_or_else(|| {
                        ::serde::de::Error::custom(format!("unknown {}: {raw:?}", stringify!($name)))
                    })
                }
            }
        )+
    };
}

macro_rules! wire_struct {
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* }) => { $(#[$m])* pub struct $n { $($a)* } };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } opt { $($f:ident : $t:ty),+ $(,)? } $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* $(#[serde(default, skip_serializing_if = "Option::is_none")] pub $f: Option<$t>,)+ } $($($r)*)? }
    };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } tri { $($f:ident : $t:ty),+ $(,)? } $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* $(#[serde(default, skip_serializing_if = "crate::field::Field::is_absent")] pub $f: $crate::field::Field<$t>,)+ } $($($r)*)? }
    };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } def { $($f:ident : $t:ty),+ $(,)? } $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* $(#[serde(default, deserialize_with = "crate::field::null_as_default")] pub $f: $t,)+ } $($($r)*)? }
    };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } flag { $($f:ident),+ $(,)? } $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* $(#[serde(default, deserialize_with = "crate::field::null_as_default", skip_serializing_if = "crate::field::is_false")] pub $f: bool,)+ } $($($r)*)? }
    };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } req { $($f:ident : $t:ty),+ $(,)? } $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* $(pub $f: $t,)+ } $($($r)*)? }
    };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } opt $f:ident : $t:ty $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* #[serde(default, skip_serializing_if = "Option::is_none")] pub $f: Option<$t>, } $($($r)*)? }
    };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } tri $f:ident : $t:ty $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* #[serde(default, skip_serializing_if = "crate::field::Field::is_absent")] pub $f: $crate::field::Field<$t>, } $($($r)*)? }
    };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } def $f:ident : $t:ty $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* #[serde(default, deserialize_with = "crate::field::null_as_default")] pub $f: $t, } $($($r)*)? }
    };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } flag $f:ident $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* #[serde(default, deserialize_with = "crate::field::null_as_default", skip_serializing_if = "crate::field::is_false")] pub $f: bool, } $($($r)*)? }
    };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } req $f:ident : $t:ty $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* pub $f: $t, } $($($r)*)? }
    };
    (@f $(#[$m:meta])* pub struct $n:ident { $($a:tt)* } #[$fm0:meta] $(#[$fm:meta])* $f:ident : $t:ty $(, $($r:tt)*)?) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n { $($a)* #[$fm0] $(#[$fm])* pub $f: $t, } $($($r)*)? }
    };
    ($(#[$m:meta])* pub struct $n:ident { $($body:tt)* }) => {
        $crate::wire_enum::wire_struct! { @f $(#[$m])* pub struct $n {} $($body)* }
    };
}

macro_rules! wire_structs {
    ($( $(#[$m:meta])* pub struct $n:ident { $($body:tt)* } )+) => {
        $($crate::wire_enum::wire_struct! { $(#[$m])* #[derive(Debug, Clone, PartialEq, ::serde::Serialize, ::serde::Deserialize)] pub struct $n { $($body)* } })+
    };
}

macro_rules! eq_structs {
    ($( $(#[$m:meta])* pub struct $n:ident { $($body:tt)* } )+) => {
        $($crate::wire_enum::wire_struct! { $(#[$m])* #[derive(Debug, Clone, PartialEq, Eq, ::serde::Serialize, ::serde::Deserialize)] pub struct $n { $($body)* } })+
    };
}

macro_rules! pub_structs {
    ($( $(#[$m:meta])* pub struct $n:ident { $( $(#[$fm:meta])* $f:ident : $t:ty ),* $(,)? } )+) => {
        $($(#[$m])* pub struct $n { $($(#[$fm])* pub $f: $t,)* })+
    };
}

macro_rules! de_from_wire {
    ($( $n:ident $(<$($g:ident $(: $b:path)?),+>)? ),+ $(,)?) => {
        $(impl<'de, $($($g $(: $b)?),+)?> ::serde::Deserialize<'de> for $n $(<$($g),+>)? {
            fn deserialize<D: ::serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
                Self::from_value(::serde_json::Value::deserialize(d)?).map_err(::serde::de::Error::custom)
            }
        })+
    };
}

macro_rules! table { ($($item:expr),+ $(,)?) => { [$($item),+] }; }

macro_rules! impl_fns {
    (@m $(#[$m:meta])* $v:vis const fn $n:ident($($a:tt)*) -> $r:ty => $b:expr) => {
        $(#[$m])* $v const fn $n($($a)*) -> $r { $b }
    };
    (@m $(#[$m:meta])* $v:vis fn $n:ident($($a:tt)*) -> $r:ty => $b:expr) => {
        $(#[$m])* $v fn $n($($a)*) -> $r { $b }
    };
    (@m $(#[$m:meta])* $v:vis fn $n:ident($($a:tt)*) => $b:expr) => {
        $(#[$m])* $v fn $n($($a)*) { $b }
    };
    ($( $ty:ident $(<$($g:ident),+>)? { $( $(#[$m:meta])* $v:vis $(const $(@$c:tt)?)? fn $n:ident($($a:tt)*) $(-> $r:ty)? => $b:expr; )+ } )+) => {
        $(impl $(<$($g),+>)? $ty $(<$($g),+>)? {
            $( $crate::wire_enum::impl_fns!(@m $(#[$m])* $v $(const $($c)?)? fn $n($($a)*) $(-> $r)? => $b); )+
        })+
    };
}

pub(crate) use {
    closed_wire_enum, de_from_wire, eq_structs, impl_fns, pub_structs, table, wire_enum,
    wire_struct, wire_structs,
};
