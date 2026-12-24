//! Crate-internal macros and small conversion helpers that cut boilerplate across the `UniFFI`
//! surface without changing any exported type or method signature.

/// Maps every item of a `Vec` with `Into::into`.
pub(crate) fn map_vec<T, U: From<T>>(items: Vec<T>) -> Vec<U> {
    items.into_iter().map(Into::into).collect()
}

/// Maps an `Option` value with `Into::into`.
pub(crate) fn map_opt<T, U: From<T>>(value: Option<T>) -> Option<U> {
    value.map(Into::into)
}

/// Constructs `$Dst` from `$src` by listing identical-name fields once, with optional `.into()`,
/// `Option::map(Into::into)`, `map_vec`, and explicit field overrides.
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

/// Implements `From<$A> for $B` and `From<$B> for $A` for record mirrors sharing most fields.
macro_rules! bidi_struct_from {
    (@build $default:ident $override:ident => Self { $($body:tt)* }) => {
        $crate::macros::map_struct!($override => Self { $($body)* })
    };
    (@build $default:ident => Self { $($body:tt)* }) => {
        $crate::macros::map_struct!($default => Self { $($body)* })
    };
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
        impl From<$A> for $B {
            fn from(value: $A) -> Self {
                $( let $pb = &value; )?
                $( $( let $pkb = $pvb; )* )?
                $( let $sb = value; )?
                $crate::macros::bidi_struct_from!(@build value $( $sb )? => Self {
                    $( same: [ $($same),* ], )?
                    $( into: [ $($into),* ], )?
                    $( opt_into: [ $($opt),* ], )?
                    $( vec_into: [ $($vec),* ], )?
                    set: { $( $( $pkb: $pkb, )* )? $( $( $kb: $vb, )* )? },
                })
            }
        }

        impl From<$B> for $A {
            fn from(value: $B) -> Self {
                $( let $pa = &value; )?
                $( $( let $pka = $pva; )* )?
                $( let $sa = value; )?
                $crate::macros::bidi_struct_from!(@build value $( $sa )? => Self {
                    $( same: [ $($same),* ], )?
                    $( into: [ $($into),* ], )?
                    $( opt_into: [ $($opt),* ], )?
                    $( vec_into: [ $($vec),* ], )?
                    set: { $( $( $pka: $pka, )* )? $( $( $ka: $va, )* )? },
                })
            }
        }
    };
}
pub(crate) use bidi_struct_from;

/// Defines a `UniFFI` unit enum and its `From` mapping(s) to/from a wire enum with matching
/// variant names, keeping variant order intact.
macro_rules! mirror_enum {
    (
        $(#[$meta:meta])*
        pub enum $Name:ident => $Wire:path { $( $Variant:ident ),+ $(,)? }
    ) => {
        $(#[$meta])*
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
        #[allow(
            missing_docs,
            reason = "each variant mirrors the protocol enum of the same name"
        )]
        pub enum $Name { $( $Variant, )+ }

        impl From<$Name> for $Wire {
            fn from(value: $Name) -> Self {
                match value {
                    $( $Name::$Variant => Self::$Variant, )+
                }
            }
        }
    };
    (
        $(#[$meta:meta])*
        pub enum $Name:ident <= $Wire:path { $( $Variant:ident ),+ $(,)? ; fallback: $Fallback:ident }
    ) => {
        $(#[$meta])*
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
        #[allow(
            missing_docs,
            reason = "each variant mirrors the protocol enum of the same name"
        )]
        pub enum $Name { $( $Variant, )+ }

        impl From<$Wire> for $Name {
            fn from(value: $Wire) -> Self {
                use $Wire as Src;
                match value {
                    $( Src::$Variant => Self::$Variant, )+
                    Src::Unknown { .. } => Self::$Fallback,
                }
            }
        }
    };
    (
        $(#[$meta:meta])*
        pub enum $Name:ident <=> $Wire:path { $( $Variant:ident ),+ $(,)? ; fallback: $Fallback:ident }
    ) => {
        $crate::macros::mirror_enum! {
            $(#[$meta])*
            pub enum $Name => $Wire { $( $Variant ),+ }
        }

        impl From<$Wire> for $Name {
            fn from(value: $Wire) -> Self {
                use $Wire as Src;
                match value {
                    $( Src::$Variant => Self::$Variant, )+
                    Src::Unknown { .. } => Self::$Fallback,
                }
            }
        }
    };
}
pub(crate) use mirror_enum;

/// Generates a `#[uniffi::export] impl ClientCore` block of concise session-client delegations.
macro_rules! session_methods {
    (@finish ($res:expr)) => {
        $res.map_err(crate::errors::CoreError::from)
    };
    (@finish ($res:expr) into) => {
        $res.map(Into::into).map_err(crate::errors::CoreError::from)
    };
    (@finish ($res:expr) vec) => {
        $res.map($crate::macros::map_vec).map_err(crate::errors::CoreError::from)
    };
    (@finish ($res:expr) opt) => {
        $res.map($crate::macros::map_opt).map_err(crate::errors::CoreError::from)
    };
    (@finish ($res:expr) unit) => {
        $res.map(|_| ()).map_err(crate::errors::CoreError::from)
    };
    (@finish ($res:expr) err($err:expr)) => {
        $res.map_err($err)
    };
    (@finish ($res:expr) err($err:expr) into) => {
        $res.map(Into::into).map_err($err)
    };
    (@finish ($res:expr) err($err:expr) vec) => {
        $res.map($crate::macros::map_vec).map_err($err)
    };
    (@munch [ $( $out:tt )* ]) => {
        #[uniffi::export]
        impl ClientCore {
            $( $out )*
        }
    };
    (@munch [ $( $out:tt )* ]
        $(#[$meta:meta])*
        async fn $name:ident( $($arg:ident : $ty:ty),* $(,)? ) -> $ret:ty
            => publish $( $mode:ident )? |$this:ident, $s:ident| $body:expr;
        $( $rest:tt )*
    ) => {
        $crate::macros::session_methods!(@munch [
            $( $out )*
            $(#[$meta])*
            ///
            /// # Errors
            ///
            /// Returns [`crate::errors::CoreError`] when the request fails.
            pub async fn $name(&self, $($arg: $ty),*) -> Result<$ret, crate::errors::CoreError> {
                let $this = self;
                let $s = self.sessions();
                let result = $body.await;
                self.events_published().await;
                $crate::macros::session_methods!(@finish (result) $( $mode )?)
            }
        ] $( $rest )*);
    };
    (@munch [ $( $out:tt )* ]
        $(#[$meta:meta])*
        async fn $name:ident( $($arg:ident : $ty:ty),* $(,)? ) -> $ret:ty
            => err($err:expr) $( $mode:ident )? |$s:ident| $body:expr;
        $( $rest:tt )*
    ) => {
        $crate::macros::session_methods!(@munch [
            $( $out )*
            $(#[$meta])*
            ///
            /// # Errors
            ///
            /// Returns [`crate::errors::CoreError`] when the request fails.
            pub async fn $name(&self, $($arg: $ty),*) -> Result<$ret, crate::errors::CoreError> {
                let $s = self.sessions();
                let result = $body.await;
                $crate::macros::session_methods!(@finish (result) err($err) $( $mode )?)
            }
        ] $( $rest )*);
    };
    (@munch [ $( $out:tt )* ]
        $(#[$meta:meta])*
        async fn $name:ident( $($arg:ident : $ty:ty),* $(,)? ) -> $ret:ty
            => $( $mode:ident )? |$s:ident| $body:expr;
        $( $rest:tt )*
    ) => {
        $crate::macros::session_methods!(@munch [
            $( $out )*
            $(#[$meta])*
            ///
            /// # Errors
            ///
            /// Returns [`crate::errors::CoreError`] when the request fails.
            pub async fn $name(&self, $($arg: $ty),*) -> Result<$ret, crate::errors::CoreError> {
                let $s = self.sessions();
                let result = $body.await;
                $crate::macros::session_methods!(@finish (result) $( $mode )?)
            }
        ] $( $rest )*);
    };
    (@munch [ $( $out:tt )* ]
        $(#[$meta:meta])*
        fn $name:ident( $($arg:ident : $ty:ty),* $(,)? ) -> Result<$ret:ty>
            => |$s:ident| $body:expr;
        $( $rest:tt )*
    ) => {
        $crate::macros::session_methods!(@munch [
            $( $out )*
            $(#[$meta])*
            ///
            /// # Errors
            ///
            /// Returns [`crate::errors::CoreError`] when the call fails.
            pub fn $name(&self, $($arg: $ty),*) -> Result<$ret, crate::errors::CoreError> {
                let $s = self.sessions();
                $body.map_err(crate::errors::CoreError::from)
            }
        ] $( $rest )*);
    };
    (@munch [ $( $out:tt )* ]
        $(#[$meta:meta])*
        fn $name:ident( $($arg:ident : $ty:ty),* $(,)? ) -> $ret:ty
            => |$s:ident| $body:expr;
        $( $rest:tt )*
    ) => {
        $crate::macros::session_methods!(@munch [
            $( $out )*
            $(#[$meta])*
            pub fn $name(&self, $($arg: $ty),*) -> $ret {
                let $s = self.sessions();
                $body
            }
        ] $( $rest )*);
    };
    ( $( $item:tt )* ) => {
        $crate::macros::session_methods!(@munch [] $( $item )*);
    };
}
pub(crate) use session_methods;
