//! The 24-byte little-endian `RB` media header starting every binary frame.

pub const MAGIC: u16 = 0x4252;
pub const HEADER_VERSION: u8 = 1;
pub const HEADER_LEN: usize = 24;
pub const MAX_FRAME_BYTES: usize = 16 * 1024 * 1024;

const FLAG_KEYFRAME: u16 = 1;
const FLAG_NEW_STREAM: u16 = 1 << 1;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum MediaKind {
    H264,
    JpegStill,
    JpegThumbnail,
    Unknown(u8),
}

impl MediaKind {
    #[must_use]
    pub const fn to_wire(self) -> u8 {
        match self {
            Self::H264 => 1,
            Self::JpegStill => 2,
            Self::JpegThumbnail => 3,
            Self::Unknown(v) => v,
        }
    }

    #[must_use]
    pub const fn from_wire(value: u8) -> Self {
        match value {
            1 => Self::H264,
            2 => Self::JpegStill,
            3 => Self::JpegThumbnail,
            other => Self::Unknown(other),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct MediaHeader {
    pub kind: MediaKind,
    pub keyframe: bool,
    pub new_stream: bool,
    pub seq: u32,
    pub stream_id: u32,
    pub pts_us: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum HeaderError {
    #[error("binary frame of {len} bytes is shorter than the 24-byte media header")]
    Truncated { len: usize },
    #[error("binary frame magic is {found:#06x}, not 0x4252")]
    BadMagic { found: u16 },
    #[error("binary frame header version {version} is not supported")]
    UnsupportedVersion { version: u8, seq: u32 },
    #[error("binary frame header length {header_len} does not fit a {frame_len}-byte frame")]
    BadHeaderLen {
        header_len: u16,
        frame_len: usize,
        seq: u32,
    },
    #[error("binary frame of {len} bytes exceeds the 16 MiB limit")]
    TooLarge { len: usize },
}

impl HeaderError {
    #[must_use]
    pub const fn seq(&self) -> Option<u32> {
        match self {
            Self::UnsupportedVersion { seq, .. } | Self::BadHeaderLen { seq, .. } => Some(*seq),
            Self::Truncated { .. } | Self::BadMagic { .. } | Self::TooLarge { .. } => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MediaFrame<'a> {
    pub header: MediaHeader,
    pub payload: &'a [u8],
}

fn chunk_at<const N: usize>(bytes: &[u8], offset: usize) -> Option<[u8; N]> {
    bytes.get(offset..offset.checked_add(N)?)?.try_into().ok()
}

impl MediaHeader {
    #[must_use]
    pub fn encode(&self) -> [u8; HEADER_LEN] {
        let flags = (u16::from(self.keyframe) * FLAG_KEYFRAME)
            | (u16::from(self.new_stream) * FLAG_NEW_STREAM);
        let mut out = [0_u8; HEADER_LEN];
        let fields: [(usize, &[u8]); 8] = [
            (0, &MAGIC.to_le_bytes()),
            (2, &[HEADER_VERSION]),
            (3, &[self.kind.to_wire()]),
            (4, &flags.to_le_bytes()),
            (6, &24_u16.to_le_bytes()),
            (8, &self.seq.to_le_bytes()),
            (12, &self.stream_id.to_le_bytes()),
            (16, &self.pts_us.to_le_bytes()),
        ];
        for (offset, bytes) in fields {
            if let Some(slot) = out.get_mut(offset..offset + bytes.len()) {
                slot.copy_from_slice(bytes);
            }
        }
        out
    }

    #[must_use]
    pub fn encode_frame(&self, payload: &[u8]) -> Vec<u8> {
        let mut out = Vec::with_capacity(HEADER_LEN + payload.len());
        out.extend_from_slice(&self.encode());
        out.extend_from_slice(payload);
        out
    }
}

pub fn decode_frame(bytes: &[u8]) -> Result<MediaFrame<'_>, HeaderError> {
    let len = bytes.len();
    if len > MAX_FRAME_BYTES {
        return Err(HeaderError::TooLarge { len });
    }
    let truncated = || HeaderError::Truncated { len };
    if len < HEADER_LEN {
        return Err(truncated());
    }
    let magic = u16::from_le_bytes(chunk_at(bytes, 0).ok_or_else(truncated)?);
    if magic != MAGIC {
        return Err(HeaderError::BadMagic { found: magic });
    }
    let version = bytes.get(2).copied().ok_or_else(truncated)?;
    let seq = u32::from_le_bytes(chunk_at(bytes, 8).ok_or_else(truncated)?);
    if version != HEADER_VERSION {
        return Err(HeaderError::UnsupportedVersion { version, seq });
    }
    let kind = MediaKind::from_wire(bytes.get(3).copied().ok_or_else(truncated)?);
    let flags = u16::from_le_bytes(chunk_at(bytes, 4).ok_or_else(truncated)?);
    let header_len = u16::from_le_bytes(chunk_at(bytes, 6).ok_or_else(truncated)?);
    let stream_id = u32::from_le_bytes(chunk_at(bytes, 12).ok_or_else(truncated)?);
    let pts_us = u64::from_le_bytes(chunk_at(bytes, 16).ok_or_else(truncated)?);
    let payload = usize::from(header_len)
        .checked_sub(HEADER_LEN)
        .and_then(|_| bytes.get(usize::from(header_len)..))
        .ok_or(HeaderError::BadHeaderLen {
            header_len,
            frame_len: len,
            seq,
        })?;
    Ok(MediaFrame {
        header: MediaHeader {
            kind,
            keyframe: flags & FLAG_KEYFRAME != 0,
            new_stream: flags & FLAG_NEW_STREAM != 0,
            seq,
            stream_id,
            pts_us,
        },
        payload,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    #[test]
    fn layout_rejections_and_extensions() {
        let h = MediaHeader {
            kind: MediaKind::H264,
            keyframe: true,
            new_stream: true,
            seq: 1,
            stream_id: 7,
            pts_us: 1_000_000,
        };
        let b = h.encode();
        assert_eq!(
            &b[..16],
            [0x52, 0x42, 1, 1, 3, 0, 24, 0, 1, 0, 0, 0, 7, 0, 0, 0]
        );
        assert_eq!(&b[16..24], &1_000_000_u64.to_le_bytes());
        assert_eq!(
            decode_frame(&[0x52, 0x42]),
            Err(HeaderError::Truncated { len: 2 })
        );
        let mut swapped = b;
        (swapped[0], swapped[1]) = (0x42, 0x52);
        assert_eq!(
            decode_frame(&swapped),
            Err(HeaderError::BadMagic { found: 0x5242 })
        );
        let mut short = b;
        short[6] = 16;
        assert_eq!(decode_frame(&short).unwrap_err().seq(), Some(1));
        let mut long = b;
        long[6] = 40;
        assert!(matches!(
            decode_frame(&long),
            Err(HeaderError::BadHeaderLen { header_len: 40, .. })
        ));
        let big = vec![0_u8; MAX_FRAME_BYTES + 1];
        assert!(matches!(
            decode_frame(&big),
            Err(HeaderError::TooLarge { .. })
        ));
        let mut ext = b.to_vec();
        (ext[4], ext[6]) = (0xFF, 28);
        ext.extend_from_slice(&[9, 9, 9, 9, 0xAA]);
        let frame = decode_frame(&ext).unwrap();
        assert!(frame.payload == [0xAA] && frame.header.keyframe && frame.header.new_stream);
    }
    proptest! {
        #[test]
        fn header_round_trips(
            kind in any::<u8>(), keyframe in any::<bool>(), new_stream in any::<bool>(),
            seq in any::<u32>(), stream_id in any::<u32>(), pts_us in any::<u64>(),
            payload in proptest::collection::vec(any::<u8>(), 0..256),
        ) {
            let h = MediaHeader { kind: MediaKind::from_wire(kind), keyframe, new_stream, seq, stream_id, pts_us };
            let encoded = h.encode_frame(&payload);
            let f = decode_frame(&encoded).unwrap();
            prop_assert_eq!((f.header, f.payload), (h, payload.as_slice()));
            prop_assert_eq!(MediaKind::from_wire(kind).to_wire(), kind);
        }

        #[test]
        fn arbitrary_bytes_never_panic(bytes in proptest::collection::vec(any::<u8>(), 0..64)) {
            if let Ok(f) = decode_frame(&bytes) {
                prop_assert!(f.payload.len() + HEADER_LEN <= bytes.len());
            }
        }
    }
}
