//! Crate-internal macros and conversion helpers for the `UniFFI` surface.

use std::collections::BTreeMap;

pub(crate) fn map_vec<T, U: From<T>>(items: Vec<T>) -> Vec<U> {
    items.into_iter().map(Into::into).collect()
}

pub(crate) fn map_opt<T, U: From<T>>(value: Option<T>) -> Option<U> {
    value.map(Into::into)
}

pub(crate) fn u32_of(value: usize) -> u32 {
    u32::try_from(value).unwrap_or(u32::MAX)
}

pub(crate) fn u64_of(value: usize) -> u64 {
    u64::try_from(value).unwrap_or(u64::MAX)
}

pub(crate) fn usize_of(value: u64) -> usize {
    usize::try_from(value).unwrap_or(usize::MAX)
}

pub(crate) fn to_entries<K, V, E>(map: BTreeMap<K, V>, f: impl Fn(K, V) -> E) -> Vec<E> {
    map.into_iter().map(|(k, v)| f(k, v)).collect()
}

pub(crate) fn from_entries<K: Ord, V, E>(items: Vec<E>, f: impl Fn(E) -> (K, V)) -> BTreeMap<K, V> {
    items.into_iter().map(f).collect()
}

pub(crate) type StrMap<V> = BTreeMap<String, V>;

macro_rules! entry_pairs {
    (@build $Entry:ident $k:ident $v:ident) => { $Entry { $k, $v } };
    (@build $Entry:ident $k:ident $v:ident into) => { $Entry { $k, $v: $v.into() } };
    (@from $e:ident $v:ident) => { $e.$v };
    (@from $e:ident $v:ident into) => { $e.$v.into() };
    ($( $vis:vis ($to:ident, $from:ident) : $Val:ty => $Entry:ident { $k:ident, $v:ident $(, $conv:ident)? }; )+) => {
        $(
            $vis fn $to(map: $crate::macros::StrMap<$Val>) -> Vec<$Entry> {
                $crate::macros::to_entries(map, |$k, $v| $crate::macros::entry_pairs!(@build $Entry $k $v $($conv)?))
            }
            $vis fn $from(items: Vec<$Entry>) -> $crate::macros::StrMap<$Val> {
                $crate::macros::from_entries(items, |e| (e.$k, $crate::macros::entry_pairs!(@from e $v $($conv)?)))
            }
        )+
    };
}
pub(crate) use entry_pairs;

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
    (@fields [$(#[$m:meta])*] [$($d:path),*] $N:ident [$($out:tt)*]) => {
        $(#[$m])*
        #[derive(Debug, $($d,)* uniffi::Record)]
        pub struct $N { $($out)* }
    };
    (@fields $m:tt $d:tt $N:ident [$($out:tt)*] ? $f:ident : $t:ty $(, $($rest:tt)*)?) => {
        $crate::macros::ffi_records!(@fields $m $d $N [$($out)* #[uniffi(default)] pub $f: $t,] $($($rest)*)?);
    };
    (@fields $m:tt $d:tt $N:ident [$($out:tt)*] $(#[$fm:meta])* $f:ident : $t:ty $(, $($rest:tt)*)?) => {
        $crate::macros::ffi_records!(@fields $m $d $N [$($out)* $(#[$fm])* pub $f: $t,] $($($rest)*)?);
    };
    (@one $(#[$m:meta])* [$($d:path),* $(,)?] $N:ident { $($body:tt)* }) => {
        $crate::macros::ffi_records!(@fields [$(#[$m])*] [$($d),*] $N [] $($body)*);
    };
    (@one $(#[$m:meta])* $N:ident { $($body:tt)* }) => {
        $crate::macros::ffi_records!(@fields [$(#[$m])*] [Clone, PartialEq, Eq, Hash] $N [] $($body)*);
    };
    ($( $(#[$m:meta])* $([$($d:path),* $(,)?])? pub struct $N:ident { $($body:tt)* } )+) => {
        $($crate::macros::ffi_records!(@one $(#[$m])* $([$($d),*])? $N { $($body)* });)+
    };
}
pub(crate) use ffi_records;

macro_rules! ffi_enums {
    (@one $(#[$m:meta])* [$($d:path),* $(,)?] $N:ident { $($body:tt)* }) => {
        $(#[$m])* #[derive(Debug, $($d,)* uniffi::Enum)] pub enum $N { $($body)* }
    };
    (@one $(#[$m:meta])* $N:ident { $($body:tt)* }) => {
        $crate::macros::ffi_enums!(@one $(#[$m])* [Clone, PartialEq, Eq] $N { $($body)* });
    };
    ($( $(#[$m:meta])* $([$($d:path),* $(,)?])? pub enum $N:ident { $($body:tt)* } )+) => {
        $($crate::macros::ffi_enums!(@one $(#[$m])* $([$($d),*])? $N { $($body)* });)+
    };
}
pub(crate) use ffi_enums;

macro_rules! map_struct {
    (
        $src:ident => $($dst:ident)::+ {
            $( same: [$($same:ident),* $(,)?] $(,)? )?
            $( clone: [$($cl:ident),* $(,)?] $(,)? )?
            $( into: [$($into:ident),* $(,)?] $(,)? )?
            $( opt_into: [$($opt:ident),* $(,)?] $(,)? )?
            $( vec_into: [$($vec:ident),* $(,)?] $(,)? )?
            $( vars: [$($var:ident),* $(,)?] $(,)? )?
            $( set: { $($k:ident : $v:expr),* $(,)? } $(,)? )?
            $( rest: $rest:expr $(,)? )?
        }
    ) => {
        $($dst)::+ {
            $( $( $same: $src.$same, )* )?
            $( $( $cl: $src.$cl.clone(), )* )?
            $( $( $into: $src.$into.into(), )* )?
            $( $( $opt: $crate::macros::map_opt($src.$opt), )* )?
            $( $( $vec: $crate::macros::map_vec($src.$vec), )* )?
            $( $( $var, )* )?
            $( $( $k: $v, )* )?
            $( ..$rest )?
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
        $Src:ty => $Dst:path {
            $( same: [$($same:ident),* $(,)?] $(,)? )?
            $( clone: [$($cl:ident),* $(,)?] $(,)? )?
            $( into: [$($into:ident),* $(,)?] $(,)? )?
            $( opt_into: [$($opt:ident),* $(,)?] $(,)? )?
            $( vec_into: [$($vec:ident),* $(,)?] $(,)? )?
            $( pre($p:ident): { $($pk:ident : $pv:expr),* $(,)? } $(,)? )?
            $( set($s:ident): { $($k:ident : $v:expr),* $(,)? } $(,)? )?
            $( rest: $rest:expr $(,)? )?
        }
    ) => {
        impl From<$Src> for $Dst {
            fn from(value: $Src) -> Self {
                $( let $p = &value; )?
                $( $( let $pk = $pv; )* )?
                $( let $s = value; )?
                $crate::macros::struct_from!(@build value $($s)? => Self {
                    $( same: [$($same),*], )? $( clone: [$($cl),*], )? $( into: [$($into),*], )?
                    $( opt_into: [$($opt),*], )? $( vec_into: [$($vec),*], )?
                    vars: [ $( $( $pk, )* )? ],
                    set: { $( $( $k: $v, )* )? },
                    $( rest: $rest, )?
                })
            }
        }
    };
}
pub(crate) use struct_from;

macro_rules! bidi_struct_from {
    (
        $A:path, $B:path {
            $( same: [$($same:ident),* $(,)?], )?
            $( into: [$($into:ident),* $(,)?], )?
            $( opt_into: [$($opt:ident),* $(,)?], )?
            $( vec_into: [$($vec:ident),* $(,)?], )?
            $( pre_b($pb:ident): { $($pkb:ident : $pvb:expr),* $(,)? }, )?
            $( to_b($sb:ident): { $($kb:ident : $vb:expr),* $(,)? }, )?
            $( pre_a($pa:ident): { $($pka:ident : $pva:expr),* $(,)? }, )?
            $( to_a($sa:ident): { $($ka:ident : $va:expr),* $(,)? }, )?
        }
    ) => {
        $crate::macros::struct_from!($A => $B {
            $( same: [$($same),*], )? $( into: [$($into),*], )?
            $( opt_into: [$($opt),*], )? $( vec_into: [$($vec),*], )?
            $( pre($pb): { $($pkb: $pvb),* }, )? $( set($sb): { $($kb: $vb),* }, )?
        });
        $crate::macros::struct_from!($B => $A {
            $( same: [$($same),*], )? $( into: [$($into),*], )?
            $( opt_into: [$($opt),*], )? $( vec_into: [$($vec),*], )?
            $( pre($pa): { $($pka: $pva),* }, )? $( set($sa): { $($ka: $va),* }, )?
        });
    };
}
pub(crate) use bidi_struct_from;

macro_rules! enum_from {
    ($Src:path => $Dst:path {
        unit: [$($u:ident),* $(,)?] $(, $arm:pat $(if $g:expr)? => $body:expr)* $(,)?
    }) => {
        impl From<$Src> for $Dst {
            fn from(value: $Src) -> Self {
                use $Src as S;
                match value {
                    $( S::$u => Self::$u, )*
                    $( $arm $(if $g)? => $body, )*
                }
            }
        }
    };
    ($Src:path => $Dst:path {
        $( $arm:pat $(if $g:expr)? => $body:expr ),* $(,)?
    }) => {
        impl From<$Src> for $Dst {
            fn from(value: $Src) -> Self {
                use $Src as S;
                match value {
                    $( $arm $(if $g)? => $body, )*
                }
            }
        }
    };
}
pub(crate) use enum_from;

macro_rules! mirror_enum {
    () => {};
    ($(#[$m:meta])* pub enum $N:ident => $W:path { $($V:ident),+ $(,)? } $($rest:tt)*) => {
        $(#[$m])* #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)] pub enum $N { $($V,)+ }
        impl From<$N> for $W {
            fn from(value: $N) -> Self { match value { $($N::$V => Self::$V,)+ } }
        }
        $crate::macros::mirror_enum! { $($rest)* }
    };
    ($(#[$m:meta])* pub enum $N:ident <= $W:path { $($V:ident),+ $(,)?; fallback: $Fb:ident } $($rest:tt)*) => {
        $(#[$m])* #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)] pub enum $N { $($V,)+ }
        impl From<$W> for $N {
            fn from(value: $W) -> Self {
                use $W as Src;
                match value { $(Src::$V => Self::$V,)+ Src::Unknown { .. } => Self::$Fb }
            }
        }
        $crate::macros::mirror_enum! { $($rest)* }
    };
    ($(#[$m:meta])* pub enum $N:ident <=> $W:path { $($V:ident),+ $(,)?; fallback: $Fb:ident } $($rest:tt)*) => {
        $crate::macros::mirror_enum! { $(#[$m])* pub enum $N => $W { $($V),+ } }
        impl From<$W> for $N {
            fn from(value: $W) -> Self {
                use $W as Src;
                match value { $(Src::$V => Self::$V,)+ Src::Unknown { .. } => Self::$Fb }
            }
        }
        $crate::macros::mirror_enum! { $($rest)* }
    };
}
pub(crate) use mirror_enum;

macro_rules! export_fns {
    () => {};
    ($(#[$m:meta])* const fn $n:ident($($a:ident : $t:ty),* $(,)?) -> $r:ty => $b:expr; $($rest:tt)*) => {
        $(#[$m])* #[uniffi::export] pub const fn $n($($a: $t),*) -> $r { $b }
        $crate::macros::export_fns! { $($rest)* }
    };
    ($(#[$m:meta])* fn $n:ident($($a:ident : $t:ty),* $(,)?) -> $r:ty => $b:expr; $($rest:tt)*) => {
        $(#[$m])* #[uniffi::export] pub fn $n($($a: $t),*) -> $r { $b }
        $crate::macros::export_fns! { $($rest)* }
    };
}
pub(crate) use export_fns;

macro_rules! session_methods {
    (@pass $a:ident) => { $a };
    (@pass $a:ident r) => { &$a };
    (@pass $a:ident d) => { $a.as_deref() };
    (@pass $a:ident a) => { $a.as_ref() };
    (@call $this:ident $name:ident ($($a:expr),*)) => { $this.sessions().$name($($a),*) };
    (@call $this:ident $name:ident $target:ident ($($a:expr),*)) => { $this.sessions().$target($($a),*) };
    (@map ($res:expr)) => { $res };
    (@map ($res:expr) into) => { $res.map(Into::into) };
    (@map ($res:expr) vec) => { $res.map($crate::macros::map_vec) };
    (@map ($res:expr) opt) => { $res.map($crate::macros::map_opt) };
    (@map ($res:expr) unit) => { $res.map(|_| ()) };
    (@err ($res:expr)) => { $res.map_err(crate::errors::CoreError::from) };
    (@err ($res:expr) $err:expr) => { $res.map_err($err) };
    (@munch [$($out:tt)*]) => { #[uniffi::export] impl ClientCore { $($out)* } };
    (@munch [$($out:tt)*] $(#[$m:meta])* fwd $n:ident $(= $t:ident)? ($($a:ident : $ty:ty $(= $p:ident)?),* $(,)?) -> $r:ty => publish err($e:expr) $($mode:ident)?; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])*
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let res = $crate::macros::session_methods!(@call self $n $($t)? ($($crate::macros::session_methods!(@pass $a $($p)?)),*)).await;
                self.events_published().await;
                $crate::macros::session_methods!(@err ($crate::macros::session_methods!(@map (res) $($mode)?)) $e)
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fwd $n:ident $(= $t:ident)? ($($a:ident : $ty:ty $(= $p:ident)?),* $(,)?) -> $r:ty => publish $($mode:ident)?; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])*
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let res = $crate::macros::session_methods!(@call self $n $($t)? ($($crate::macros::session_methods!(@pass $a $($p)?)),*)).await;
                self.events_published().await;
                $crate::macros::session_methods!(@err ($crate::macros::session_methods!(@map (res) $($mode)?)))
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fwd $n:ident $(= $t:ident)? ($($a:ident : $ty:ty $(= $p:ident)?),* $(,)?) -> $r:ty => err($e:expr) $($mode:ident)?; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])*
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let res = $crate::macros::session_methods!(@call self $n $($t)? ($($crate::macros::session_methods!(@pass $a $($p)?)),*)).await;
                $crate::macros::session_methods!(@err ($crate::macros::session_methods!(@map (res) $($mode)?)) $e)
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fwd $n:ident $(= $t:ident)? ($($a:ident : $ty:ty $(= $p:ident)?),* $(,)?) -> $r:ty => $($mode:ident)?; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])*
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let res = $crate::macros::session_methods!(@call self $n $($t)? ($($crate::macros::session_methods!(@pass $a $($p)?)),*)).await;
                $crate::macros::session_methods!(@err ($crate::macros::session_methods!(@map (res) $($mode)?)))
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fwd $n:ident $(= $t:ident)? ($($a:ident : $ty:ty $(= $p:ident)?),* $(,)?) -> $r:ty; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])*
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let res = $crate::macros::session_methods!(@call self $n $($t)? ($($crate::macros::session_methods!(@pass $a $($p)?)),*)).await;
                $crate::macros::session_methods!(@err (res))
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* post $n:ident($($a:ident : $ty:ty),* $(,)?) => $msg:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* pub fn $n(&self, $($a: $ty),*) { self.inner.post($msg); }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> Result<$r:ty, $e:ty> => raw |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* pub async fn $n(&self, $($a: $ty),*) -> Result<$r, $e> { let $this = self; $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> plain $r:ty => raw |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* pub async fn $n(&self, $($a: $ty),*) -> $r { let $this = self; $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => raw |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> { let $this = self; $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => publish $($mode:ident)? |$this:ident, $s:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])*
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let ($this, $s) = (self, self.sessions());
                let res = $b.await;
                self.events_published().await;
                $crate::macros::session_methods!(@err ($crate::macros::session_methods!(@map (res) $($mode)?)))
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => err($e:expr) $($mode:ident)? |$s:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])*
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let $s = self.sessions();
                let res = $b.await;
                $crate::macros::session_methods!(@err ($crate::macros::session_methods!(@map (res) $($mode)?)) $e)
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> $r:ty => $($mode:ident)? |$s:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])*
            pub async fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> {
                let $s = self.sessions();
                let res = $b.await;
                $crate::macros::session_methods!(@err ($crate::macros::session_methods!(@map (res) $($mode)?)))
            }
        ] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> Result<$r:ty> => raw |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* pub fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> { let $this = self; $b }] $($rest)*);
    };
    (@munch [$($out:tt)*] $(#[$m:meta])* fn $n:ident($($a:ident : $ty:ty),* $(,)?) -> Result<$r:ty> => |$s:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::session_methods!(@munch [$($out)* $(#[$m])* pub fn $n(&self, $($a: $ty),*) -> Result<$r, crate::errors::CoreError> { let $s = self.sessions(); $b.map_err(crate::errors::CoreError::from) }] $($rest)*);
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
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* new fn $n:ident($($a:ident : $t:ty),* $(,)?) -> $r:ty => $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* #[uniffi::constructor] pub fn $n($($a: $t),*) -> $r { $b }] $($rest)*);
    };
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* async fn $n:ident($($a:ident : $t:ty),* $(,)?) -> $r:ty => |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* pub async fn $n(&self, $($a: $t),*) -> $r { let $this = self; $b }] $($rest)*);
    };
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* const fn $n:ident($($a:ident : $t:ty),* $(,)?) -> $r:ty => |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* pub const fn $n(&self, $($a: $t),*) -> $r { let $this = self; $b }] $($rest)*);
    };
    (@munch $Ty:ident [$($out:tt)*] $(#[$m:meta])* fn $n:ident($($a:ident : $t:ty),* $(,)?) -> $r:ty => |$this:ident| $b:expr; $($rest:tt)*) => {
        $crate::macros::export_impl!(@munch $Ty [$($out)* $(#[$m])* pub fn $n(&self, $($a: $t),*) -> $r { let $this = self; $b }] $($rest)*);
    };
    ($Ty:ident { $($item:tt)* }) => { $crate::macros::export_impl!(@munch $Ty [] $($item)*); };
}
pub(crate) use export_impl;
