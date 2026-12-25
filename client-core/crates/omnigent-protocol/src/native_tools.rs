//! Provider-native tool items (`native_tool` inner item).

use serde::{Serialize, Serializer};
use serde_json::{Map, Value};

use crate::display;
use crate::error::DecodeError;
use crate::wire_enum::wire_enum;

wire_enum! {
    pub enum NativeToolKind {
        WebSearchCall = "web_search_call", FileSearchCall = "file_search_call",
        CodeInterpreterCall = "code_interpreter_call", ComputerCall = "computer_call",
        ImageGenerationCall = "image_generation_call", McpCall = "mcp_call",
        McpListTools = "mcp_list_tools",
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NativeToolItem {
    pub kind: NativeToolKind,
    pub fields: Map<String, Value>,
}

impl NativeToolItem {
    pub fn from_fields(fields: Map<String, Value>) -> Result<Self, DecodeError> {
        let Some(Value::String(item_type)) = fields.get("type") else {
            return Err(DecodeError::missing("native tool item", "type"));
        };
        Ok(Self {
            kind: NativeToolKind::parse(item_type),
            fields,
        })
    }

    fn string(&self, key: &str) -> Option<&str> {
        self.fields.get(key).and_then(Value::as_str)
    }
    #[must_use]
    pub fn id(&self) -> Option<&str> {
        self.string("id")
    }
    #[must_use]
    pub fn call_id(&self) -> Option<&str> {
        self.string("call_id")
    }
    #[must_use]
    pub fn status(&self) -> Option<&str> {
        self.string("status")
    }
    #[must_use]
    pub fn name(&self) -> Option<&str> {
        self.string("name")
    }
    #[must_use]
    pub fn server_label(&self) -> Option<&str> {
        self.string("server_label")
    }

    #[must_use]
    pub fn summary_value(&self) -> Option<&Value> {
        let field = |k: &str| self.fields.get(k).filter(|v| !v.is_null());
        let action = |k: &str| self.fields.get("action")?.get(k).filter(|v| !v.is_null());
        match self.kind {
            NativeToolKind::WebSearchCall => action("query")
                .or_else(|| action("url"))
                .or_else(|| action("pattern")),
            NativeToolKind::FileSearchCall => field("queries"),
            NativeToolKind::CodeInterpreterCall => field("code"),
            NativeToolKind::ComputerCall => field("action"),
            NativeToolKind::ImageGenerationCall => {
                field("revised_prompt").or_else(|| field("prompt"))
            }
            NativeToolKind::McpCall => field("arguments").or_else(|| field("server_label")),
            NativeToolKind::McpListTools => field("server_label"),
            NativeToolKind::Unknown { .. } => None,
        }
    }

    #[must_use]
    pub fn safe_summary(&self) -> Option<String> {
        self.summary_value().map(display::safe_display_text)
    }

    #[must_use]
    pub fn safe_detail(&self) -> String {
        let mut fields = self.fields.clone();
        if self.kind == NativeToolKind::ImageGenerationCall {
            fields.remove("result");
        }
        display::safe_display_text(&Value::Object(fields))
    }

    #[must_use]
    pub fn has_generated_image(&self) -> bool {
        self.kind == NativeToolKind::ImageGenerationCall
            && match self.fields.get("result") {
                None | Some(Value::Null) => false,
                Some(Value::String(r)) => !r.is_empty(),
                Some(_) => true,
            }
    }
}

impl Serialize for NativeToolItem {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        self.fields.serialize(serializer)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn identity_unknown_summary_and_generated_image() {
        let item = |v: Value| NativeToolItem::from_fields(v.as_object().unwrap().clone()).unwrap();
        let mcp = item(json!({"type": "mcp_call", "id": "m1", "server_label": "docs"}));
        assert_eq!((mcp.id(), mcp.server_label()), (Some("m1"), Some("docs")));
        assert_eq!(
            item(json!({"type": "brand_new", "code": "x"})).summary_value(),
            None
        );
        let img = |r: Value| {
            item(json!({"type": "image_generation_call", "result": r})).has_generated_image()
        };
        assert!(
            img(json!("data")) && img(json!({"url": "x"})) && !img(json!("")) && !img(Value::Null)
        );
    }
}
