//! Conversation URLs and URL encoding helpers.

use crate::macros::{lut, methods, pub_consts, pub_enums};
use url::Url;

pub_consts! {
    pub const LOOPBACK_HOSTS: [&str; 3] = ["localhost", "127.0.0.1", "[::1]"] => "Hosts that run on this machine. They default to `http`, everything else to `https`.";
}

pub_enums! {
    #[derive(Debug, Clone, PartialEq, Eq, Hash)] #[cfg_attr(feature = "uniffi", derive(uniffi::Enum))] pub enum DeepLinkRoute { Home, Conversation { session_id: String } }
    #[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)] pub enum ConversationUrlError {
        #[error("'{0}' cannot hold a conversation path")] NotHierarchical(String),
    }
}

impl DeepLinkRoute {
    methods! {
        #[must_use] pub fn encoded_path(&self) -> String => "The SPA path with the session id percent-encoded, safe to put in a URL path." {
            lut! { self; Self::Home => "/".to_owned(); Self::Conversation { session_id } => format!("/c/{}", encode_segment(session_id)); }
        }
    }
}

methods! {
    pub(crate) fn percent_decoded(text: &str) -> Option<String> {
        let (mut bytes, mut input) = (Vec::with_capacity(text.len()), text.bytes());
        while let Some(byte) = input.next() {
            if byte == b'%' {
                let mut lookahead = input.clone();
                if let (Some(high), Some(low)) = (lookahead.next().and_then(hex_value), lookahead.next().and_then(hex_value)) {
                    bytes.push((high << 4) | low);
                    input = lookahead;
                    continue;
                }
            }
            bytes.push(byte);
        }
        String::from_utf8(bytes).ok()
    }
    pub(crate) const fn hex_value(byte: u8) -> Option<u8> {
        lut! { byte; b'0'..=b'9' => Some(byte - b'0'); b'a'..=b'f' => Some(byte - b'a' + 10); b'A'..=b'F' => Some(byte - b'A' + 10); _ => None; }
    }
    fn hex_digit(value: u8) -> char { char::from(lut! { value & 0x0F; d @ 0..=9 => b'0' + d; d => b'A' + (d - 10); }) }
    fn encode_segment(text: &str) -> String {
        let mut out = String::with_capacity(text.len());
        for b in text.bytes() {
            if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') { out.push(char::from(b)); }
            else { out.push('%'); out.push(hex_digit(b >> 4)); out.push(hex_digit(b)); }
        }
        out
    }
    pub fn conversation_url(server_url: &Url, route: &DeepLinkRoute) -> Result<Url, ConversationUrlError> => "The URL that opens `route` on a server.\n# Errors\n[`ConversationUrlError::NotHierarchical`] for a URL without a path." {
        if server_url.cannot_be_a_base() { return Err(ConversationUrlError::NotHierarchical(server_url.as_str().to_owned())); }
        let mut url = server_url.clone();
        url.set_path(&format!("{}{}", server_url.path().trim_end_matches('/'), route.encoded_path()));
        Ok(url)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::testing::eqs;

    #[test]
    fn builds_conversation_urls_and_percent_decodes() {
        let base = Url::parse("https://h.example.com/m?o=1#f").unwrap();
        let conv = DeepLinkRoute::Conversation {
            session_id: "a?b#c/d%e f".into(),
        };
        assert!(
            conversation_url(&Url::parse("mailto:a@b.c").unwrap(), &DeepLinkRoute::Home).is_err()
        );
        eqs! {
            conversation_url(&base, &conv).unwrap().as_str() => "https://h.example.com/m/c/a%3Fb%23c%2Fd%25e%20f?o=1#f";
            percent_decoded("%e2%82%ac") => Some("\u{20AC}".into());
            percent_decoded("%e2%82") => None;
        }
    }
}
