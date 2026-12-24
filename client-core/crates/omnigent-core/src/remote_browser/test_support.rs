//! Fixture loading for the remote browser tests (`client-core/fixtures/remote_browser`).

use serde_json::Value;

pub(crate) fn fixture_bytes(path: &str) -> Vec<u8> {
    let full = format!(
        "{}/../../fixtures/remote_browser/{path}",
        env!("CARGO_MANIFEST_DIR")
    );
    std::fs::read(&full).unwrap_or_else(|e| panic!("reading {full}: {e}"))
}

pub(crate) fn fixture_json(path: &str) -> Value {
    serde_json::from_slice(&fixture_bytes(path)).unwrap_or_else(|e| panic!("{path}: {e}"))
}

pub(crate) fn access_units(name: &str) -> Vec<Vec<u8>> {
    let data = fixture_bytes(&format!("h264/{name}.annexb"));
    let table = fixture_json(&format!("h264/{name}.frames.json"));
    table["frames"]
        .as_array()
        .unwrap()
        .iter()
        .map(|f| {
            let off = usize::try_from(f["offset"].as_u64().unwrap()).unwrap();
            let len = usize::try_from(f["length"].as_u64().unwrap()).unwrap();
            data[off..off + len].to_vec()
        })
        .collect()
}

pub(crate) fn message_text(path: &str) -> String {
    fixture_json(&format!("messages/{path}.json")).to_string()
}

pub(crate) fn hex(text: &str) -> Vec<u8> {
    text.as_bytes()
        .chunks(2)
        .map(|p| u8::from_str_radix(std::str::from_utf8(p).unwrap(), 16).unwrap())
        .collect()
}
