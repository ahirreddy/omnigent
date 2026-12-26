//! Publication rights and reactions decoded on pull request comments.

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

const REACTIONS: [&str; 8] = [
    "THUMBS_UP",
    "THUMBS_DOWN",
    "LAUGH",
    "HOORAY",
    "CONFUSED",
    "HEART",
    "ROCKET",
    "EYES",
];

client_records! {
    [Clone, Eq, PartialEq, Hash, Deserialize, Serialize] uniffi("PublishedReaction") pub struct Reaction {
        content: String, count: u64, viewer_reacted: Option<bool>,
    }
    uniffi pub struct CommentPublication {
        number: u64, can_edit: bool, can_delete: bool, can_react: bool, reactions: Vec<Reaction>,
    }
}

impl_fns! {
    CommentPublication {
        pub(super) fn read(object: &Map<String, Value>) -> Option<Self> => {
            let number = object.get("database_id")?.as_u64().filter(|n| (1..=(1_u64 << 53) - 1).contains(n))?;
            let flag = |key| object.get(key).and_then(Value::as_bool) == Some(true);
            let known = object.get("reactions").and_then(|v| serde_json::from_value::<Vec<Reaction>>(v.clone()).ok())
                .filter(|vals| vals.iter().all(|v| REACTIONS.contains(&v.content.as_str()) && v.count > 0));
            let can_react = flag("can_react") && known.as_ref().is_some_and(|vals| vals.iter().all(|v| v.viewer_reacted.is_some()));
            Some(Self {
                number, can_edit: flag("viewer_did_author") && flag("can_update"),
                can_delete: flag("viewer_did_author") && flag("can_delete"), can_react, reactions: known.unwrap_or_default(),
            })
        };
    }
}
