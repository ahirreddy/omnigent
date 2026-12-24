//! Remote-browser protocol fixture round-trips: host/client JSON messages, v1.1 features,
//! runner-host framing, binary media frames, Unix-socket framing, and H.264 tables.

use serde_json::Value;

use super::*;
use crate::test_support::{fixture, fixture_text};

const ROOT: &str = "remote_browser";

fn bytes(path: &str) -> Vec<u8> {
    let full = format!(
        "{}/../../fixtures/{ROOT}/{path}",
        env!("CARGO_MANIFEST_DIR")
    );
    std::fs::read(&full).unwrap_or_else(|error| panic!("reading {full}: {error}"))
}

fn json(path: &str) -> Value {
    fixture(&format!("{ROOT}/{path}"))
}

fn names(directory: &str) -> Vec<String> {
    let full = format!(
        "{}/../../fixtures/{ROOT}/{directory}",
        env!("CARGO_MANIFEST_DIR")
    );
    let mut names: Vec<String> = std::fs::read_dir(&full)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
        .filter_map(|name| {
            let path = std::path::Path::new(&name);
            path.extension()
                .is_some_and(|ext| ext.eq_ignore_ascii_case("json"))
                .then(|| path.file_stem().unwrap().to_string_lossy().into_owned())
        })
        .collect();
    names.sort();
    names
}

fn normalize(value: Value) -> Value {
    match value {
        Value::Number(n) => n.as_f64().map_or(Value::Number(n), Value::from),
        Value::Object(map) => Value::Object(
            map.into_iter()
                .filter(|(_, v)| !v.is_null())
                .map(|(k, v)| (k, normalize(v)))
                .collect(),
        ),
        Value::Array(arr) => Value::Array(arr.into_iter().map(normalize).collect()),
        other => other,
    }
}

#[test]
fn every_host_and_client_message_fixture_round_trips_and_malformed_fail() {
    let host_names = names("messages/host_to_client");
    assert!(host_names.len() >= 25);
    for name in host_names {
        let value = json(&format!("messages/host_to_client/{name}.json"));
        let msg = HostMessage::decode(&value.to_string()).unwrap_or_else(|e| panic!("{name}: {e}"));
        assert_eq!(
            matches!(msg, HostMessage::Unknown { .. }),
            name == "unknown_type",
            "{name}"
        );
        let encoded = msg.encode().unwrap();
        assert_eq!(HostMessage::decode(&encoded).unwrap(), msg, "{name}");
        if name != "hello_view_handoff" {
            assert_eq!(
                normalize(serde_json::from_str(&encoded).unwrap()),
                normalize(value),
                "{name}"
            );
        }
    }

    let client_names = names("messages/client_to_host");
    assert!(client_names.len() >= 25);
    for name in client_names {
        let value = json(&format!("messages/client_to_host/{name}.json"));
        let msg =
            ClientMessage::decode(&value.to_string()).unwrap_or_else(|e| panic!("{name}: {e}"));
        assert!(!matches!(msg, ClientMessage::Unknown { .. }), "{name}");
        let encoded = msg.encode().unwrap();
        assert_eq!(ClientMessage::decode(&encoded).unwrap(), msg, "{name}");
        assert_eq!(
            normalize(serde_json::from_str(&encoded).unwrap()),
            normalize(value),
            "{name}"
        );
    }

    // Unknown messages round-trip verbatim; malformed JSON/types/fields error strictly.
    let raw_unknown = r#"{"type":"brand_new","x":1}"#;
    assert!(
        matches!(HostMessage::decode(raw_unknown).unwrap(), HostMessage::Unknown { message_type, raw } if message_type == "brand_new" && raw["x"] == 1)
    );
    assert_eq!(
        serde_json::from_str::<Value>(
            &ClientMessage::decode(raw_unknown)
                .unwrap()
                .encode()
                .unwrap()
        )
        .unwrap(),
        serde_json::json!({"type": "brand_new", "x": 1})
    );
    assert!(matches!(
        HostMessage::decode("not json"),
        Err(MessageError::Syntax { .. })
    ));
    assert_eq!(HostMessage::decode("[1]"), Err(MessageError::NoType));
    assert!(matches!(
        HostMessage::decode(r#"{"type":"nav","url":"x"}"#),
        Err(MessageError::Invalid { .. })
    ));
    assert!(matches!(
        ClientMessage::decode(r#"{"type":"ack","seq":-1}"#),
        Err(MessageError::Invalid { .. })
    ));
}

#[test]
fn v1_message_fields_match_spec() {
    let host = |n: &str| {
        HostMessage::decode(&json(&format!("messages/host_to_client/{n}.json")).to_string())
            .unwrap()
    };
    let client = |n: &str| {
        ClientMessage::decode(&json(&format!("messages/client_to_host/{n}.json")).to_string())
            .unwrap()
    };

    let HostMessage::Hello(view) = host("hello_view_handoff") else {
        panic!()
    };
    assert_eq!(
        (
            view.mode,
            view.window.max_frames,
            view.control.handoff.unwrap().id.as_str()
        ),
        (AttachMode::View, 2, "elicit_42")
    );
    let HostMessage::Control(grace) = host("control_grace") else {
        panic!()
    };
    assert_eq!(
        (grace.state.holder, grace.reason),
        (None, Some(ControlReason::HolderLeft))
    );
    let HostMessage::Control(act) = host("control_agent_activity") else {
        panic!()
    };
    assert_eq!(
        (act.state.agent, act.reason),
        (
            Some(AgentActivity::Active),
            Some(ControlReason::AgentActivity)
        )
    );
    let ClientMessage::Mouse(down) = client("mouse_down") else {
        panic!()
    };
    assert_eq!(
        (down.modifiers, down.button),
        (modifiers::LEFT_BUTTON, Some(MouseButton::Left))
    );
}

#[test]
fn v1_1_message_fields_match_spec() {
    let host = |n: &str| {
        HostMessage::decode(&json(&format!("messages/host_to_client/{n}.json")).to_string())
            .unwrap()
    };
    let client = |n: &str| {
        ClientMessage::decode(&json(&format!("messages/client_to_host/{n}.json")).to_string())
            .unwrap()
    };

    let HostMessage::Hello(v1_1) = host("hello_v1_1") else {
        panic!()
    };
    for feat in [
        features::VIEWPORT_SCOPE,
        features::MOBILE_EMULATION,
        features::EDIT,
        features::SELECTION,
        features::SCROLL_METRICS,
        features::TOUCH,
    ] {
        assert!(v1_1.features.iter().any(|f| f == feat), "{feat}");
    }
    let HostMessage::Viewport(vp) = host("viewport_control_v1_1") else {
        panic!()
    };
    assert_eq!(
        (vp.scope, vp.mobile, vp.agent.map(|a| a.w)),
        (
            Some(ViewportScope::Control),
            Some(MobileEmulation::Layout),
            Some(1280)
        )
    );
    let HostMessage::Clipboard(cb) = host("clipboard_v1_1") else {
        panic!()
    };
    assert!(cb.op == EditOp::Copy && cb.text.contains('\u{1F30D}'));
    let HostMessage::Selection(sel) = host("selection_v1_1") else {
        panic!()
    };
    assert!(!sel.collapsed && sel.length == 11 && sel.rect.is_some());
    let HostMessage::Scroll(scr) = host("scroll_v1_1") else {
        panic!()
    };
    assert!((scr.y - 1240.5).abs() < f64::EPSILON);
    let ClientMessage::Resize(rs) = client("resize_mobile_v1_1") else {
        panic!()
    };
    assert_eq!(rs.mobile, Some(MobileEmulation::Layout));
    let ClientMessage::Edit(ed) = client("edit_paste_v1_1") else {
        panic!()
    };
    assert_eq!(ed.op, EditOp::Paste);
    let ClientMessage::Touch(tc) = client("touch_start_v1_1") else {
        panic!()
    };
    assert_eq!((tc.kind, tc.id), (TouchKind::Start, 1));
}

#[test]
fn runner_host_fixtures_decode() {
    for name in names("runner_host") {
        let value = json(&format!("runner_host/{name}.json"));
        if name.starts_with("attach") || name == "control_preamble" {
            let p: Preamble = serde_json::from_value(value.clone()).unwrap();
            assert_eq!(serde_json::to_value(&p).unwrap(), value, "{name}");
        } else if name.starts_with("request_") {
            assert_eq!(
                serde_json::from_value::<ControlRequest>(value)
                    .unwrap()
                    .message_type,
                "request"
            );
        } else if name.starts_with("response_") {
            let res: ControlResponse = serde_json::from_value(value).unwrap();
            assert_eq!(res.ok, res.error.is_none(), "{name}");
            let result = res.result.unwrap_or(Value::Null);
            for tab in result
                .get("tabs")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
            {
                serde_json::from_value::<TabRecord>(tab.clone()).unwrap();
            }
            if name.contains("tabs_create") || name.contains("tabs_navigate") {
                serde_json::from_value::<TabRecord>(result).unwrap();
            }
        } else if name == "host_json" {
            let info: HostInfo = serde_json::from_value(value.clone()).unwrap();
            assert_eq!(serde_json::to_value(&info).unwrap(), value);
        } else {
            panic!("unclassified runner_host fixture {name}");
        }
    }
}

#[test]
fn binary_frames_match_their_index() {
    let index = json("binary_frames/index.json");
    let frames = index["frames"].as_array().unwrap();
    assert!(frames.len() >= 11);
    for entry in frames {
        let file = entry["file"].as_str().unwrap();
        let data = bytes(&format!("binary_frames/{file}"));
        if entry["valid"] == Value::Bool(false) {
            let err = decode_frame(&data).unwrap_err();
            let ok = match entry["error"].as_str().unwrap() {
                "bad_magic" => matches!(err, HeaderError::BadMagic { .. }),
                "truncated" => matches!(err, HeaderError::Truncated { .. }),
                "bad_header_len" => matches!(err, HeaderError::BadHeaderLen { seq: 9, .. }),
                "unsupported_version" => matches!(
                    err,
                    HeaderError::UnsupportedVersion {
                        version: 2,
                        seq: 10
                    }
                ),
                other => panic!("unknown expected error {other}"),
            };
            assert!(ok, "{file}: {err:?}");
            continue;
        }
        let frame = decode_frame(&data).unwrap_or_else(|e| panic!("{file}: {e}"));
        let h = &entry["header"];
        let expected = MediaHeader {
            kind: MediaKind::from_wire(u8::try_from(h["kind"].as_u64().unwrap()).unwrap()),
            keyframe: h["keyframe"].as_bool().unwrap(),
            new_stream: h["new_stream"].as_bool().unwrap(),
            seq: u32::try_from(h["seq"].as_u64().unwrap()).unwrap(),
            stream_id: u32::try_from(h["stream_id"].as_u64().unwrap()).unwrap(),
            pts_us: h["pts_us"].as_u64().unwrap(),
        };
        assert_eq!(frame.header, expected, "{file}");
        let header_len = usize::try_from(h["header_len"].as_u64().unwrap()).unwrap();
        let mut rebuilt = expected.encode().to_vec();
        rebuilt[6..8].copy_from_slice(&u16::try_from(header_len).unwrap().to_le_bytes());
        rebuilt.resize(header_len, 0);
        rebuilt.extend_from_slice(frame.payload);
        assert_eq!(rebuilt, data, "{file}");
    }
}

#[test]
fn unix_socket_frames_and_h264_tables_match_indices() {
    let entries = json("unix_socket/index.json")["frames"]
        .as_array()
        .unwrap()
        .clone();
    let mut stream = Vec::new();
    let mut expected = Vec::new();
    for entry in entries {
        let file = entry["file"].as_str().unwrap();
        let data = bytes(&format!("unix_socket/{file}"));
        stream.extend_from_slice(&data);
        let frame = UnixFrameDecoder::new().push(&data).unwrap().remove(0);
        assert_eq!(frame.encode().unwrap(), data, "{file}");
        expected.push(frame);
    }
    let mut decoder = UnixFrameDecoder::new();
    let mut reassembled = Vec::new();
    for chunk in stream.chunks(7) {
        reassembled.extend(decoder.push(chunk).unwrap());
    }
    assert_eq!(reassembled, expected);

    for name in ["testsrc_1280x800", "testsrc_640x400"] {
        let table = json(&format!("h264/{name}.frames.json"));
        let data = bytes(&format!("h264/{name}.annexb"));
        let mut offset = 0;
        for (idx, frame) in table["frames"].as_array().unwrap().iter().enumerate() {
            assert_eq!(
                frame["offset"].as_u64().unwrap(),
                u64::try_from(offset).unwrap()
            );
            assert_eq!(frame["keyframe"].as_bool().unwrap(), idx == 0);
            offset += usize::try_from(frame["length"].as_u64().unwrap()).unwrap();
        }
        assert_eq!(offset, data.len(), "{name}");
    }
    assert!(fixture_text(&format!("{ROOT}/README.md")).contains("libx264"));
}
