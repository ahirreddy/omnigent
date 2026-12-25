//! Crate-internal macros and conversion helpers for the `UniFFI` surface.

use std::collections::BTreeMap;

pub(crate) fn map_vec<T, U: From<T>>(items: Vec<T>) -> Vec<U> {
    items.into_iter().map(Into::into).collect()
}

pub(crate) fn map_opt<T, U: From<T>>(value: Option<T>) -> Option<U> {
    value.map(Into::into)
}

pub(crate) fn to_entries<K, V, E>(map: BTreeMap<K, V>, f: impl Fn(K, V) -> E) -> Vec<E> {
    map.into_iter().map(|(k, v)| f(k, v)).collect()
}

pub(crate) fn from_entries<K: Ord, V, E>(items: Vec<E>, f: impl Fn(E) -> (K, V)) -> BTreeMap<K, V> {
    items.into_iter().map(f).collect()
}

macro_rules! debug_name {
    ($($Ty:ident),+ $(,)?) => {
        $(impl std::fmt::Debug for $Ty {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str(stringify!($Ty))
            }
        })+
    };
}
pub(crate) use debug_name;

macro_rules! ffi_records {
    (@one $(#[$meta:meta])* [ $( $d:path ),* $(,)? ] pub struct $Name:ident {
        $( $(#[$fmeta:meta])* $field:ident : $ty:ty ),* $(,)?
    }) => {
        $(#[$meta])*
        #[derive(Debug, $( $d, )* uniffi::Record)]
        #[allow(missing_docs, reason = "record fields mirror the core or wire contract")]
        pub struct $Name { $( $(#[$fmeta])* pub $field: $ty, )* }
    };
    (@one $(#[$meta:meta])* pub struct $Name:ident {
        $( $(#[$fmeta:meta])* $field:ident : $ty:ty ),* $(,)?
    }) => {
        $(#[$meta])*
        #[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
        #[allow(missing_docs, reason = "record fields mirror the core or wire contract")]
        pub struct $Name { $( $(#[$fmeta])* pub $field: $ty, )* }
    };
    ($(
        $(#[$meta:meta])* $( [ $( $d:path ),* $(,)? ] )?
        pub struct $Name:ident { $( $(#[$fmeta:meta])* $field:ident : $ty:ty ),* $(,)? }
    )+) => {
        $($crate::macros::ffi_records!(@one $(#[$meta])* $( [ $( $d ),* ] )? pub struct $Name {
            $( $(#[$fmeta])* $field: $ty ),*
        });)+
    };
}
pub(crate) use ffi_records;

macro_rules! ffi_enums {
    (@one $(#[$meta:meta])* [ $( $d:path ),* $(,)? ] pub enum $Name:ident { $($body:tt)* }) => {
        $(#[$meta])*
        #[derive(Debug, $( $d, )* uniffi::Enum)]
        #[allow(missing_docs, reason = "variants mirror the core or wire contract")]
        pub enum $Name { $($body)* }
    };
    (@one $(#[$meta:meta])* pub enum $Name:ident { $($body:tt)* }) => {
        $(#[$meta])*
        #[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
        #[allow(missing_docs, reason = "variants mirror the core or wire contract")]
        pub enum $Name { $($body)* }
    };
    ($(
        $(#[$meta:meta])* $( [ $( $d:path ),* $(,)? ] )?
        pub enum $Name:ident { $($body:tt)* }
    )+) => {
        $($crate::macros::ffi_enums!(@one $(#[$meta])* $( [ $( $d ),* ] )? pub enum $Name { $($body)* });)+
    };
}
pub(crate) use ffi_enums;

macro_rules! map_struct {
    (
        $src:ident => $( $dst:ident )::+ {
            $( same: [ $($same:ident),* $(,)? ] $(,)? )?
            $( into: [ $($into:ident),* $(,)? ] $(,)? )?
            $( opt_into: [ $($opt:ident),* $(,)? ] $(,)? )?
            $( vec_into: [ $($vec:ident),* $(,)? ] $(,)? )?
            $( set: { $($k:ident : $v:expr),* $(,)? } $(,)? )?
        }
    ) => {
        $( $dst )::+ {
            $( $( $same: $src.$same, )* )?
            $( $( $into: $src.$into.into(), )* )?
            $( $( $opt: $crate::macros::map_opt($src.$opt), )* )?
            $( $( $vec: $crate::macros::map_vec($src.$vec), )* )?
            $( $( $k: $v, )* )?
        }
    };
}
pub(crate) use map_struct;

macro_rules! struct_from {
    (@build $default:ident $override:ident => Self { $($body:tt)* }) => {
        $crate::macros::map_struct!($override => Self { $($body)* })
    };
    (@build $default:ident => Self { $($body:tt)* }) => {
        $crate::macros::map_struct!($default => Self { $($body)* })
    };
    (
        $Src:path => $Dst:path {
            $( same: [ $($same:ident),* $(,)? ] $(,)? )?
            $( into: [ $($into:ident),* $(,)? ] $(,)? )?
            $( opt_into: [ $($opt:ident),* $(,)? ] $(,)? )?
            $( vec_into: [ $($vec:ident),* $(,)? ] $(,)? )?
            $( pre($p:ident): { $($pk:ident : $pv:expr),* $(,)? } $(,)? )?
            $( set($s:ident): { $($k:ident : $v:expr),* $(,)? } $(,)? )?
        }
    ) => {
        impl From<$Src> for $Dst {
            fn from(value: $Src) -> Self {
                $( let $p = &value; )?
                $( $( let $pk = $pv; )* )?
                $( let $s = value; )?
                $crate::macros::struct_from!(@build value $( $s )? => Self {
                    $( same: [ $($same),* ], )?
                    $( into: [ $($into),* ], )?
                    $( opt_into: [ $($opt),* ], )?
                    $( vec_into: [ $($vec),* ], )?
                    set: { $( $( $pk: $pk, )* )? $( $( $k: $v, )* )? },
                })
            }
        }
    };
}
pub(crate) use struct_from;

macro_rules! bidi_struct_from {
    (
        $A:path, $B:path {
            $( same: [ $($same:ident),* $(,)? ], )?
            $( into: [ $($into:ident),* $(,)? ], )?
            $( opt_into: [ $($opt:ident),* $(,)? ], )?
            $( vec_into: [ $($vec:ident),* $(,)? ], )?
            $( pre_b($pb:ident): { $($pkb:ident : $pvb:expr),* $(,)? }, )?
            $( to_b($sb:ident): { $($kb:ident : $vb:expr),* $(,)? }, )?
            $( pre_a($pa:ident): { $($pka:ident : $pva:expr),* $(,)? }, )?
            $( to_a($sa:ident): { $($ka:ident : $va:expr),* $(,)? }, )?
        }
    ) => {
        $crate::macros::struct_from!($A => $B {
            $( same: [ $($same),* ], )?
            $( into: [ $($into),* ], )?
            $( opt_into: [ $($opt),* ], )?
            $( vec_into: [ $($vec),* ], )?
            $( pre($pb): { $($pkb: $pvb),* }, )?
            $( set($sb): { $($kb: $vb),* }, )?
        });
        $crate::macros::struct_from!($B => $A {
            $( same: [ $($same),* ], )?
            $( into: [ $($into),* ], )?
            $( opt_into: [ $($opt),* ], )?
            $( vec_into: [ $($vec),* ], )?
            $( pre($pa): { $($pka: $pva),* }, )?
            $( set($sa): { $($ka: $va),* }, )?
        });
    };
}
pub(crate) use bidi_struct_from;

macro_rules! mirror_enum {
    ($(#[$meta:meta])* pub enum $Name:ident => $Wire:path { $( $V:ident ),+ $(,)? }) => {
        $(#[$meta])*
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
        #[allow(missing_docs, reason = "each variant mirrors the protocol enum of the same name")]
        pub enum $Name { $( $V, )+ }
        impl From<$Name> for $Wire {
            fn from(value: $Name) -> Self { match value { $( $Name::$V => Self::$V, )+ } }
        }
    };
    ($(#[$meta:meta])* pub enum $Name:ident <= $Wire:path { $( $V:ident ),+ $(,)? ; fallback: $Fb:ident }) => {
        $(#[$meta])*
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
        #[allow(missing_docs, reason = "each variant mirrors the protocol enum of the same name")]
        pub enum $Name { $( $V, )+ }
        impl From<$Wire> for $Name {
            fn from(value: $Wire) -> Self {
                use $Wire as Src;
                match value { $( Src::$V => Self::$V, )+ Src::Unknown { .. } => Self::$Fb }
            }
        }
    };
    ($(#[$meta:meta])* pub enum $Name:ident <=> $Wire:path { $( $V:ident ),+ $(,)? ; fallback: $Fb:ident }) => {
        $crate::macros::mirror_enum! { $(#[$meta])* pub enum $Name => $Wire { $( $V ),+ } }
        impl From<$Wire> for $Name {
            fn from(value: $Wire) -> Self {
                use $Wire as Src;
                match value { $( Src::$V => Self::$V, )+ Src::Unknown { .. } => Self::$Fb }
            }
        }
    };
}
pub(crate) use mirror_enum;

macro_rules! export_fns {
    () => {};
    ($(#[$meta:meta])* const fn $name:ident($($arg:ident : $ty:ty),* $(,)?) -> $ret:ty => $body:expr; $($rest:tt)*) => {
        $(#[$meta])* #[uniffi::export] pub const fn $name($($arg: $ty),*) -> $ret { $body }
        $crate::macros::export_fns! { $($rest)* }
    };
    ($(#[$meta:meta])* fn $name:ident($($arg:ident : $ty:ty),* $(,)?) -> Result<$ok:ty, $err:ty> => $body:expr; $($rest:tt)*) => {
        $(#[$meta])* #[doc = "\n# Errors\n\nReturns an error when the input or operation fails."]
        #[uniffi::export] pub fn $name($($arg: $ty),*) -> Result<$ok, $err> { $body }
        $crate::macros::export_fns! { $($rest)* }
    };
    ($(#[$meta:meta])* fn $name:ident($($arg:ident : $ty:ty),* $(,)?) -> $ret:ty => $body:expr; $($rest:tt)*) => {
        $(#[$meta])* #[uniffi::export] pub fn $name($($arg: $ty),*) -> $ret { $body }
        $crate::macros::export_fns! { $($rest)* }
    };
}
pub(crate) use export_fns;

macro_rules! session_methods {
    (@pass $a:ident) => { $a };
    (@pass $a:ident r) => { &$a };
    (@pass $a:ident d) => { $a.as_deref() };
    (@pass $a:ident a) => { $a.as_ref() };
    (@pass $a:ident i) => { $a.into() };
    (@pass $a:ident ri) => { &$a.into() };
    (@call $this:ident $name:ident ($($a:expr),*)) => { $this.sessions().$name($($a),*) };
    (@call $this:ident $name:ident $target:ident ($($a:expr),*)) => { $this.sessions().$target($($a),*) };
    (@finish ($res:expr)) => { $res.map_err(crate::errors::CoreError::from) };
    (@finish ($res:expr) into) => { $res.map(Into::into).map_err(crate::errors::CoreError::from) };
    (@finish ($res:expr) vec) => { $res.map($crate::macros::map_vec).map_err(crate::errors::CoreError::from) };
    (@finish ($res:expr) opt) => { $res.map($crate::macros::map_opt).map_err(crate::errors::CoreError::from) };
    (@finish ($res:expr) unit) => { $res.map(|_| ()).map_err(crate::errors::CoreError::from) };
    (@finish ($res:expr) err($err:expr)) => { $res.map_err($err) };
    (@finish ($res:expr) err($err:expr) into) => { $res.map(Into::into).map_err($err) };
    (@finish ($res:expr) err($err:expr) vec) => { $res.map($crate::macros::map_vec).map_err($err) };
    (@finish ($res:expr) err($err:expr) opt) => { $res.map($crate::macros::map_opt).map_err($err) };
    (@munch [$($out:tt)*]) => { #[uniffi::export] impl ClientCore { $($out)* } };
    (@munch [$($out:tt)*] $(#[$m:meta])* fwd $n:ident $(= $t:ident)? ($($a:ident : $ty:ty $(= $p:ident)?),* $(,)?) -> $r:ty => publish $($mode:ident)?; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns [`crate::errors::CoreError`] when the request fails."]
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let res = $crate::macros::session_methods!(@call self $n $($t)? ($($crate::macros::session_methods!(@pass $a $($p)?)),*)).await;
                self.events_published().await;
                $crate::macros::session_methods!(@finish (res) $($mode)?)
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fwd $n:ident $(= $t:ident)? ($($a:ident : $ty:ty $(= $p:ident)?),* $(,)?) -> $r:ty => err($e:expr) $($mode:ident)?; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns [`crate::errors::CoreError`] when the request fails."]
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let res = $crate::macros::session_methods!(@call self $n $($t)? ($($crate::macros::session_methods!(@pass $a $($p)?)),*)).await;
                $crate::macros::session_methods!(@finish (res) err($e) $($mode)?)
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fwd $n:ident $(= $t:ident)? ($($a:ident : $ty:ty $(= $p:ident)?),* $(,)?) -> $r:ty $(=> $mode:ident)?; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns [`crate::errors::CoreError`] when the request fails."]
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let res = $crate::macros::session_methods!(@call self $n $($t)? ($($crate::macros::session_methods!(@pass $a $($p)?)),*)).await;
                $crate::macros::session_methods!(@finish (res) $($mode)?)
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* post $n:ident($($a:ident : $ty:ty),* $(,)?) => $msg:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* pub fn $n(&self, $($a: $ty),*) { self.inner.post($msg); }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> Result<$r:ty, $e:ty> => raw |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns an error when the request fails."]
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, $e> { let $this = self; $b }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> plain $r:ty => raw |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])*
            pub async fn $n(&self, $($a: $ty),*) -> $r { let $this = self; $b }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => raw |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns [`crate::errors::CoreError`] when the request fails."]
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> { let $this = self; $b }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => publish $($mode:ident)? |$this:ident, $s:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns [`crate::errors::CoreError`] when the request fails."]
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let ($this, $s) = (self, self.sessions());
                let res = $b.await;
                self.events_published().await;
                $crate::macros::session_methods!(@finish (res) $($mode)?)
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => err($e:expr) $($mode:ident)? |$s:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns [`crate::errors::CoreError`] when the request fails."]
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let $s = self.sessions();
                let res = $b.await;
                $crate::macros::session_methods!(@finish (res) err($e) $($mode)?)
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => $($mode:ident)? |$s:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns [`crate::errors::CoreError`] when the request fails."]
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let $s = self.sessions();
                let res = $b.await;
                $crate::macros::session_methods!(@finish (res) $($mode)?)
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> Result<$r:ty> => raw |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns [`crate::errors::CoreError`] when the call fails."]
            pub fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> { let $this = self; $b }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> Result<$r:ty> => |$s:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns [`crate::errors::CoreError`] when the call fails."]
            pub fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> { let $s = self.sessions(); $b.map_err(crate::errors::CoreError::from) }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => raw |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* pub fn $n(&self, $($a: $ty),*) -> $r { let $this = self; $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => |$s:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* pub fn $n(&self, $($a: $ty),*) -> $r { let $s = self.sessions(); $b }] $($rest)*);
    };
    ($($item:tt)*) => { $crate::macros::session_methods!(@munch [] $($item)*); };
}
pub(crate) use session_methods;

macro_rules! export_impl {
    (@munch $Ty:ident [$($out:tt)*]) => { #[uniffi::export] impl $Ty { $($out)* } };
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* new fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> Result<$ok:ty, $e:ty> => $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns an error when initialization fails."]
            #[uniffi::constructor] pub fn $n($($a: $ty),*) -> Result<$ok, $e> { $b }
        ] $($rest)*);
    };
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* new fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* #[uniffi::constructor] pub fn $n($($a: $ty),*) -> $r { $b }] $($rest)*);
    };
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> Result<$ok:ty, $e:ty> => |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns an error when the call fails."]
            pub async fn $n(&self, $($a: $ty),*) -> Result<$ok, $e> { let $this = self; $b }
        ] $($rest)*);
    };
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* pub async fn $n(&self, $($a: $ty),*) -> $r { let $this = self; $b }] $($rest)*);
    };
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* const fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* pub const fn $n(&self, $($a: $ty),*) -> $r { let $this = self; $b }] $($rest)*);
    };
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> Result<$ok:ty, $e:ty> => |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* #[doc = "\n# Errors\n\nReturns an error when the call fails."]
            pub fn $n(&self, $($a: $ty),*) -> Result<$ok, $e> { let $this = self; $b }
        ] $($rest)*);
    };
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* pub fn $n(&self, $($a: $ty),*) -> $r { let $this = self; $b }] $($rest)*);
    };
    ($Ty:ident { $($item:tt)* }) => { $crate::macros::export_impl!(@munch $Ty [] $($item)*); };
}
pub(crate) use export_impl;
