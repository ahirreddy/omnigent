//! The HTTP records and errors as they cross to the host and back.

use super::*;

#[test]
fn debug_text_keeps_secrets_out_of_logs() {
    let header = HttpHeader {
        name: "Authorization".into(),
        value: "Bearer secret".into(),
    };
    let text = format!("{header:?}");
    assert!(text.contains("Authorization"), "{text}");
    assert!(!text.contains("secret"), "{text}");
    let response = HttpResponse {
        status: 401,
        headers: vec![header],
        body: b"secret body".to_vec(),
    };
    let text = format!("{response:?}");
    assert!(text.contains("401"), "{text}");
    assert!(!text.contains("secret"), "{text}");
}

#[test]
fn something_a_foreign_transport_throws_outside_its_contract_keeps_its_reason() {
    assert_eq!(
        TransportError::from(uniffi::UnexpectedUniFFICallbackError::new("boom")),
        TransportError::Other {
            message: "unexpected transport error: boom".into()
        }
    );
}
