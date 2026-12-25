//! Remote-browser protocol fixture round-trips: host/client JSON messages, v1.1 features,
//! runner-host framing, binary media frames, Unix-socket framing, and H.264 tables.

#![allow(clippy::too_many_lines, reason = "consolidated test cases")]
use super::*;
use crate::test_support::{chk, fixture, fixture_text};
use serde_json::Value;
const ROOT: &str = "remote_browser";
fn bytes(path: &str) -> Vec<u8> {
    std::fs::read(format!(
        "{}/../../fixtures/{ROOT}/{path}",
        env!("CARGO_MANIFEST_DIR")
    ))
    .unwrap()
}
fn json(path: &str) -> Value {
    fixture(&format!("{ROOT}/{path}"))
}
fn host_msg(name: &str) -> HostMessage {
    HostMessage::decode(&json(&format!("messages/host_to_client/{name}.json")).to_string()).unwrap()
}
fn client_msg(name: &str) -> ClientMessage {
    ClientMessage::decode(&json(&format!("messages/client_to_host/{name}.json")).to_string())
        .unwrap()
}
fn names(dir: &str) -> Vec<String> {
    let mut out: Vec<String> = std::fs::read_dir(format!(
        "{}/../../fixtures/{ROOT}/{dir}",
        env!("CARGO_MANIFEST_DIR")
    ))
    .unwrap()
    .filter_map(|e| {
        let p = e.unwrap().path();
        p.extension()
            .and_then(std::ffi::OsStr::to_str)
            .is_some_and(|x| x.eq_ignore_ascii_case("json"))
            .then(|| p.file_stem().unwrap().to_string_lossy().into_owned())
    })
    .collect();
    out.sort();
    out
}
fn normalize(value: Value) -> Value {
    match value {
        Value::Number(n) => n.as_f64().map_or(Value::Number(n), Value::from),
        Value::Object(m) => Value::Object(
            m.into_iter()
                .filter_map(|(k, v)| (!v.is_null()).then(|| (k, normalize(v))))
                .collect(),
        ),
        Value::Array(a) => Value::Array(a.into_iter().map(normalize).collect()),
        other => other,
    }
}

#[test]
fn every_host_and_client_message_fixture_round_trips() {
    let host_names = names("messages/host_to_client");
    assert!(host_names.len() >= 25);
    for name in host_names {
        let val = json(&format!("messages/host_to_client/{name}.json"));
        let msg = HostMessage::decode(&val.to_string()).unwrap();
        assert_eq!(
            matches!(msg, HostMessage::Unknown { .. }),
            name == "unknown_type"
        );
        let enc = msg.encode().unwrap();
        assert_eq!(HostMessage::decode(&enc).unwrap(), msg, "{name}");
        if name != "hello_view_handoff" {
            assert_eq!(
                normalize(serde_json::from_str(&enc).unwrap()),
                normalize(val),
                "{name}"
            );
        }
    }
    let client_names = names("messages/client_to_host");
    assert!(client_names.len() >= 25);
    for name in client_names {
        let val = json(&format!("messages/client_to_host/{name}.json"));
        let msg = ClientMessage::decode(&val.to_string()).unwrap();
        assert!(!matches!(msg, ClientMessage::Unknown { .. }), "{name}");
        let enc = msg.encode().unwrap();
        assert_eq!(ClientMessage::decode(&enc).unwrap(), msg, "{name}");
        assert_eq!(
            normalize(serde_json::from_str(&enc).unwrap()),
            normalize(val),
            "{name}"
        );
    }
    let h_err = |s| HostMessage::decode(s).unwrap_err();
    assert_eq!(h_err("[1]"), MessageError::NoType);
    chk! { h_err("not json") => MessageError::Syntax { .. }; h_err(r#"{"type":"nav","url":"x"}"#) => MessageError::Invalid { .. }; ClientMessage::decode(r#"{"type":"ack","seq":-1}"#) => Err(MessageError::Invalid { .. }); }
}

#[test]
fn v1_v1_1_and_unknown_message_fields_match_spec() {
    use ClientMessage as C;
    use HostMessage as H;
    let raw = r#"{"type":"brand_new","x":1}"#;
    let rt = ClientMessage::decode(raw).unwrap().encode().unwrap();
    assert_eq!(
        serde_json::from_str::<Value>(&rt).unwrap(),
        serde_json::from_str::<Value>(raw).unwrap()
    );
    let H::Hello(v1_1) = host_msg("hello_v1_1") else {
        panic!()
    };
    let req = [
        features::VIEWPORT_SCOPE,
        features::MOBILE_EMULATION,
        features::EDIT,
        features::SELECTION,
        features::SCROLL_METRICS,
        features::TOUCH,
    ];
    assert!(
        req.iter()
            .all(|feat| v1_1.features.iter().any(|f| f == feat))
    );
    chk! {
        HostMessage::decode(raw).unwrap() => H::Unknown { message_type, raw: obj } if message_type == "brand_new" && obj["x"] == 1;
        host_msg("hello_view_handoff") => H::Hello(v) if v.mode == AttachMode::View && v.window.max_frames == 2 && v.control.handoff.as_ref().unwrap().id == "elicit_42";
        host_msg("control_grace") => H::Control(g) if g.state.holder.is_none() && g.reason == Some(ControlReason::HolderLeft);
        host_msg("control_agent_activity") => H::Control(a) if a.state.agent == Some(AgentActivity::Active) && a.reason == Some(ControlReason::AgentActivity);
        client_msg("mouse_down") => C::Mouse(m) if m.modifiers == modifiers::LEFT_BUTTON && m.button == Some(MouseButton::Left);
        host_msg("viewport_control_v1_1") => H::Viewport(vp) if vp.scope == Some(ViewportScope::Control) && vp.mobile == Some(MobileEmulation::Layout) && vp.agent.map(|x| x.w) == Some(1280);
        host_msg("clipboard_v1_1") => H::Clipboard(cb) if cb.op == EditOp::Copy && cb.text.contains('\u{1F30D}');
        host_msg("selection_v1_1") => H::Selection(s) if !s.collapsed && s.length == 11 && s.rect.is_some();
        host_msg("scroll_v1_1") => H::Scroll(s) if (s.y - 1240.5).abs() < f64::EPSILON;
        client_msg("resize_mobile_v1_1") => C::Resize(r) if r.mobile == Some(MobileEmulation::Layout);
        client_msg("edit_paste_v1_1") => C::Edit(e) if e.op == EditOp::Paste;
        client_msg("touch_start_v1_1") => C::Touch(t) if t.kind == TouchKind::Start && t.id == 1;
    }
}

#[test]
fn runner_host_binary_unix_socket_and_h264_fixtures() {
    for name in names("runner_host") {
        let val = json(&format!("runner_host/{name}.json"));
        if name.starts_with("attach") || name == "control_preamble" {
            assert_eq!(
                serde_json::to_value(serde_json::from_value::<Preamble>(val.clone()).unwrap())
                    .unwrap(),
                val,
                "{name}"
            );
        } else if name.starts_with("request_") {
            assert_eq!(
                serde_json::from_value::<ControlRequest>(val)
                    .unwrap()
                    .message_type,
                "request"
            );
        } else if name.starts_with("response_") {
            let res: ControlResponse = serde_json::from_value(val).unwrap();
            assert_eq!(res.ok, res.error.is_none(), "{name}");
            let result = res.result.unwrap_or_default();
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
            assert_eq!(
                serde_json::to_value(serde_json::from_value::<HostInfo>(val.clone()).unwrap())
                    .unwrap(),
                val
            );
        } else {
            panic!("unclassified runner_host fixture {name}");
        }
    }
    let frames = json("binary_frames/index.json")["frames"]
        .as_array()
        .unwrap()
        .clone();
    assert!(frames.len() >= 11);
    for entry in &frames {
        let file = entry["file"].as_str().unwrap();
        let data = bytes(&format!("binary_frames/{file}"));
        if entry["valid"] == Value::Bool(false) {
            let err = decode_frame(&data).unwrap_err();
            let ok = match entry["error"].as_str().unwrap() {
                "bad_magic" => matches!(err, HeaderError::BadMagic { .. }),
                "truncated" => matches!(err, HeaderError::Truncated { .. }),
                "bad_header_len" => matches!(err, HeaderError::BadHeaderLen { seq: 9, .. }),
                "unsupported_version" => {
                    err == HeaderError::UnsupportedVersion {
                        version: 2,
                        seq: 10,
                    }
                }
                other => panic!("unknown expected error {other}"),
            };
            assert!(ok, "{file}: {err:?}");
            continue;
        }
        let frame = decode_frame(&data).unwrap();
        let h = &entry["header"];
        let u = |k: &str| h[k].as_u64().unwrap();
        let want = MediaHeader {
            kind: MediaKind::from_wire(u8::try_from(u("kind")).unwrap()),
            keyframe: h["keyframe"].as_bool().unwrap(),
            new_stream: h["new_stream"].as_bool().unwrap(),
            seq: u32::try_from(u("seq")).unwrap(),
            stream_id: u32::try_from(u("stream_id")).unwrap(),
            pts_us: u("pts_us"),
        };
        assert_eq!(frame.header, want, "{file}");
        let hdr_len = usize::try_from(u("header_len")).unwrap();
        let mut rebuilt = want.encode().to_vec();
        rebuilt[6..8].copy_from_slice(&u16::try_from(hdr_len).unwrap().to_le_bytes());
        rebuilt.resize(hdr_len, 0);
        rebuilt.extend_from_slice(frame.payload);
        assert_eq!(rebuilt, data, "{file}");
    }
    let (mut stream, mut expected) = (Vec::new(), Vec::new());
    for entry in json("unix_socket/index.json")["frames"].as_array().unwrap() {
        let file = entry["file"].as_str().unwrap();
        let data = bytes(&format!("unix_socket/{file}"));
        stream.extend_from_slice(&data);
        let frame = UnixFrameDecoder::new().push(&data).unwrap().remove(0);
        assert_eq!(frame.encode().unwrap(), data, "{file}");
        expected.push(frame);
    }
    let (mut dec, mut reassembled) = (UnixFrameDecoder::new(), Vec::new());
    for chunk in stream.chunks(7) {
        reassembled.extend(dec.push(chunk).unwrap());
    }
    assert_eq!(reassembled, expected);
    for name in ["testsrc_1280x800", "testsrc_640x400"] {
        let table = json(&format!("h264/{name}.frames.json"));
        let data = bytes(&format!("h264/{name}.annexb"));
        let mut off = 0;
        for (idx, frame) in table["frames"].as_array().unwrap().iter().enumerate() {
            assert_eq!(
                (frame["offset"].as_u64(), frame["keyframe"].as_bool()),
                (Some(u64::try_from(off).unwrap()), Some(idx == 0))
            );
            off += usize::try_from(frame["length"].as_u64().unwrap()).unwrap();
        }
        assert_eq!(off, data.len(), "{name}");
    }
    assert!(fixture_text(&format!("{ROOT}/README.md")).contains("libx264"));
}
