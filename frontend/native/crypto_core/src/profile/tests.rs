#![allow(
    clippy::manual_assert_eq,
    reason = "Assertion failures must not print keys, device packages, or profile contents."
)]

use super::*;
use crate::{application::operation, random::FixedRandomProvider};
use serde_json::Value;

fn vectors() -> Value {
    serde_json::from_str(include_str!("../../vectors/profile-v1.json")).unwrap()
}

fn bytes(value: &Value) -> Vec<u8> {
    let s = value.as_str().unwrap();
    (0..s.len())
        .step_by(2)
        .map(|n| u8::from_str_radix(&s[n..n + 2], 16).unwrap())
        .collect()
}

fn seal_request(name: &[u8], seed: u8) -> Vec<u8> {
    let mut request = bytes(&vectors()["seal_request"]);
    request.truncate(request.len() - 8);
    request.push(seed);
    push_frame(&mut request, name).unwrap();
    request
}

fn open_request(sealed: &[u8]) -> Vec<u8> {
    let mut request = bytes(&vectors()["open_request"]);
    request[28..60].copy_from_slice(&sealed[8..40]);
    request[60..60 + BUCKET].copy_from_slice(&sealed[72..]);
    request
}

#[test]
fn golden_blob_and_ffi_frames() {
    let v = vectors();
    let request = bytes(&v["seal_request"]);
    let blob = bytes(&v["blob"]);
    let mut entropy: Vec<u8> = (0..32).collect();
    entropy.extend_from_slice(&blob[1..25]);
    entropy.extend([0xa5; 811]);
    let provider = RustCryptoProvider::new(FixedRandomProvider::new(entropy));
    let sealed = seal(&provider, &request).unwrap();
    assert!(sealed == bytes(&v["seal_response"]));
    assert!(sealed[72..] == blob);
    let signed = bytes(&v["signed"]);
    let (record, signature) = decode_record(&signed).unwrap();
    assert!(*record.encode(None).unwrap() == bytes(&v["unsigned"]));
    assert!(*record.encode(Some(&signature)).unwrap() == signed);
    let request = bytes(&v["open_request"]);
    assert!(open_request(&sealed) == request);
    assert!(operation(11, &request).unwrap() == bytes(&v["open_response"]));
}

#[test]
fn independent_seals_use_fresh_keys_and_nonces() {
    let r = seal_request(b"Ada", 7);
    let a = operation(10, &r).unwrap();
    let b = operation(10, &r).unwrap();
    assert!(a[8..40] != b[8..40]);
    assert!(a[73..97] != b[73..97]);
    assert!(a[40..72] == b[40..72]);
    assert!(operation(11, &open_request(&a)).unwrap() == operation(11, &open_request(&b)).unwrap());
}

#[test]
fn draft_limits_and_unicode_round_trip() {
    for (name, seed) in [("🙂".repeat(64), 0), ("می\u{200c}نویسم".to_string(), 7)] {
        let sealed = operation(10, &seal_request(name.as_bytes(), seed)).unwrap();
        let opened = operation(11, &open_request(&sealed)).unwrap();
        assert_eq!(opened[108], seed);
        assert!(opened[113..] == *name.as_bytes());
    }
    for name in [
        "🙂".repeat(65),
        " ".into(),
        "a\u{0085}b".into(),
        "a\u{2028}b".into(),
        "\u{feff}a".into(),
        "a\u{205f}".into(),
    ] {
        assert!(operation(10, &seal_request(name.as_bytes(), 0)).is_err());
    }
    assert!(operation(10, &seal_request(b"a", 8)).is_err());
    assert!(operation(10, &seal_request(&[0xff], 0)).is_err());
}

#[test]
fn package_owner_and_revision_predecessor_are_checked() {
    let mut r = bytes(&vectors()["seal_request"]);
    let owner = 12 + usize::try_from(u32::from_be_bytes(r[8..12].try_into().unwrap())).unwrap();
    r[owner] ^= 1;
    assert!(operation(10, &r).is_err());
    r[owner] ^= 1;
    r[owner + 35] = 2;
    assert!(operation(10, &r).is_err());
    r[owner + 36] = 1;
    let sealed = operation(10, &r).unwrap();
    let mut open = open_request(&sealed);
    open[27] = 2;
    assert!(operation(11, &open).is_ok());
    for invalid in [0, 1, 0x8000_0000] {
        r[owner + 32..owner + 36].copy_from_slice(&u32::to_be_bytes(invalid));
        assert!(operation(10, &r).is_err());
    }
}

#[test]
fn rejects_wrong_key_blob_context_and_malformed_signer_sets() {
    let original = bytes(&vectors()["open_request"]);
    for index in [8, 27, 28, 60, 100, 60 + BUCKET + 2] {
        let mut request = original.clone();
        request[index] ^= 1;
        assert!(operation(11, &request).is_err());
    }
    let mut duplicate = original.clone();
    duplicate[60 + BUCKET + 1] = 2;
    duplicate.extend_from_slice(&original[60 + BUCKET + 2..]);
    assert!(operation(11, &duplicate).is_err());
    let mut trailing = original.clone();
    trailing.push(0);
    assert!(operation(11, &trailing).is_err());
    assert!(operation(11, &original[..original.len() - 1]).is_err());
}

#[test]
fn aead_valid_record_signed_by_another_device_is_rejected() {
    let mut request = bytes(&vectors()["open_request"]);
    let other_key = ed25519_dalek::SigningKey::from_bytes(&[0x72; 32]).verifying_key();
    let key_at = request.len() - 32;
    request[key_at..].copy_from_slice(other_key.as_bytes());
    assert!(matches!(
        operation(11, &request),
        Err(CryptoError::AuthenticationFailed)
    ));
}

// Re-encrypt the local golden fixture so structural tests reach the parser.
fn with_plaintext(inner: &[u8]) -> Vec<u8> {
    let reference = bytes(&vectors()["open_request"]);
    let owner = reference[8..24].try_into().unwrap();
    let key = SecretBytes::new(reference[28..60].try_into().unwrap());
    let nonce = reference[61..85].try_into().unwrap();
    let mut blob = reference[60..85].to_vec();
    blob.extend(
        RustCryptoProvider::default()
            .xchacha20poly1305_encrypt(
                &key,
                &nonce,
                &SecretVec::input(inner).unwrap(),
                &aad(&owner, 1),
            )
            .unwrap(),
    );
    blob
}

fn inner(record: &[u8]) -> Vec<u8> {
    let mut p = u16::try_from(record.len()).unwrap().to_be_bytes().to_vec();
    p.extend_from_slice(record);
    p.resize(PLAIN_BYTES, 0xa5);
    p
}

#[test]
fn rejects_authenticated_off_bucket_blob() {
    let v = vectors();
    let request = bytes(&v["open_request"]);
    let owner = request[8..24].try_into().unwrap();
    let key = SecretBytes::new(request[28..60].try_into().unwrap());
    let live = LiveSigners::from([(
        request[1086..1102].try_into().unwrap(),
        request[1102..].try_into().unwrap(),
    )]);
    let mut p = inner(&bytes(&v["signed"]));
    for length in [PLAIN_BYTES - 1, PLAIN_BYTES + 1, 4096 - 41] {
        p.resize(length, 0xa5);
        assert!(open_blob(&owner, 1, &key, &with_plaintext(&p), &live).is_err());
    }
}

#[test]
fn rejects_authenticated_invalid_lengths_and_cbor() {
    let v = vectors();
    let mut request = bytes(&v["open_request"]);
    let signed = bytes(&v["signed"]);
    let mut cases = Vec::new();
    for length in [0, 169, 171, 982, u16::MAX] {
        let mut p = inner(&signed);
        p[..2].copy_from_slice(&length.to_be_bytes());
        cases.push(p);
    }
    let mut duplicate = signed.clone();
    duplicate[3] = 0;
    cases.push(inner(&duplicate));
    let mut noncanonical = signed.clone();
    noncanonical.splice(2..3, [0x18, 1]);
    cases.push(inner(&noncanonical));
    let mut tampered = signed;
    let at = tampered.windows(3).position(|s| s == b"Ada").unwrap();
    tampered[at] = b'E';
    cases.push(inner(&tampered));
    for p in cases {
        request[60..1084].copy_from_slice(&with_plaintext(&p));
        assert!(operation(11, &request).is_err());
    }
}

#[test]
fn published_kind_five_vectors_match_all_ffi_frames() {
    let v = vectors();
    for scope in ["own", "direct", "group"] {
        let f = &v[scope];
        assert!(
            operation(12, &bytes(&f["encode_request"])).unwrap() == bytes(&f["encode_response"])
        );
        assert!(operation(13, &bytes(&f["wire"])).unwrap() == bytes(&f["decode_response"]));
    }
}

#[test]
fn kind_five_payload_must_end_exactly() {
    let mut wire = bytes(&vectors()["direct"]["wire"]);
    wire.extend([0; 32]);
    assert!(operation(13, &wire).is_err());
}

#[test]
fn kind_five_rejects_oversized_batch() {
    let own = bytes(&vectors()["own"]["wire"]);
    let mut wire = own[..9].to_vec();
    wire.extend(256u16.to_be_bytes());
    wire.extend(own[11..].repeat(256));
    assert!(operation(13, &wire).is_ok());
    wire[9..11].copy_from_slice(&257u16.to_be_bytes());
    wire.extend(&own[11..]);
    assert!(operation(13, &wire).is_err());
}

#[test]
fn kind_five_rejects_malformed_and_untransportable_payloads() {
    let wire = bytes(&vectors()["direct"]["wire"]);
    for (at, val) in [
        (8, 4),
        (10, 0),
        (10, 2),
        (27, 0x80),
        (30, 0),
        (63, 3),
        (65, 1),
    ] {
        let mut bad = wire.clone();
        bad[at] = val;
        assert!(operation(13, &bad).is_err());
    }
    let mut peers = wire.clone();
    peers[10] = 2;
    peers.extend_from_slice(&wire[11..]);
    assert!(operation(13, &peers).is_err());
    let mut too_large = wire;
    too_large[63] = 0;
    too_large[64..66].copy_from_slice(&16375u16.to_be_bytes());
    too_large.extend(vec![0; 16375 * 16]);
    assert!(operation(13, &too_large).is_err());
}
