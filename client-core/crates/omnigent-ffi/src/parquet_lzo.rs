//! Decodes the bounded output of a Parquet LZO1X page for native spreadsheet previews.

const MAX_PAGE_BYTES: usize = 64 * 1024 * 1024;

/// Decodes a raw LZO1X page or the block framing used by Hadoop's LZO codec.
#[uniffi::export]
pub fn workspace_decompress_lzo(bytes: Vec<u8>, decoded_size: u64) -> Option<Vec<u8>> {
    let size = usize::try_from(decoded_size).ok()?;
    if size > MAX_PAGE_BYTES || bytes.is_empty() || bytes.len() > MAX_PAGE_BYTES {
        return None;
    }
    let mut decoded = vec![0; size];
    if lzokay::decompress::decompress(&bytes, &mut decoded) != Ok(size) {
        decompress_hadoop_blocks(&bytes, &mut decoded)?;
    }
    Some(decoded)
}

fn take_length(input: &mut &[u8]) -> Option<usize> {
    let (bytes, rest) = input.split_first_chunk::<4>()?;
    *input = rest;
    usize::try_from(u32::from_be_bytes(*bytes)).ok()
}

fn decompress_hadoop_blocks(mut input: &[u8], mut output: &mut [u8]) -> Option<()> {
    while !input.is_empty() {
        let length = take_length(&mut input)?;
        let mut block = output.split_off_mut(..length)?;
        if block.is_empty() {
            return (input.is_empty() && output.is_empty()).then_some(());
        }
        while !block.is_empty() {
            let length = take_length(&mut input)?;
            let compressed = input.split_off(..length)?;
            let written = lzokay::decompress::decompress(compressed, block).ok()?;
            if written == 0 {
                return None;
            }
            block = block.get_mut(written..)?;
        }
    }
    output.is_empty().then_some(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_truncated_or_misdeclared_pages() {
        // A reference LZO1X stream containing one literal, then its end marker.
        let raw = vec![18, b'x', 17, 0, 0];
        assert_eq!(workspace_decompress_lzo(raw.clone(), 1), Some(vec![b'x']));
        assert_eq!(workspace_decompress_lzo(raw.clone(), 2), None);
        assert_eq!(workspace_decompress_lzo(vec![0, 0, 0, 0], 0), Some(vec![]));
        assert_eq!(workspace_decompress_lzo(raw, u64::MAX), None);
        assert_eq!(
            workspace_decompress_lzo(vec![0, 0, 0, 1, 0, 0, 0, 5, 18], 1),
            None
        );
    }
}
