//! H.264 Annex-B / AVCC conversion, NAL splitting, `VideoTrack` format gating, and `VideoQueue` tests.

use std::fmt::Debug;

use omnigent_protocol::remote_browser::{MediaHeader, MediaKind};
use proptest::prelude::*;

use super::*;
use crate::remote_browser::test_support::{access_units, fixture_bytes, fixture_json, hex};

fn accept(t: &mut VideoTrack, kf: bool, id: u32, data: &[u8]) -> VideoOutcome {
    let h = MediaHeader {
        kind: MediaKind::H264,
        keyframe: kf,
        new_stream: kf,
        seq: 1,
        stream_id: id,
        pts_us: u64::from(id) * 10,
    };
    t.accept(&h, data)
}
fn frame(outcome: VideoOutcome) -> VideoFrame {
    let VideoOutcome::Frame(f) = outcome else {
        panic!("got {outcome:?}")
    };
    f
}
fn chk(val: &impl Debug, wants: &str) {
    let text = format!("{val:?}");
    for want in wants.split('|') {
        assert!(text.contains(want), "got {text}, missing {want}");
    }
}

#[test]
fn annex_b_splitting_avcc_track_and_queue_gating() {
    let table = fixture_json("h264/testsrc_1280x800.frames.json");
    let big = access_units("testsrc_1280x800");
    let small = access_units("testsrc_640x400");
    let kinds: Vec<u8> = split_nal_units(&big[0])
        .iter()
        .map(|u| type_of(u).unwrap())
        .collect();
    assert_eq!(kinds, [9, 7, 8, 6, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5]);
    let unit = annex_b_to_avcc(&big[0]).unwrap();
    let params = unit.params.unwrap();
    assert!(unit.keyframe && params.sps == hex(table["sps_hex"].as_str().unwrap()));
    assert_eq!(params.pps, hex(table["pps_hex"].as_str().unwrap()));
    assert!(!annex_b_to_avcc(&big[1]).unwrap().keyframe);
    assert_eq!(annex_b_to_avcc(b"nope"), Err(CodecError::NotAnnexB));
    assert_eq!(
        annex_b_to_avcc(&[0, 0, 1, 0x09, 0x10, 0, 0, 1, 0x67, 0x42]),
        Err(CodecError::NoSlice)
    );
    let mut sp = NalSplitter::new();
    assert!(sp.push(&[0xff; 4096]).is_empty() && sp.buffer.len() <= 2);
    assert_eq!(sp.push(&[0, 0, 1, 0x67, 0, 0, 1, 0x68]), [vec![0x67]]);
    assert_eq!(sp.finish(), Some(vec![0x68]));

    let mut t = VideoTrack::new();
    chk(&accept(&mut t, false, 1, &big[1]), "request: Some(Gap)");
    chk(
        &accept(&mut t, true, 1, &[0, 0, 1, 0x65, 0x88]),
        "MissingParameterSets|request: Some(Gap)",
    );
    let first = frame(accept(&mut t, true, 7, &big[0]));
    assert!(first.keyframe && first.format_changed && first.params.is_some());
    assert!(!frame(accept(&mut t, false, 7, &big[1])).format_changed);
    assert!(frame(accept(&mut t, true, 9, &small[0])).format_changed);
    chk(&accept(&mut t, false, 8, &big[3]), "AwaitingKeyframe|8");
    chk(&accept(&mut t, true, 10, &small[1]), "KeyframeMismatch");
    t.reset();
    assert!(!frame(accept(&mut t, true, 11, &small[0])).format_changed);
    let vf = |keyframe, format_changed| VideoFrame {
        stream_id: 1,
        keyframe,
        pts_us: 0,
        params: None,
        format_changed,
        avcc: Vec::new(),
    };
    let mut q = VideoQueue::new(2);
    for (kf, fc, want) in [
        (true, true, "Queued"),
        (false, false, "Queued"),
        (false, false, "Overflowed { dropped: 3 }"),
        (false, false, "Skipped"),
        (true, false, "Queued"),
    ] {
        chk(&q.push(vf(kf, fc)), want);
    }
    let resumed = q.pop().unwrap();
    assert!(resumed.keyframe && resumed.format_changed);
    q.push(vf(false, false));
    q.push(vf(false, false));
    chk(&q.push(vf(true, false)), "Replaced { dropped: 2 }");
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(64))]

    #[test]
    fn streamed_splitting_and_assembly_match_fixture_access_units(
        cuts in proptest::collection::vec(any::<usize>(), 0..40),
        byte_at_a_time in any::<bool>(),
    ) {
        let data = fixture_bytes("h264/testsrc_640x400.annexb");
        let whole: Vec<Vec<u8>> = split_nal_units(&data).into_iter().map(<[u8]>::to_vec).collect();
        let expected = access_units("testsrc_640x400");
        let chunks: Vec<Vec<u8>> = if byte_at_a_time {
            data.iter().map(|b| vec![*b]).collect()
        } else {
            let mut pts: Vec<usize> = cuts.iter().map(|c| c % (data.len() + 1)).collect();
            pts.push(data.len());
            pts.sort_unstable();
            let mut last = 0;
            pts.into_iter().map(|p| { let c = data[last..p].to_vec(); last = p; c }).collect()
        };
        let (mut sp, mut asm) = (NalSplitter::new(), AccessUnitAssembler::new());
        let mut streamed: Vec<Vec<u8>> = chunks.iter().flat_map(|c| sp.push(c)).collect();
        streamed.extend(sp.finish());
        let mut units: Vec<Vec<u8>> = streamed.iter().filter_map(|n| asm.push(n.clone())).collect();
        units.extend(asm.finish());
        prop_assert_eq!(streamed, whole);
        prop_assert_eq!(units.len(), expected.len());
        for (unit, orig) in units.iter().zip(&expected) {
            prop_assert_eq!(split_nal_units(unit), split_nal_units(orig));
        }
    }

    #[test]
    fn arbitrary_payloads_never_panic(bytes in proptest::collection::vec(any::<u8>(), 0..128)) {
        if let Ok(unit) = annex_b_to_avcc(&bytes) {
            prop_assert!(unit.avcc.len() <= bytes.len() + 4 * bytes.len());
        }
        let streamed: usize = NalSplitter::new().push(&bytes).iter().map(Vec::len).sum();
        prop_assert!(streamed <= bytes.len());
    }
}
