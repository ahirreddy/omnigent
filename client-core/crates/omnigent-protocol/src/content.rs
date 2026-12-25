//! Message content blocks (`MessageData.content`, pending inputs).

use serde::ser::SerializeMap;
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use serde_json::{Map, Value};

use crate::display;
use crate::error::DecodeError;
use crate::wire_enum::{eq_structs, wire_enum};

wire_enum! {
    pub enum TextPartKind {
        InputText = "input_text", OutputText = "output_text", Text = "text", Refusal = "refusal",
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AttachmentKind {
    Image,
    File,
    Audio,
    Video,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ContentPart {
    Text { kind: TextPartKind, text: String },
    Attachment(AttachmentPart),
    Private { part_type: String },
    Unknown { part_type: String, detail: String },
}

eq_structs! {
    pub struct AttachmentPart {
        #[serde(rename = "type")] part_type: String,
        req kind: AttachmentKind,
        opt { file_id: String, url: String, filename: String, mime_type: String },
        #[serde(default, skip_serializing_if = "crate::field::is_false")] embedded: bool,
    }
}

impl AttachmentPart {
    #[must_use]
    pub fn reference(&self) -> Option<&str> {
        self.file_id.as_deref().or(self.url.as_deref())
    }
}

const ATTACHMENT_TYPES: &[&str] = &[
    "input_image",
    "output_image",
    "image",
    "image_url",
    "input_file",
    "output_file",
    "file",
    "input_audio",
    "output_audio",
    "audio",
    "input_video",
    "output_video",
    "video",
];

impl ContentPart {
    pub fn from_value(value: Value) -> Result<Self, DecodeError> {
        let Value::Object(fields) = value else {
            return Err(DecodeError::NotAnObject {
                context: "content block".to_owned(),
            });
        };
        let Some(Value::String(part_type)) = fields.get("type") else {
            return Err(DecodeError::missing("content block", "type"));
        };
        let part_type = part_type.clone();
        if display::is_hidden_object(&fields)
            || display::is_private_content_type(&part_type)
            || fields.get("private") == Some(&Value::Bool(true))
        {
            return Ok(Self::Private { part_type });
        }
        let kind = TextPartKind::parse(&part_type);
        if !kind.is_unknown() {
            let key = if kind == TextPartKind::Refusal {
                "refusal"
            } else {
                "text"
            };
            let Some(Value::String(text)) = fields.get(key) else {
                return Err(DecodeError::missing(format!("`{part_type}` block"), key));
            };
            return Ok(Self::Text {
                kind,
                text: text.clone(),
            });
        }
        if ATTACHMENT_TYPES.contains(&part_type.as_str()) {
            return Ok(Self::Attachment(attachment(part_type, &fields)));
        }
        let detail = display::safe_display_text(&Value::Object(fields));
        Ok(Self::Unknown { part_type, detail })
    }

    #[must_use]
    pub fn text(&self) -> Option<&str> {
        match self {
            Self::Text { text, .. } => Some(text),
            Self::Attachment(_) | Self::Private { .. } | Self::Unknown { .. } => None,
        }
    }

    #[must_use]
    pub fn part_type(&self) -> &str {
        match self {
            Self::Text { kind, .. } => kind.as_str(),
            Self::Attachment(part) => &part.part_type,
            Self::Private { part_type } | Self::Unknown { part_type, .. } => part_type,
        }
    }
}

fn attachment(part_type: String, fields: &Map<String, Value>) -> AttachmentPart {
    let kind = if part_type.contains("image") {
        AttachmentKind::Image
    } else if part_type.contains("audio") {
        AttachmentKind::Audio
    } else if part_type.contains("video") {
        AttachmentKind::Video
    } else {
        AttachmentKind::File
    };
    let s = |key: &str| fields.get(key).and_then(Value::as_str).map(str::to_owned);
    let source = fields.get("source").and_then(Value::as_object);
    let image_url = fields.get("image_url");
    let raw_url = s("file_url")
        .or_else(|| image_url.and_then(Value::as_str).map(str::to_owned))
        .or_else(|| image_url?.get("url")?.as_str().map(str::to_owned))
        .or_else(|| s("url"))
        .or_else(|| source?.get("url")?.as_str().map(str::to_owned));
    let present = |v: Option<&Value>| v.is_some_and(|v| !v.is_null());
    let embedded = raw_url
        .as_deref()
        .is_some_and(|u| u.to_lowercase().starts_with("data:"))
        || present(fields.get("file_data"))
        || present(fields.get("data"))
        || present(source.and_then(|src| src.get("data")))
        || fields.get("embedded") == Some(&Value::Bool(true));
    AttachmentPart {
        part_type,
        kind,
        file_id: s("file_id"),
        url: (!embedded).then_some(raw_url).flatten(),
        filename: s("filename").or_else(|| s("name")),
        mime_type: s("mime_type")
            .or_else(|| s("media_type"))
            .or_else(|| source?.get("media_type")?.as_str().map(str::to_owned)),
        embedded,
    }
}

impl Serialize for ContentPart {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        fn pair<S: Serializer, V: Serialize>(
            s: S,
            t: &str,
            k: &str,
            v: &V,
        ) -> Result<S::Ok, S::Error> {
            let mut map = s.serialize_map(Some(2))?;
            map.serialize_entry("type", t)?;
            map.serialize_entry(k, v)?;
            map.end()
        }
        match self {
            Self::Text { kind, text } => pair(
                serializer,
                kind.as_str(),
                if *kind == TextPartKind::Refusal {
                    "refusal"
                } else {
                    "text"
                },
                text,
            ),
            Self::Attachment(part) => part.serialize(serializer),
            Self::Private { part_type } => pair(serializer, part_type, "private", &true),
            Self::Unknown { part_type, detail } => pair(serializer, part_type, "detail", detail),
        }
    }
}

impl<'de> Deserialize<'de> for ContentPart {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        Self::from_value(Value::deserialize(deserializer)?).map_err(serde::de::Error::custom)
    }
}

pub(crate) fn content_parts<'de, D: Deserializer<'de>>(
    deserializer: D,
) -> Result<Vec<ContentPart>, D::Error> {
    match Value::deserialize(deserializer)? {
        Value::String(text) => Ok(vec![ContentPart::Text {
            kind: TextPartKind::Text,
            text,
        }]),
        Value::Array(values) => values
            .into_iter()
            .map(|v| ContentPart::from_value(v).map_err(serde::de::Error::custom))
            .collect(),
        other => Err(serde::de::Error::custom(format!(
            "content must be a list of blocks or a string, not {}",
            json_kind(&other)
        ))),
    }
}

#[must_use]
pub fn visible_text(parts: &[ContentPart]) -> String {
    parts
        .iter()
        .filter_map(ContentPart::text)
        .collect::<Vec<_>>()
        .join("\n")
}

pub(crate) const fn json_kind(value: &Value) -> &'static str {
    match value {
        Value::Null => "null",
        Value::Bool(_) => "a boolean",
        Value::Number(_) => "a number",
        Value::String(_) => "a string",
        Value::Array(_) => "an array",
        Value::Object(_) => "an object",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    fn part(value: Value) -> ContentPart {
        ContentPart::from_value(value).unwrap()
    }

    #[test]
    fn parts_decode_redact_private_blocks_and_extract_references() {
        let text: ContentPart =
            serde_json::from_str(r#"{"type":"output_text","text":"x"}"#).unwrap();
        assert_eq!(text.text(), Some("x"));
        assert_eq!(part(json!({"type": "brand_new"})).part_type(), "brand_new");
        let refusal = part(json!({"type": "refusal", "refusal": "No."}));
        assert_eq!(refusal.text(), Some("No."));
        assert_eq!(serde_json::to_value(&refusal).unwrap()["refusal"], "No.");
        for bad in [
            json!({"type": "output_text"}),
            json!({"text": "x"}),
            json!("bare"),
        ] {
            assert!(ContentPart::from_value(bad).is_err());
        }
        let ContentPart::Attachment(vid) = part(json!({"type": "input_video"})) else {
            panic!("vid")
        };
        assert_eq!(vid.kind, AttachmentKind::Video);
        let raw_img = json!({"type": "image_url", "image_url": {"url": "https://x.test/a.png"}});
        let ContentPart::Attachment(img) = part(raw_img) else {
            panic!("img")
        };
        assert_eq!(img.reference(), Some("https://x.test/a.png"));
        assert!(!img.embedded);
        for raw in [
            json!({"type": "thinking", "thinking": "PRIVATE"}),
            json!({"type": "redacted_thinking", "data": "PRIVATE"}),
            json!({"type": "input_text", "text": "PRIVATE", "is_meta": true}),
        ] {
            let hidden = part(raw);
            assert!(matches!(hidden, ContentPart::Private { .. }));
            assert!(!serde_json::to_string(&hidden).unwrap().contains("PRIVATE"));
        }
    }
}
