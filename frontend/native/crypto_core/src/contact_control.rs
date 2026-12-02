//! Canonical contact controls (`CLIENT_CONTACTS_AND_TRUST` §§5.3, 6.2).
use crate::{
    error::{CryptoError, CryptoResult},
    protocol::Reader,
};

pub(crate) fn encode(request: &[u8]) -> CryptoResult<Vec<u8>> {
    let wire = request
        .strip_prefix(b"CPCCR001")
        .ok_or(CryptoError::MalformedInput)?;
    validated_response(b"CPCCO001", wire)
}

pub(crate) fn decode(wire: &[u8]) -> CryptoResult<Vec<u8>> {
    validated_response(b"CPCDO001", wire)
}

fn require(condition: bool) -> CryptoResult<()> {
    if condition {
        Ok(())
    } else {
        Err(CryptoError::MalformedInput)
    }
}

fn id<'a>(reader: &mut Reader<'a>) -> CryptoResult<&'a [u8]> {
    let bytes = reader.take(16)?;
    require(bytes != [0; 16])?;
    Ok(bytes)
}

fn order_key(reader: &mut Reader<'_>) -> CryptoResult<()> {
    require(reader.u32()? != 0)?;
    id(reader)?;
    Ok(())
}

// Validate borrowed slices before allocating the output. No plaintext scratch buffer.
fn validated_response(magic: &[u8], wire: &[u8]) -> CryptoResult<Vec<u8>> {
    let mut r = Reader::new(wire);
    r.expect(b"CPCTV001")?;
    let kind = r.u8()?;
    match kind {
        5 => return Err(CryptoError::UnsupportedOperation),
        1..=4 | 6..=7 => (),
        _ => return Err(CryptoError::UnsupportedVersion),
    }
    let count = r.u16()?;
    require((1..=256).contains(&count) && (!matches!(kind, 3 | 4 | 7) || count == 1))?;
    for _ in 0..count {
        match kind {
            1 => {
                id(&mut r)?;
                order_key(&mut r)?;
                let present = r.boolean()?;
                let len = usize::from(r.u8()?);
                let name = r.take(len)?;
                require(
                    len == 0
                        || (present
                            && (3..=32).contains(&len)
                            && name.iter().all(|b| {
                                b.is_ascii_lowercase() || b.is_ascii_digit() || *b == b'_'
                            })),
                )?;
            }
            2 => {
                id(&mut r)?;
                order_key(&mut r)?;
                r.boolean()?;
            }
            3 => {
                let signer = id(&mut r)?;
                require(signer != id(&mut r)?)?;
                r.take(32 + 64)?;
                r.boolean()?;
            }
            4 => require(r.u8()? != 0)?,
            6 => {
                id(&mut r)?;
                r.take(64)?;
            }
            7 => {
                order_key(&mut r)?;
                require(r.u8()? <= 2)?;
                r.boolean()?;
            }
            _ => return Err(CryptoError::UnsupportedVersion),
        }
    }
    require(r.is_finished())?;
    Ok([magic, wire].concat())
}

pub(crate) fn is_signed_notice(
    wire: &[u8],
    sender: &[u8; 16],
    recipient: &[u8; 16],
    public: &[u8; 32],
) -> bool {
    if wire.len() != 140
        || !wire.starts_with(b"CPCTV001\x03\x00\x01")
        || &wire[11..27] != sender
        || &wire[27..43] != recipient
        || sender == recipient
        || sender == &[0; 16]
        || recipient == &[0; 16]
        || wire[139] > 1
    {
        return false;
    }
    let request = zeroize::Zeroizing::new(
        [
            b"CPUAV001".as_slice(),
            &wire[11..27],
            public,
            &wire[27..139],
        ]
        .concat(),
    );
    crate::enrollment::verify_user_attestation(&request).is_ok()
}

#[cfg(test)]
#[allow(
    clippy::manual_assert_eq,
    reason = "Avoid printing wire payloads on failure."
)]
mod tests {
    use super::*;
    use crate::{
        application::operation,
        protocol::push_frame,
        provider::{CryptoProvider, RustCryptoProvider},
        secret::SecretBytes,
    };
    use serde_json::Value;

    fn fixture() -> Value {
        serde_json::from_str(include_str!("../vectors/contact-control-v1.json")).unwrap()
    }

    fn hex(value: &Value) -> Vec<u8> {
        value
            .as_str()
            .unwrap()
            .as_bytes()
            .chunks_exact(2)
            .map(|pair| u8::from_str_radix(std::str::from_utf8(pair).unwrap(), 16).unwrap())
            .collect()
    }

    fn frame(kind: u8, count: u16, fields: &[&[u8]]) -> Vec<u8> {
        [
            b"CPCTV001".as_slice(),
            &[kind],
            &count.to_be_bytes(),
            &fields.concat(),
        ]
        .concat()
    }

    fn round_trip(wire: &[u8]) {
        let request = [b"CPCCR001".as_slice(), wire].concat();
        assert!(operation(14, &request).unwrap() == [b"CPCCO001".as_slice(), wire].concat());
        assert!(operation(15, wire).unwrap() == [b"CPCDO001".as_slice(), wire].concat());
    }

    fn reject(wire: &[u8]) {
        assert!(operation(14, &[b"CPCCR001".as_slice(), wire].concat()).is_err());
        assert!(operation(15, wire).is_err());
    }

    #[test]
    fn section_6_6_vectors() {
        let v = fixture();
        let input = |field: &str| hex(&v["inputs"][field]);
        let expected = |field: &str| hex(&v["frames"][field]);
        let alice = input("alice_user");
        let bob = input("bob_user");
        let phone = input("phone");
        let tablet = input("tablet");
        let removed = input("removed");
        let mut cases = vec![
            (
                "entries",
                frame(
                    1,
                    2,
                    &[
                        &bob,
                        &1u32.to_be_bytes(),
                        &phone,
                        b"\x01\x03bob",
                        &removed,
                        &4u32.to_be_bytes(),
                        &tablet,
                        &[0, 0],
                    ],
                ),
            ),
            (
                "block",
                frame(2, 1, &[&removed, &2u32.to_be_bytes(), &phone, &[1]]),
            ),
            ("protocol", frame(4, 1, &[&[1]])),
            (
                "carried_over",
                frame(6, 1, &[&bob, &input("bob_master"), &input("alice_master")]),
            ),
        ];
        for (name, signer, subject, master, public, seed, flag) in [
            (
                "bob_notice",
                &bob,
                &alice,
                input("alice_master"),
                input("bob_user_signing"),
                0x22,
                1,
            ),
            (
                "alice_own_device",
                &alice,
                &bob,
                input("bob_master"),
                input("alice_user_signing"),
                0x12,
                0,
            ),
        ] {
            let mut signed = b"chat:v1:user-signing-attestation".to_vec();
            for field in [signer, subject, &master] {
                push_frame(&mut signed, field).unwrap();
            }
            let sig = RustCryptoProvider::default()
                .ed25519_sign(&SecretBytes::new([seed; 32]), &signed)
                .unwrap();
            if flag == 1 {
                assert!(signed == hex(&v["bob_signed_bytes"]));
                assert!(sig.as_slice() == hex(&v["bob_signature"]));
            }
            let wire = frame(3, 1, &[signer, subject, &master, &sig, &[flag]]);
            assert!(is_signed_notice(
                &wire,
                &signer.as_slice().try_into().unwrap(),
                &subject.as_slice().try_into().unwrap(),
                &public.try_into().unwrap()
            ));
            cases.push((name, wire));
        }
        for (name, wire) in cases {
            assert!(wire == expected(name), "vector {name}");
            round_trip(&wire);
        }
    }

    #[test]
    fn malformed_records_and_batch_boundaries() {
        let v = fixture();
        let wire = |k: &str| hex(&v["frames"][k]);
        let privacy = frame(7, 1, &[&1u32.to_be_bytes(), &[2; 16], &[2, 1]]);
        round_trip(&privacy);
        for valid in [
            wire("entries"),
            wire("block"),
            wire("protocol"),
            wire("bob_notice"),
            wire("carried_over"),
            privacy.clone(),
        ] {
            reject(&valid[..valid.len() - 1]);
            reject(&[valid.as_slice(), &[0]].concat());
            for (start, len) in match valid[8] {
                1 | 2 => &[(11, 16), (27, 4), (31, 16)][..],
                3 => &[(11, 16), (27, 16)],
                6 => &[(11, 16)],
                7 => &[(11, 4), (15, 16)],
                _ => &[],
            } {
                let mut invalid = valid.clone();
                invalid[*start..start + len].fill(0);
                reject(&invalid);
            }
            for count in [0u16, 257] {
                let mut invalid = valid.clone();
                invalid[9..11].copy_from_slice(&count.to_be_bytes());
                reject(&invalid);
            }
            if matches!(valid[8], 3 | 4 | 7) {
                reject(&frame(valid[8], 2, &[&valid[11..], &valid[11..]]));
            }
        }
        for (valid, offset, byte) in [
            (wire("entries"), 47, 2),
            (wire("block"), 47, 2),
            (wire("protocol"), 11, 0),
            (wire("bob_notice"), 139, 2),
            (privacy.clone(), 31, 3),
            (privacy, 32, 2),
            (wire("protocol"), 0, 0),
        ] {
            let mut invalid = valid;
            invalid[offset] = byte;
            reject(&invalid);
        }
        let mut notice = wire("bob_notice");
        notice.copy_within(11..27, 27);
        reject(&notice);
        for (state, name) in [
            (0, b"bob".as_slice()),
            (1, b"ab"),
            (1, &[b'x'; 33]),
            (1, b"Bob"),
            (1, b"a.b"),
        ] {
            let mut record = wire("entries")[11..47].to_vec();
            record.extend([state, u8::try_from(name.len()).unwrap()]);
            record.extend_from_slice(name);
            reject(&frame(1, 1, &[&record]));
        }
        let entry = wire("block");
        let records = entry[11..].repeat(256);
        round_trip(&frame(2, 256, &[&records]));
        for (kind, error) in [
            (0, CryptoError::UnsupportedVersion),
            (5, CryptoError::UnsupportedOperation),
            (8, CryptoError::UnsupportedVersion),
        ] {
            let invalid = frame(kind, 1, &[&[1]]);
            assert_eq!(decode(&invalid), Err(error));
            reject(&invalid);
        }
        assert!(encode(&wire("protocol")).is_err());
        assert!(
            operation(
                14,
                &vec![0; crate::application::APPLICATION_MAX_IO_BYTES + 1]
            )
            .is_err()
        );
    }
}
