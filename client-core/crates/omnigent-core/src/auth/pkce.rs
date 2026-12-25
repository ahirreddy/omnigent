//! PKCE (RFC 7636) and form-encoding helpers shared by every native OAuth flow.

use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use sha2::{Digest as _, Sha256};

use super::{EntropyError, EntropySource, SecretString};
use crate::macros::{methods, pub_consts, pub_structs};

pub_consts! {
    pub const RANDOM_VALUE_BYTES: usize = 32 => "Bytes of entropy behind every verifier and state value: 32 bytes is a 43-character base64url string, the RFC 7636 minimum length.";
    pub const CODE_CHALLENGE_METHOD: &str = "S256" => "The only challenge method the server accepts.";
}
pub_structs! {
    /// A PKCE code verifier and its S256 challenge.
    #[derive(Debug, Clone, PartialEq, Eq)] pub struct PkcePair { pub verifier: SecretString, pub challenge: String }
}

impl PkcePair {
    methods! {
        pub fn generate(entropy: &dyn EntropySource) -> Result<Self, EntropyError> => "A fresh verifier from `entropy` and its S256 challenge.\n# Errors\nThe host could not supply random bytes." {
            Ok(Self::from_verifier(SecretString::new(random_value(entropy)?)))
        }
        #[must_use] pub fn from_verifier(verifier: SecretString) -> Self => "The pair for an existing verifier." {
            let challenge = code_challenge_s256(verifier.expose());
            Self { verifier, challenge }
        }
    }
}

methods! {
    pub fn random_value(entropy: &dyn EntropySource) -> Result<String, EntropyError> => "[`RANDOM_VALUE_BYTES`] random bytes as unpadded base64url: a verifier or an OAuth `state`.\n# Errors\nThe host failed, or returned a different number of bytes than asked for." {
        let bytes = entropy.random_bytes(RANDOM_VALUE_BYTES)?;
        if bytes.len() != RANDOM_VALUE_BYTES { return Err(EntropyError::ShortRead { requested: RANDOM_VALUE_BYTES, received: bytes.len() }); }
        Ok(base64url(&bytes))
    }
    #[must_use] pub fn code_challenge_s256(verifier: &str) -> String => "The S256 code challenge for `verifier`." { base64url(&Sha256::digest(verifier.as_bytes())) }
    #[must_use] pub fn base64url(bytes: &[u8]) -> String => "Unpadded base64url (RFC 4648 section 5)." { URL_SAFE_NO_PAD.encode(bytes) }
    #[must_use] pub fn form_body(fields: &[(&str, &str)]) -> Vec<u8> => "An `application/x-www-form-urlencoded` body that percent-escapes everything except the RFC 3986 unreserved characters (so a space is `%20`, never `+`)." {
        let mut body = String::new();
        for (i, (name, value)) in fields.iter().enumerate() {
            if i > 0 { body.push('&'); }
            percent_encode_into(&mut body, name);
            body.push('=');
            percent_encode_into(&mut body, value);
        }
        body.into_bytes()
    }
    #[must_use] pub fn percent_encode(value: &str) -> String => "Percent-encodes `value` leaving only RFC 3986 unreserved characters bare." {
        let mut out = String::with_capacity(value.len());
        percent_encode_into(&mut out, value);
        out
    }
    fn percent_encode_into(out: &mut String, value: &str) {
        const HEX: &[u8; 16] = b"0123456789ABCDEF";
        for byte in value.bytes() {
            if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') { out.push(char::from(byte)); }
            else {
                out.push('%');
                for nibble in [byte >> 4, byte & 0x0F] { if let Some(d) = HEX.get(usize::from(nibble)) { out.push(char::from(*d)); } }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::auth::testing::FixedEntropy;
    use crate::testing::{chk, eqs};

    #[test]
    fn pkce_challenge_generation_entropy_errors_and_form_encoding() {
        let entropy = FixedEntropy::counting();
        let (value, pair) = (
            random_value(&entropy).unwrap(),
            PkcePair::generate(&entropy).unwrap(),
        );
        let body = form_body(&[("grant_type", "refresh_token"), ("t", "a+b/c=d e&f~g")]);
        assert_ne!(pair.verifier.expose(), value);
        chk! { PkcePair::generate(&FixedEntropy::failing()) => Err(EntropyError::Unavailable { .. }); }
        eqs! {
            code_challenge_s256("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") => "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM";
            value.len() => 43; pair.challenge => code_challenge_s256(pair.verifier.expose());
            random_value(&FixedEntropy::short(8)) => Err(EntropyError::ShortRead { requested: 32, received: 8 });
            String::from_utf8(body).unwrap() => "grant_type=refresh_token&t=a%2Bb%2Fc%3Dd%20e%26f~g";
            percent_encode("é") => "%C3%A9";
        }
    }
}
