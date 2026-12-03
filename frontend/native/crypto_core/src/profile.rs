//! ADR-107 account profiles and the CPCTV001 kind-5 key announcement.
use std::collections::BTreeMap;

use minicbor::{Decoder, Encoder};
use zeroize::Zeroizing;

use crate::{
    application::{read_exact_bytes, read_exact_map, read_key, read_uint},
    error::{CryptoError, CryptoResult},
    prekey_state::decode_device_state,
    protocol::{Reader, push_frame, push_u32},
    provider::{CryptoProvider, RustCryptoProvider},
    secret::{SecretBytes, SecretVec},
};

const BUCKET: usize = 1024;
const PLAIN_BYTES: usize = BUCKET - 1 - 24 - 16;
const RECORD_DOMAIN: &[u8] = b"chat:v1:profile-record";
const KEY_HEADER: &[u8] = b"CPCTV001\x05";
type LiveSigners = BTreeMap<[u8; 16], [u8; 32]>;

struct Record<'a> {
    owner: [u8; 16],
    device: [u8; 16],
    version: u32,
    previous: [u8; 32],
    seed: u8,
    name: &'a str,
}

fn validate_version(version: u32) -> CryptoResult<()> {
    if (1..=0x7fff_ffff).contains(&version) {
        Ok(())
    } else {
        Err(CryptoError::MalformedInput)
    }
}

impl Record<'_> {
    fn validate(&self) -> CryptoResult<()> {
        validate_version(self.version)?;
        let trim = |c: char| c.is_whitespace() || c == '\u{feff}';
        if (self.version == 1) != (self.previous == [0; 32])
            || self.seed > 7
            || self.name.is_empty()
            || self.name.len() > 256
            || self.name.chars().count() > 64
            || self.name.trim_matches(trim) != self.name
            || self
                .name
                .chars()
                .any(|c| c.is_control() || matches!(c, '\u{2028}' | '\u{2029}'))
        {
            return Err(CryptoError::MalformedInput);
        }
        Ok(())
    }

    fn encode(&self, signature: Option<&[u8; 64]>) -> CryptoResult<Zeroizing<Vec<u8>>> {
        let mut bytes = Zeroizing::new(Vec::with_capacity(256 + self.name.len()));
        let mut e = Encoder::new(&mut *bytes);
        let result = (|| {
            e.map(if signature.is_some() { 8 } else { 7 })?
                .u8(0)?
                .u8(1)?
                .u8(1)?
                .bytes(&self.owner)?
                .u8(2)?
                .u32(self.version)?
                .u8(3)?
                .bytes(&self.previous)?
                .u8(4)?
                .bytes(&self.owner)?
                .u8(5)?
                .bytes(&self.device)?
                .u8(6)?
                .map(2)?
                .u8(0)?
                .str(self.name)?
                .u8(1)?
                .u8(self.seed)?;
            if let Some(sig) = signature {
                e.u8(7)?.bytes(sig)?;
            }
            Ok::<_, minicbor::encode::Error<std::convert::Infallible>>(())
        })();
        result.map_err(|_| CryptoError::InternalFailure)?;
        Ok(bytes)
    }

    fn signing_input(&self) -> CryptoResult<Zeroizing<Vec<u8>>> {
        let unsigned = self.encode(None)?;
        let mut message = Zeroizing::new(Vec::with_capacity(RECORD_DOMAIN.len() + unsigned.len()));
        message.extend_from_slice(RECORD_DOMAIN);
        message.extend_from_slice(&unsigned);
        Ok(message)
    }
}

fn decode_record(bytes: &[u8]) -> CryptoResult<(Record<'_>, [u8; 64])> {
    let mut d = Decoder::new(bytes);
    read_exact_map(&mut d, 8)?;
    read_key(&mut d, 0)?;
    if read_uint(&mut d)? != 1 {
        return Err(CryptoError::MalformedInput);
    }
    read_key(&mut d, 1)?;
    let owner = read_exact_bytes(&mut d)?;
    read_key(&mut d, 2)?;
    let version = read_uint(&mut d)?
        .try_into()
        .map_err(|_| CryptoError::MalformedInput)?;
    read_key(&mut d, 3)?;
    let previous = read_exact_bytes(&mut d)?;
    read_key(&mut d, 4)?;
    if read_exact_bytes(&mut d)? != owner {
        return Err(CryptoError::AuthenticationFailed);
    }
    read_key(&mut d, 5)?;
    let device = read_exact_bytes(&mut d)?;
    read_key(&mut d, 6)?;
    read_exact_map(&mut d, 2)?;
    read_key(&mut d, 0)?;
    let name = d.str().map_err(|_| CryptoError::MalformedInput)?;
    read_key(&mut d, 1)?;
    let seed = read_uint(&mut d)?
        .try_into()
        .map_err(|_| CryptoError::MalformedInput)?;
    read_key(&mut d, 7)?;
    let signature = read_exact_bytes(&mut d)?;
    let record = Record {
        owner,
        device,
        version,
        previous,
        seed,
        name,
    };
    record.validate()?;
    if d.position() != bytes.len() || record.encode(Some(&signature))?.as_slice() != bytes {
        return Err(CryptoError::MalformedInput);
    }
    Ok((record, signature))
}

fn aad(owner: &[u8; 16], version: u32) -> Vec<u8> {
    let mut bytes = b"chat:v1:profile-blob\x01\x04\x00".to_vec();
    bytes.extend_from_slice(owner);
    push_u32(&mut bytes, version);
    bytes
}

pub(super) fn seal(provider: &impl CryptoProvider, input: &[u8]) -> CryptoResult<Vec<u8>> {
    let mut r = Reader::new(input);
    r.expect(b"CPPSE001")?;
    let package = r.framed()?;
    let record = Record {
        owner: r.array()?,
        device: r.array()?,
        version: r.u32()?,
        previous: r.array()?,
        seed: r.u8()?,
        name: std::str::from_utf8(r.framed()?).map_err(|_| CryptoError::MalformedInput)?,
    };
    if !r.is_finished() {
        return Err(CryptoError::MalformedInput);
    }
    record.validate()?;
    // The migration day only affects prekey rotation metadata. This read never persists it.
    let device = decode_device_state(provider, package, 0)?;
    if device.user_id != record.owner {
        return Err(CryptoError::AuthenticationFailed);
    }
    let signature = provider.ed25519_sign(
        &SecretBytes::new(device.device_signing_secret),
        &record.signing_input()?,
    )?;
    let signed = record.encode(Some(&signature))?;
    let mut key = SecretBytes::zeroed();
    let mut nonce = [0; 24];
    provider.random_bytes(key.expose_mut())?;
    provider.random_bytes(&mut nonce)?;
    let mut inner = Zeroizing::new(vec![0; PLAIN_BYTES]);
    let length = u16::try_from(signed.len()).map_err(|_| CryptoError::InputTooLarge)?;
    inner[..2].copy_from_slice(&length.to_be_bytes());
    let end = 2 + signed.len();
    inner
        .get_mut(2..end)
        .ok_or(CryptoError::InputTooLarge)?
        .copy_from_slice(&signed);
    provider.random_bytes(&mut inner[end..])?;
    let plaintext = std::mem::take(&mut *inner);
    let encrypted = provider.xchacha20poly1305_encrypt(
        &key,
        &nonce,
        &SecretVec::from_vec(plaintext, PLAIN_BYTES)?,
        &aad(&record.owner, record.version),
    )?;
    let hash = provider.sha256(&signed)?;
    let mut output = Vec::with_capacity(8 + 64 + BUCKET);
    output.extend_from_slice(b"CPPSO001");
    output.extend_from_slice(key.expose());
    output.extend_from_slice(&hash);
    output.push(1);
    output.extend_from_slice(&nonce);
    output.extend_from_slice(&encrypted);
    Ok(output)
}

pub(super) fn open(input: &[u8]) -> CryptoResult<Vec<u8>> {
    let mut r = Reader::new(input);
    r.expect(b"CPPOE001")?;
    let owner = r.array()?;
    let version = r.u32()?;
    validate_version(version)?;
    let key = SecretBytes::new(r.array()?);
    let blob = r.take(BUCKET)?;
    let count = usize::from(r.u16()?);
    // The caller applies its deployment's published device limit. The frame gives
    // native code a separate input ceiling and exactly 48 bytes per live signer.
    if count == 0 || r.remaining() != count * 48 {
        return Err(CryptoError::MalformedInput);
    }
    let mut live = LiveSigners::new();
    for _ in 0..count {
        if live.insert(r.array()?, r.array()?).is_some() {
            return Err(CryptoError::MalformedInput);
        }
    }
    open_blob(&owner, version, &key, blob, &live)
}

fn open_blob(
    owner: &[u8; 16],
    version: u32,
    key: &SecretBytes<32>,
    blob: &[u8],
    live: &LiveSigners,
) -> CryptoResult<Vec<u8>> {
    if blob.len() != BUCKET {
        return Err(CryptoError::MalformedInput);
    }
    let mut r = Reader::new(blob);
    r.expect(&[1])?;
    let nonce = r.array()?;
    let provider = RustCryptoProvider::default();
    let inner = provider.xchacha20poly1305_decrypt(
        key,
        &nonce,
        r.take(r.remaining())?,
        &aad(owner, version),
    )?;
    let mut plain = Reader::new(inner.expose());
    let length = usize::from(plain.u16()?);
    let signed = plain.take(length)?;
    let (record, signature) = decode_record(signed)?;
    if record.owner != *owner || record.version != version {
        return Err(CryptoError::AuthenticationFailed);
    }
    let public_key = live
        .get(&record.device)
        .ok_or(CryptoError::AuthenticationFailed)?;
    provider.ed25519_verify(public_key, &record.signing_input()?, &signature)?;
    let hash = provider.sha256(signed)?;
    let mut output = Vec::with_capacity(113 + record.name.len());
    output.extend_from_slice(b"CPPOO001");
    output.extend_from_slice(owner);
    output.extend_from_slice(&record.device);
    push_u32(&mut output, version);
    output.extend_from_slice(&record.previous);
    output.extend_from_slice(&hash);
    output.push(record.seed);
    push_frame(&mut output, record.name.as_bytes())?;
    Ok(output)
}

fn validate_keys(records: &[u8]) -> CryptoResult<()> {
    crate::pairwise::check_regular_payload_size(KEY_HEADER.len() + records.len())?;
    let mut r = Reader::new(records);
    let count = usize::from(r.u16()?);
    if !(1..=256).contains(&count) || r.remaining() < count * 55 {
        return Err(CryptoError::MalformedInput);
    }
    for _ in 0..count {
        r.take(16)?;
        validate_version(r.u32()?)?;
        r.take(32)?;
        let scope = r.u8()?;
        match scope {
            0 => (),
            1 if count == 1 => (),
            2 if count == 1 => {
                r.take(32)?;
            }
            _ => return Err(CryptoError::MalformedInput),
        }
        let audience = usize::from(r.u16()?);
        if scope != 0 && audience != 0 {
            return Err(CryptoError::MalformedInput);
        }
        r.take(audience * 16)?;
    }
    if !r.is_finished() {
        return Err(CryptoError::MalformedInput);
    }
    Ok(())
}

pub(super) fn encode_keys(input: &[u8]) -> CryptoResult<Vec<u8>> {
    let records = input
        .strip_prefix(b"CPPKE001")
        .ok_or(CryptoError::MalformedInput)?;
    validate_keys(records)?;
    Ok([b"CPPKW001".as_slice(), KEY_HEADER, records].concat())
}

pub(super) fn decode_keys(input: &[u8]) -> CryptoResult<Vec<u8>> {
    let records = input
        .strip_prefix(KEY_HEADER)
        .ok_or(CryptoError::MalformedInput)?;
    validate_keys(records)?;
    Ok([b"CPPKD001".as_slice(), records].concat())
}

#[cfg(test)]
mod tests;
