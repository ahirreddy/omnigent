//! Runner ⇄ host Unix socket framing: u32 LE length, u8 kind, payload.

use super::header::MAX_FRAME_BYTES;

pub const PREFIX_LEN: usize = 5;
pub const MAX_CLOSE_REASON: usize = 123;

const KIND_TEXT: u8 = 1;
const KIND_BINARY: u8 = 2;
const KIND_CLOSE: u8 = 3;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UnixFrame {
    Text(String),
    Binary(Vec<u8>),
    Close { code: u16, reason: String },
}

#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum UnixFrameError {
    #[error("socket frame of {len} bytes exceeds the 16 MiB limit")]
    TooLarge { len: usize },
    #[error("socket frame kind {kind} is not 1, 2 or 3")]
    UnknownKind { kind: u8 },
    #[error("socket frame text is not UTF-8")]
    NotUtf8,
    #[error("socket close payload of {len} bytes is malformed")]
    BadClose { len: usize },
}

impl UnixFrame {
    pub fn encode(&self) -> Result<Vec<u8>, UnixFrameError> {
        let (kind, payload): (u8, Vec<u8>) = match self {
            Self::Text(text) => (KIND_TEXT, text.as_bytes().to_vec()),
            Self::Binary(bytes) => (KIND_BINARY, bytes.clone()),
            Self::Close { code, reason } => {
                if reason.len() > MAX_CLOSE_REASON {
                    return Err(UnixFrameError::BadClose {
                        len: 2 + reason.len(),
                    });
                }
                let mut payload = code.to_le_bytes().to_vec();
                payload.extend_from_slice(reason.as_bytes());
                (KIND_CLOSE, payload)
            }
        };
        let len = u32::try_from(payload.len())
            .ok()
            .filter(|_| payload.len() <= MAX_FRAME_BYTES)
            .ok_or(UnixFrameError::TooLarge { len: payload.len() })?;
        let mut out = Vec::with_capacity(PREFIX_LEN + payload.len());
        out.extend_from_slice(&len.to_le_bytes());
        out.push(kind);
        out.extend_from_slice(&payload);
        Ok(out)
    }

    fn from_parts(kind: u8, payload: Vec<u8>) -> Result<Self, UnixFrameError> {
        match kind {
            KIND_TEXT => String::from_utf8(payload)
                .map(Self::Text)
                .map_err(|_| UnixFrameError::NotUtf8),
            KIND_BINARY => Ok(Self::Binary(payload)),
            KIND_CLOSE => {
                let len = payload.len();
                let (Some(code), Some(reason)) = (payload.get(..2), payload.get(2..)) else {
                    return Err(UnixFrameError::BadClose { len });
                };
                if reason.len() > MAX_CLOSE_REASON {
                    return Err(UnixFrameError::BadClose { len });
                }
                let code = u16::from_le_bytes(
                    code.try_into()
                        .map_err(|_| UnixFrameError::BadClose { len })?,
                );
                let reason =
                    String::from_utf8(reason.to_vec()).map_err(|_| UnixFrameError::NotUtf8)?;
                Ok(Self::Close { code, reason })
            }
            kind => Err(UnixFrameError::UnknownKind { kind }),
        }
    }
}

#[derive(Debug, Default, Clone)]
pub struct UnixFrameDecoder {
    buffer: Vec<u8>,
}

impl UnixFrameDecoder {
    #[must_use]
    pub const fn new() -> Self {
        Self { buffer: Vec::new() }
    }

    pub fn push(&mut self, bytes: &[u8]) -> Result<Vec<UnixFrame>, UnixFrameError> {
        self.buffer.extend_from_slice(bytes);
        let (mut frames, mut start) = (Vec::new(), 0);
        while let Some(prefix) = self.buffer.get(start..start + PREFIX_LEN) {
            let mut len_bytes = [0_u8; 4];
            len_bytes.copy_from_slice(prefix.get(..4).unwrap_or(&[0; 4]));
            let len = usize::try_from(u32::from_le_bytes(len_bytes))
                .map_err(|_| UnixFrameError::TooLarge { len: usize::MAX })?;
            if len > MAX_FRAME_BYTES {
                return Err(UnixFrameError::TooLarge { len });
            }
            let kind = prefix.get(4).copied().unwrap_or_default();
            let body_start = start + PREFIX_LEN;
            let Some(payload) = self.buffer.get(body_start..body_start + len) else {
                break;
            };
            frames.push(UnixFrame::from_parts(kind, payload.to_vec())?);
            start = body_start + len;
        }
        self.buffer.drain(..start);
        Ok(frames)
    }

    #[must_use]
    pub const fn pending(&self) -> usize {
        self.buffer.len()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use proptest::prelude::*;

    #[test]
    fn rejects_oversized_and_forbidden_frames() {
        use UnixFrameError as E;
        let over = MAX_FRAME_BYTES + 1;
        assert_eq!(
            UnixFrame::Binary(vec![0; over]).encode(),
            Err(E::TooLarge { len: over })
        );
        let mut payload = 4404_u16.to_le_bytes().to_vec();
        payload.extend(vec![b'x'; MAX_CLOSE_REASON + 1]);
        let len = payload.len();
        assert_eq!(
            UnixFrame::from_parts(KIND_CLOSE, payload),
            Err(E::BadClose { len })
        );
        assert!(
            UnixFrame::Close {
                code: 1000,
                reason: "x".repeat(124)
            }
            .encode()
            .is_err()
        );
        for (raw, want) in [
            (&[0, 0, 0, 0, 9][..], E::UnknownKind { kind: 9 }),
            (
                &[0xFF, 0xFF, 0xFF, 0x7F, 1],
                E::TooLarge { len: 0x7FFF_FFFF },
            ),
            (&[1, 0, 0, 0, 3, 0], E::BadClose { len: 1 }),
            (&[1, 0, 0, 0, 1, 0xFF], E::NotUtf8),
        ] {
            assert_eq!(UnixFrameDecoder::new().push(raw), Err(want));
        }
    }
    proptest! {
        #[test]
        fn any_chunking_yields_the_same_frames(cuts in proptest::collection::vec(0_usize..64, 0..12)) {
            let expected = vec![
                UnixFrame::Text(r#"{"type":"attach"}"#.into()),
                UnixFrame::Binary(vec![1, 2, 3, 4, 5]),
                UnixFrame::Binary(Vec::new()),
                UnixFrame::Close { code: 4404, reason: "tab closed".into() },
            ];
            let stream: Vec<u8> = expected.iter().flat_map(|f| f.encode().unwrap()).collect();
            let mut pts: Vec<usize> = cuts.into_iter().map(|c| c % (stream.len() + 1)).collect();
            pts.push(stream.len());
            pts.sort_unstable();
            let (mut dec, mut decoded, mut last) = (UnixFrameDecoder::new(), Vec::new(), 0);
            for pt in pts {
                decoded.extend(dec.push(&stream[last..pt]).unwrap());
                last = pt;
            }
            prop_assert_eq!((decoded, dec.pending()), (expected, 0));
        }
    }
}
