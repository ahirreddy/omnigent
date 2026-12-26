//! Notification kinds.

use crate::macros::pub_enums;

pub_enums! {
    #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum NotificationKind { Approval, Completed, Failed }
}
