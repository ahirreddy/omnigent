//! The attach WebSocket wire format.

use base64::Engine;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Map, Value};

use crate::macros::pub_enums;
use crate::realtime::SocketMessage;

/// Largest clipboard payload accepted, in decoded bytes.
pub const MAX_CLIPBOARD_BYTES: usize = 1024 * 1024;

/// Largest grid dimension sent in a resize.
pub const MAX_GRID_DIMENSION: u16 = 2_000;

/// A grid size in character cells.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct GridSize {
    /// Columns.
    pub cols: u16,
    /// Rows.
    pub rows: u16,
}

impl GridSize {
    /// A grid size, if both dimensions are in `1..=MAX_GRID_DIMENSION`.
    #[must_use]
    pub const fn new(cols: u16, rows: u16) -> Option<Self> {
        if cols == 0 || rows == 0 || cols > MAX_GRID_DIMENSION || rows > MAX_GRID_DIMENSION {
            None
        } else {
            Some(Self { cols, rows })
        }
    }
}

/// One client → server frame.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ClientFrame {
    /// Raw input bytes.
    Input(Vec<u8>),
    /// A grid resize.
    Resize(GridSize),
}

impl ClientFrame {
    /// The WebSocket message for this frame.
    #[must_use]
    pub fn encode(&self) -> SocketMessage {
        match self {
            Self::Input(bytes) => SocketMessage::Binary(bytes.clone()),
            Self::Resize(size) => SocketMessage::Text(format!(
                "{{\"type\":\"resize\",\"cols\":{},\"rows\":{}}}",
                size.cols, size.rows
            )),
        }
    }
}

pub_enums! {
    /// Why a server text frame could not be decoded.
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
    pub enum FrameError {
        #[error("terminal control frame is not JSON: {message}")] NotJson { message: String => "The decoder's message." } => "Not JSON.",
        #[error("terminal control frame is not an object with a string type")] MissingType => "Not an object with a string `type`.",
        #[error("{frame_type} frame is invalid: {message}")] Invalid {
            frame_type: &'static str => "The frame type.",
            message: String => "What is wrong.",
        } => "A known frame with a bad payload.",
    }
    /// One decoded server → client frame.
    #[derive(Debug, Clone, PartialEq, Eq)]
    pub enum ServerFrame {
        Output(Vec<u8>) => "Pane output bytes, not necessarily valid UTF-8 or split on character boundaries.",
        TmuxReplies { queries: Vec<String> => "Query identifiers, for example `da1` or `dsr:6`." } => "The queries tmux answers itself. A renderer that also answers them would reply twice.",
        ClipboardWrite { data: Vec<u8> => "The decoded clipboard bytes." } => "tmux copied a selection: write these bytes (UTF-8 text) to the local clipboard, subject to the user's consent and recent input on this attach.",
        Unknown {
            frame_type: String => "Its `type`.",
            raw: Map<String, Value> => "The whole frame.",
        } => "A control frame this client does not know.",
    }
}

impl ServerFrame {
    /// Decodes one WebSocket message.
    /// # Errors
    /// [`FrameError`] for a text frame that is not a JSON object with a string `type`, or a known control frame with an invalid payload.
    pub fn decode(message: SocketMessage) -> Result<Self, FrameError> {
        match message {
            SocketMessage::Binary(bytes) => Ok(Self::Output(bytes)),
            SocketMessage::Text(text) => Self::decode_text(&text),
        }
    }

    fn decode_text(text: &str) -> Result<Self, FrameError> {
        let value: Value = serde_json::from_str(text).map_err(|error| FrameError::NotJson {
            message: error.to_string(),
        })?;
        let Value::Object(raw) = value else {
            return Err(FrameError::MissingType);
        };
        let Some(Value::String(frame_type)) = raw.get("type") else {
            return Err(FrameError::MissingType);
        };
        match frame_type.as_str() {
            "tmux-replies" => decode_replies(&raw),
            "clipboard-write" => decode_clipboard(&raw),
            other => Ok(Self::Unknown {
                frame_type: other.to_owned(),
                raw: raw.clone(),
            }),
        }
    }
}

fn decode_replies(raw: &Map<String, Value>) -> Result<ServerFrame, FrameError> {
    let invalid = |message: &str| FrameError::Invalid {
        frame_type: "tmux-replies",
        message: message.to_owned(),
    };
    let Some(Value::Array(values)) = raw.get("queries") else {
        return Err(invalid("queries is not an array"));
    };
    let queries = values
        .iter()
        .map(|value| value.as_str().map(str::to_owned))
        .collect::<Option<Vec<_>>>()
        .ok_or_else(|| invalid("a query is not a string"))?;
    Ok(ServerFrame::TmuxReplies { queries })
}

fn decode_clipboard(raw: &Map<String, Value>) -> Result<ServerFrame, FrameError> {
    let invalid = |message: String| FrameError::Invalid {
        frame_type: "clipboard-write",
        message,
    };
    match raw.get("encoding") {
        Some(Value::String(encoding)) if encoding == "base64" => {}
        other => return Err(invalid(format!("encoding is {other:?}, not base64"))),
    }
    let Some(Value::String(encoded)) = raw.get("data") else {
        return Err(invalid("data is not a string".to_owned()));
    };
    let limit = MAX_CLIPBOARD_BYTES.div_ceil(3) * 4;
    if encoded.is_empty() || encoded.len() > limit {
        return Err(invalid(format!(
            "data is {} base64 characters, outside 1..={limit}",
            encoded.len()
        )));
    }
    let data = STANDARD
        .decode(encoded)
        .map_err(|error| invalid(format!("data is not canonical base64: {error}")))?;
    if data.is_empty() || data.len() > MAX_CLIPBOARD_BYTES {
        return Err(invalid(format!("decoded {} bytes", data.len())));
    }
    if std::str::from_utf8(&data).is_err() {
        return Err(invalid("data is not UTF-8 text".to_owned()));
    }
    Ok(ServerFrame::ClipboardWrite { data })
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn grid_client_encode_server_decode_and_rejections() {
        let dec = |v: &Value| ServerFrame::decode(SocketMessage::Text(v.to_string()));
        assert!(GridSize::new(0, 24).is_none() && GridSize::new(80, 0).is_none());
        assert!(GridSize::new(MAX_GRID_DIMENSION + 1, 24).is_none());
        assert!(GridSize::new(MAX_GRID_DIMENSION, MAX_GRID_DIMENSION).is_some());

        assert_eq!(
            ClientFrame::Input(b"ls\r".to_vec()).encode(),
            SocketMessage::Binary(b"ls\r".to_vec())
        );
        let SocketMessage::Text(rsz) =
            ClientFrame::Resize(GridSize::new(120, 40).unwrap()).encode()
        else {
            panic!("text")
        };
        assert_eq!(
            serde_json::from_str::<Value>(&rsz).unwrap(),
            json!({"type": "resize", "cols": 120, "rows": 40})
        );

        assert_eq!(
            ServerFrame::decode(SocketMessage::Binary(vec![0x1b, b'[', b'H', 0xff])),
            Ok(ServerFrame::Output(vec![0x1b, b'[', b'H', 0xff]))
        );
        assert_eq!(
            dec(&json!({"type": "tmux-replies", "queries": ["da1", "dsr:6"]})),
            Ok(ServerFrame::TmuxReplies {
                queries: vec!["da1".into(), "dsr:6".into()]
            })
        );
        assert_eq!(
            dec(&json!({"type": "clipboard-write", "encoding": "base64", "data": "aGVsbG8="})),
            Ok(ServerFrame::ClipboardWrite {
                data: b"hello".to_vec()
            })
        );
        assert!(
            matches!(dec(&json!({"type": "future-thing", "x": 1})).unwrap(), ServerFrame::Unknown { ref frame_type, .. } if frame_type == "future-thing")
        );

        let oversized = "A".repeat(MAX_CLIPBOARD_BYTES.div_ceil(3) * 4 + 4);
        for v in [
            json!({"type": "tmux-replies"}),
            json!({"type": "tmux-replies", "queries": [1]}),
            json!({"type": "clipboard-write", "encoding": "hex", "data": "00"}),
            json!({"type": "clipboard-write", "encoding": "base64", "data": 5}),
            json!({"type": "clipboard-write", "encoding": "base64", "data": "===="}),
            json!({"type": "clipboard-write", "encoding": "base64", "data": ""}),
            json!({"type": "clipboard-write", "encoding": "base64", "data": "!!!!"}),
            json!({"type": "clipboard-write", "encoding": "base64", "data": "/w=="}),
            json!({"type": "clipboard-write", "encoding": "base64", "data": oversized}),
            json!({"no": "type"}),
            json!([1, 2]),
        ] {
            assert!(dec(&v).is_err(), "{v}");
        }
        assert!(matches!(
            ServerFrame::decode(SocketMessage::Text("not json".into())),
            Err(FrameError::NotJson { .. })
        ));
        let past_limit = STANDARD.encode(vec![b'a'; MAX_CLIPBOARD_BYTES + 1]);
        assert!(past_limit.len() <= MAX_CLIPBOARD_BYTES.div_ceil(3) * 4);
        assert!(matches!(
            dec(&json!({"type": "clipboard-write", "encoding": "base64", "data": past_limit})),
            Err(FrameError::Invalid { .. })
        ));
    }
}
