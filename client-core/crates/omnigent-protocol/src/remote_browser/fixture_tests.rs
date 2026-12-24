//! Remote-browser protocol fixture round-trips: host/client JSON messages, v1.1 features,
//! runner-host framing, binary media frames, Unix-socket framing, and H.264 tables.

use serde_json::Value;

use super::*;
use crate::test_support::{fixture, fixture_text};

const ROOT: &str = "remote_browser";

macro_rules! chk {
    ($e:expr => $p:pat) => {
        assert!(matches!($e, $p));
    };
    ($e:expr => $p:pat if $g:expr) => {
        assert!(matches!($e, $p if $g));
    };
}

fn bytes(path: &str) -> Vec<u8> {
    let dir = env!("CARGO_MANIFEST_DIR");
    std::fs::read(format!("{dir}/../../fixtures/{ROOT}/{path}")).unwrap()
}
fn json(path: &str) -> Value {
    fixture(&format!("{ROOT}/{path}"))
}
fn host_msg(name: &str) -> HostMessage {
    let raw = json(&format!("messages/host_to_client/{name}.json")).to_string();
    HostMessage::decode(&raw).unwrap()
}
fn client_msg(name: &str) -> ClientMessage {
    let raw = json(&format!("messages/client_to_host/{name}.json")).to_string();
    ClientMessage::decode(&raw).unwrap()
}
fn names(dir: &str) -> Vec<String> {
    let full = format!("{}/../../fixtures/{ROOT}/{dir}", env!("CARGO_MANIFEST_DIR"));
    let stem = |e: std::io::Result<std::fs::DirEntry>| {
        let p = e.unwrap().path();
        let ext = p.extension().and_then(std::ffi::OsStr::to_str);
        ext.is_some_and(|x| x.eq_ignore_ascii_case("json"))
            .then(|| p.file_stem().unwrap().to_string_lossy().into_owned())
    };
    let mut out: Vec<String> = std::fs::read_dir(full).unwrap().filter_map(stem).collect();
    out.sort();
    out
}
fn normalize(value: Value) -> Value {
    match value {
        Value::Number(n) => n.as_f64().map_or(Value::Number(n), Value::from),
        Value::Object(m) => {
            let f = |(k, v): (String, Value)| (!v.is_null()).then(|| (k, normalize(v)));
            Value::Object(m.into_iter().filter_map(f).collect())
        }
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
            let rt: Value = serde_json::from_str(&enc).unwrap();
            assert_eq!(normalize(rt), normalize(val), "{name}");
        }
    }
    let client_names = names("messages/client_to_host");
    assert!(client_names.len() >= 25);
    for name in client_names {
        let val = json(&format!("messages/client_to_host/{name}.json"));
        let msg = ClientMessage::decode(&val.to_string()).unwrap();
        assert!(!matches!(msg, ClientMessage::Unknown { .. }), "{name}");
        let enc = msg.encode().unwrap();
        let rt: Value = serde_json::from_str(&enc).unwrap();
        assert_eq!(ClientMessage::decode(&enc).unwrap(), msg, "{name}");
        assert_eq!(normalize(rt), normalize(val), "{name}");
    }
    let h_err = |s| HostMessage::decode(s).unwrap_err();
    chk!(h_err("not json") => MessageError::Syntax { .. });
    assert_eq!(h_err("[1]"), MessageError::NoType);
    chk!(h_err(r#"{"type":"nav","url":"x"}"#) => MessageError::Invalid { .. });
    chk!(ClientMessage::decode(r#"{"type":"ack","seq":-1}"#) => Err(MessageError::Invalid { .. }));
}

#[test]
fn v1_and_unknown_message_fields_match_spec() {
    use ClientMessage as C;
    use HostMessage as H;
    let raw = r#"{"type":"brand_new","x":1}"#;
    chk!(HostMessage::decode(raw).unwrap() => H::Unknown { message_type, raw: obj } if message_type == "brand_new" && obj["x"] == 1);
    let rt = ClientMessage::decode(raw).unwrap().encode().unwrap();
    let a: Value = serde_json::from_str(&rt).unwrap();
    let b: Value = serde_json::from_str(raw).unwrap();
    assert_eq!(a, b);
    chk!(host_msg("hello_view_handoff") => H::Hello(v) if v.mode == AttachMode::View && v.window.max_frames == 2 && v.control.handoff.as_ref().unwrap().id == "elicit_42");
    chk!(host_msg("control_grace") => H::Control(g) if g.state.holder.is_none() && g.reason == Some(ControlReason::HolderLeft));
    chk!(host_msg("control_agent_activity") => H::Control(a) if a.state.agent == Some(AgentActivity::Active) && a.reason == Some(ControlReason::AgentActivity));
    chk!(client_msg("mouse_down") => C::Mouse(m) if m.modifiers == modifiers::LEFT_BUTTON && m.button == Some(MouseButton::Left));
}

#[test]
fn v1_1_message_fields_match_spec() {
    use ClientMessage as C;
    use HostMessage as H;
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
    chk!(host_msg("viewport_control_v1_1") => H::Viewport(vp) if vp.scope == Some(ViewportScope::Control) && vp.mobile == Some(MobileEmulation::Layout) && vp.agent.map(|x| x.w) == Some(1280));
    chk!(host_msg("clipboard_v1_1") => H::Clipboard(cb) if cb.op == EditOp::Copy && cb.text.contains('\u{1F30D}'));
    chk!(host_msg("selection_v1_1") => H::Selection(s) if !s.collapsed && s.length == 11 && s.rect.is_some());
    chk!(host_msg("scroll_v1_1") => H::Scroll(s) if (s.y - 1240.5).abs() < f64::EPSILON);
    chk!(client_msg("resize_mobile_v1_1") => C::Resize(r) if r.mobile == Some(MobileEmulation::Layout));
    chk!(client_msg("edit_paste_v1_1") => C::Edit(e) if e.op == EditOp::Paste);
    chk!(client_msg("touch_start_v1_1") => C::Touch(t) if t.kind == TouchKind::Start && t.id == 1);
}

#[test]
fn runner_host_fixtures_decode() {
    for name in names("runner_host") {
        let val = json(&format!("runner_host/{name}.json"));
        if name.starts_with("attach") || name == "control_preamble" {
            let p: Preamble = serde_json::from_value(val.clone()).unwrap();
            assert_eq!(serde_json::to_value(&p).unwrap(), val, "{name}");
        } else if name.starts_with("request_") {
            let req: ControlRequest = serde_json::from_value(val).unwrap();
            assert_eq!(req.message_type, "request");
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
            let info: HostInfo = serde_json::from_value(val.clone()).unwrap();
            assert_eq!(serde_json::to_value(&info).unwrap(), val);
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
            let unsup = HeaderError::UnsupportedVersion {
                version: 2,
                seq: 10,
            };
            let ok = match entry["error"].as_str().unwrap() {
                "bad_magic" => matches!(err, HeaderError::BadMagic { .. }),
                "truncated" => matches!(err, HeaderError::Truncated { .. }),
                "bad_header_len" => matches!(err, HeaderError::BadHeaderLen { seq: 9, .. }),
                "unsupported_version" => err == unsup,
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
}

#[test]
fn unix_socket_frames_and_h264_tables_match_indices() {
    let idx = json("unix_socket/index.json");
    let (mut stream, mut expected) = (Vec::new(), Vec::new());
    for entry in idx["frames"].as_array().unwrap() {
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
            assert_eq!(frame["offset"].as_u64(), Some(u64::try_from(off).unwrap()));
            assert_eq!(frame["keyframe"].as_bool(), Some(idx == 0));
            off += usize::try_from(frame["length"].as_u64().unwrap()).unwrap();
        }
        assert_eq!(off, data.len(), "{name}");
    }
    assert!(fixture_text(&format!("{ROOT}/README.md")).contains("libx264"));
}
