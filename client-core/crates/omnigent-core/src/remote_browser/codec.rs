//! H.264 Annex-B handling for the remote browser stream.

use crate::macros::{build, choose, methods, pub_enums, pub_structs};
use omnigent_protocol::remote_browser::{KeyframeReason, MediaHeader};

/// NAL unit types this module cares about.
pub mod nal_type {
    crate::macros::pub_consts! {
        pub const SLICE: u8 = 1 => "Coded slice of a non-IDR picture.";
        pub const IDR: u8 = 5 => "Coded slice of an IDR picture.";
        pub const SEI: u8 = 6 => "Supplemental enhancement information.";
        pub const SPS: u8 = 7 => "Sequence parameter set.";
        pub const PPS: u8 = 8 => "Picture parameter set.";
        pub const AUD: u8 = 9 => "Access unit delimiter.";
        pub const FILLER: u8 = 12 => "Filler data.";
    }
}

pub_structs! {
    /// Splits an Annex-B byte stream that arrives in arbitrary chunks into NAL units.
    #[derive(Debug, Default, Clone)] pub struct NalSplitter { buffer: Vec<u8>, current: Option<usize>, scan_from: usize }
    /// Groups NAL units into access units (ITU-T H.264 7.4.1.2.3).
    #[derive(Debug, Default, Clone)] pub struct AccessUnitAssembler { current: Vec<Vec<u8>>, seen_vcl: bool }
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record), uniffi(name = "H264ParameterSets"))] pub struct ParameterSets { pub sps: Vec<u8>, pub pps: Vec<u8> }
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct AvccUnit { pub keyframe: bool, pub params: Option<ParameterSets>, pub avcc: Vec<u8> }
    #[derive(Debug, Clone, PartialEq, Eq)] #[cfg_attr(feature = "uniffi", derive(uniffi::Record))] pub struct VideoFrame { pub stream_id: u32, pub keyframe: bool, pub pts_us: u64, pub params: Option<ParameterSets>, pub format_changed: bool, pub avcc: Vec<u8> }
    /// The video state of one connection.
    #[derive(Debug, Default, Clone)] pub struct VideoTrack { stream_id: Option<u32>, params: Option<ParameterSets>, keyframe_requested: bool }
    /// A bounded, latest-wins queue between the attach loop and a slow renderer.
    #[derive(Debug, Clone)] pub struct VideoQueue { capacity: usize, frames: std::collections::VecDeque<VideoFrame>, skipping: bool, format_change_pending: bool }
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum CodecError {
        #[error("the access unit has no Annex-B start code")] NotAnnexB,
        #[error("the access unit has no coded slice")] NoSlice,
        #[error("the keyframe flag ({flag}) does not match the access unit (IDR slice: {idr})")] KeyframeMismatch { flag: bool, idr: bool },
        #[error("the keyframe does not carry its SPS and PPS")] MissingParameterSets,
        #[error("a NAL unit of {len} bytes is too large")] NalTooLarge { len: usize },
    }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum VideoDrop { AwaitingKeyframe { stream_id: u32 }, Malformed(CodecError) }
    #[derive(Debug, Clone, PartialEq, Eq)] pub enum VideoOutcome { Frame(VideoFrame), Dropped { reason: VideoDrop, request: Option<KeyframeReason> } }
    #[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum QueuePush { Queued, Replaced { dropped: usize }, Overflowed { dropped: usize }, Skipped }
}

impl NalSplitter {
    methods! {
        #[must_use] pub const fn new() -> Self => "An empty splitter." { Self { buffer: Vec::new(), current: None, scan_from: 0 } }
        pub fn push(&mut self, chunk: &[u8]) -> Vec<Vec<u8>> => "Appends `chunk` and returns every NAL unit it completes." {
            self.buffer.extend_from_slice(chunk);
            let mut units = Vec::new();
            while let Some(one) = next_start_code(&self.buffer, self.scan_from) {
                if let Some(start) = self.current {
                    let unit = trim_trailing_zeros(self.buffer.get(start..one.saturating_sub(2)).unwrap_or_default());
                    if !unit.is_empty() { units.push(unit.to_vec()); }
                }
                self.current = Some(one + 1);
                self.scan_from = one + 1;
            }
            self.scan_from = self.buffer.len().saturating_sub(2).max(self.current.unwrap_or(0));
            let keep_from = self.current.unwrap_or(self.scan_from);
            if keep_from > 0 {
                self.buffer.drain(..keep_from);
                self.scan_from -= keep_from;
                self.current = self.current.map(|s| s - keep_from);
            }
            units
        }
        pub fn finish(&mut self) -> Option<Vec<u8>> => "The end of the stream: the last NAL unit, if any." {
            let start = self.current.take()?;
            let unit = trim_trailing_zeros(self.buffer.get(start..).unwrap_or_default()).to_vec();
            self.buffer.clear();
            self.scan_from = 0;
            (!unit.is_empty()).then_some(unit)
        }
    }
}

impl AccessUnitAssembler {
    methods! {
        #[must_use] pub const fn new() -> Self => "An empty assembler." { Self { current: Vec::new(), seen_vcl: false } }
        pub fn push(&mut self, nal: Vec<u8>) -> Option<Vec<u8>> => "Adds one NAL unit; returns the previous access unit when this one starts a new access unit." {
            let k = type_of(&nal)?;
            let first_slice = is_vcl(k) && nal.get(1).is_some_and(|b| b & 0x80 != 0);
            let starts_new = self.seen_vcl && (matches!(k, nal_type::AUD | nal_type::SPS | nal_type::PPS | nal_type::SEI) || first_slice);
            let finished = choose! { starts_new => self.take(); None };
            if is_vcl(k) { self.seen_vcl = true; }
            self.current.push(nal);
            finished
        }
        pub fn finish(&mut self) -> Option<Vec<u8>> => "The end of the stream: the last access unit, if any." { self.take() }
        fn take(&mut self) -> Option<Vec<u8>> {
            if self.current.is_empty() { return None; }
            self.seen_vcl = false;
            Some(annex_b(&std::mem::take(&mut self.current)))
        }
    }
}

impl VideoTrack {
    methods! {
        #[must_use] pub const fn new() -> Self => "A track waiting for its first keyframe." { Self { stream_id: None, params: None, keyframe_requested: false } }
        pub const fn reset(&mut self) => "A new connection: wait for a keyframe again." { self.stream_id = None; self.keyframe_requested = false; }
        #[must_use] pub const fn stream_id(&self) -> Option<u32> => "The stream being decoded." { self.stream_id }
        pub fn accept(&mut self, header: &MediaHeader, payload: &[u8]) -> VideoOutcome => "Converts one H.264 frame." {
            let unit = match annex_b_to_avcc(payload).and_then(|u| choose! { u.keyframe == header.keyframe => Ok(u); Err(CodecError::KeyframeMismatch { flag: header.keyframe, idr: u.keyframe }) }) {
                Ok(u) => u,
                Err(error) => { self.stream_id = None; return self.drop_with(VideoDrop::Malformed(error), KeyframeReason::Gap); }
            };
            if unit.keyframe {
                let Some(params) = unit.params else { self.stream_id = None; return self.drop_with(VideoDrop::Malformed(CodecError::MissingParameterSets), KeyframeReason::Gap); };
                let format_changed = self.params.as_ref() != Some(&params);
                self.params = Some(params.clone());
                self.stream_id = Some(header.stream_id);
                self.keyframe_requested = false;
                return VideoOutcome::Frame(build! { VideoFrame { stream_id: header.stream_id, keyframe: true, pts_us: header.pts_us, params: Some(params), format_changed, avcc: unit.avcc } });
            }
            if self.stream_id != Some(header.stream_id) {
                self.stream_id = None;
                return self.drop_with(VideoDrop::AwaitingKeyframe { stream_id: header.stream_id }, KeyframeReason::Gap);
            }
            VideoOutcome::Frame(build! { VideoFrame { stream_id: header.stream_id, keyframe: false, pts_us: header.pts_us, params: None, format_changed: false, avcc: unit.avcc } })
        }
        pub fn gap(&mut self) -> Option<KeyframeReason> => "A frame was lost or unreadable: wait for a keyframe." {
            self.stream_id?;
            self.stream_id = None;
            (!std::mem::replace(&mut self.keyframe_requested, true)).then_some(KeyframeReason::Gap)
        }
        fn drop_with(&mut self, reason: VideoDrop, request: KeyframeReason) -> VideoOutcome {
            VideoOutcome::Dropped { reason, request: (!std::mem::replace(&mut self.keyframe_requested, true)).then_some(request) }
        }
    }
}

impl VideoQueue {
    methods! {
        #[must_use] pub fn new(capacity: usize) -> Self => "A queue holding at most `capacity` frames (at least 1)." {
            Self { capacity: capacity.max(1), frames: std::collections::VecDeque::new(), skipping: false, format_change_pending: false }
        }
        fn discard_all(&mut self) -> usize {
            let dropped = self.frames.len();
            self.format_change_pending |= self.frames.iter().any(|f| f.format_changed);
            self.frames.clear();
            dropped
        }
        pub fn push(&mut self, mut frame: VideoFrame) -> QueuePush => "Adds a frame." {
            if frame.keyframe {
                self.skipping = false;
                let dropped = choose! { self.frames.len() >= self.capacity => self.discard_all(); 0 };
                frame.format_changed |= std::mem::take(&mut self.format_change_pending);
                self.frames.push_back(frame);
                return choose! { dropped == 0 => QueuePush::Queued; QueuePush::Replaced { dropped } };
            }
            if self.skipping { return QueuePush::Skipped; }
            if self.frames.len() >= self.capacity {
                let dropped = self.discard_all() + 1;
                self.skipping = true;
                return QueuePush::Overflowed { dropped };
            }
            self.frames.push_back(frame);
            QueuePush::Queued
        }
        pub fn pop(&mut self) -> Option<VideoFrame> => "The oldest frame." { self.frames.pop_front() }
        #[must_use] pub fn len(&self) -> usize => "Frames waiting." { self.frames.len() }
        #[must_use] pub fn is_empty(&self) -> bool => "Nothing waiting." { self.frames.is_empty() }
        pub fn clear(&mut self) => "Forgets everything (a new connection). A pending format change is kept." { self.discard_all(); self.skipping = false; }
    }
}

methods! {
    #[must_use] pub fn type_of(nal: &[u8]) -> Option<u8> => "The `nal_unit_type` of a NAL unit (without start code)." { nal.first().map(|h| h & 0x1F) }
    const fn is_vcl(nal_type: u8) -> bool { matches!(nal_type, 1..=5) }
    fn next_start_code(data: &[u8], from: usize) -> Option<usize> {
        let mut i = from;
        while let Some(w) = data.get(i..i + 3) {
            if w == [0, 0, 1] { return Some(i + 2); }
            i += choose! { w.get(2).is_some_and(|b| *b > 1) => 3; 1 };
        }
        None
    }
    fn trim_trailing_zeros(nal: &[u8]) -> &[u8] { nal.get(..nal.iter().rposition(|b| *b != 0).map_or(0, |l| l + 1)).unwrap_or_default() }
    #[must_use] pub fn split_nal_units(data: &[u8]) -> Vec<&[u8]> => "The NAL units of a complete Annex-B buffer, without start codes." {
        let mut units = Vec::new();
        let Some(mut start) = next_start_code(data, 0).map(|o| o + 1) else { return units; };
        loop {
            let next = next_start_code(data, start);
            let unit = trim_trailing_zeros(data.get(start..next.map_or(data.len(), |o| o - 2)).unwrap_or_default());
            if !unit.is_empty() { units.push(unit); }
            match next { Some(o) => start = o + 1, None => return units }
        }
    }
    #[must_use] pub fn annex_b(units: &[Vec<u8>]) -> Vec<u8> => "NAL units joined with 4-byte start codes." {
        let mut out = Vec::with_capacity(units.iter().map(|u| u.len() + 4).sum());
        for u in units { out.extend_from_slice(&[0, 0, 0, 1]); out.extend_from_slice(u); }
        out
    }
    pub fn annex_b_to_avcc(access_unit: &[u8]) -> Result<AvccUnit, CodecError> => "Converts one Annex-B access unit to AVCC and pulls out its SPS and PPS.\n# Errors\n[`CodecError`] for a payload that is not a usable access unit." {
        let units = split_nal_units(access_unit);
        if units.is_empty() { return Err(CodecError::NotAnnexB); }
        let (mut sps, mut pps, mut keyframe, mut slices, mut avcc) = (None, None, false, false, Vec::with_capacity(access_unit.len()));
        for unit in units {
            match type_of(unit) {
                Some(nal_type::SPS) => sps = Some(unit.to_vec()),
                Some(nal_type::PPS) => pps = Some(unit.to_vec()),
                Some(nal_type::AUD | nal_type::SEI | nal_type::FILLER) | None => {}
                Some(kind) => {
                    if is_vcl(kind) { slices = true; keyframe |= kind == nal_type::IDR; }
                    avcc.extend_from_slice(&u32::try_from(unit.len()).map_err(|_| CodecError::NalTooLarge { len: unit.len() })?.to_be_bytes());
                    avcc.extend_from_slice(unit);
                }
            }
        }
        if !slices { return Err(CodecError::NoSlice); }
        Ok(AvccUnit { keyframe, params: sps.zip(pps).map(|(sps, pps)| ParameterSets { sps, pps }), avcc })
    }
}

#[cfg(test)]
#[path = "codec_tests.rs"]
mod tests;
