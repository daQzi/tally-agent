//! Pure-Rust RFC 9001 QUIC packet & header protection provider for `rustls` on `wasm32`.
//!
//! `rustls-rustcrypto 0.1.0-pre.0` supplies pure-Rust TLS 1.3 handshake primitives (X25519,
//! SHA-256/384, HKDF, Ed25519) without C/assembly dependencies (`ring`), but leaves `quic: None`
//! on its TLS 1.3 cipher suites. `noq` / `iroh` requires `quic: Some(...)` (at minimum on
//! `TLS13_AES_128_GCM_SHA256` for QUIC Initial packets).
//!
//! This module wraps `rustls_rustcrypto::provider()` and attaches full pure-Rust RFC 9001
//! `rustls::quic::Algorithm` implementations for all three TLS 1.3 cipher suites:
//! - `TLS13_AES_128_GCM_SHA256` (`Aes128Gcm` + `Aes128` ECB header protection)
//! - `TLS13_AES_256_GCM_SHA384` (`Aes256Gcm` + `Aes256` ECB header protection)
//! - `TLS13_CHACHA20_POLY1305_SHA256` (`ChaCha20Poly1305` + RFC 8439 ChaCha20 header protection)

use aead::{AeadInOut, KeyInit};
use aes::cipher::{Array, BlockCipherEncrypt};
use aes::{Aes128, Aes256};
use aes_gcm::{Aes128Gcm, Aes256Gcm};
use chacha20poly1305::ChaCha20Poly1305;
use rustls::crypto::cipher::{AeadKey, Iv, Nonce};
use rustls::crypto::{CipherSuiteCommon, CryptoProvider};
use rustls::{quic, Error, SupportedCipherSuite, Tls13CipherSuite};

const TAG_LEN: usize = 16;
const SAMPLE_LEN: usize = 16;

// RFC 9001 Section 6.6 confidentiality & integrity limits (matches rustls ring/aws-lc-rs).
const AES_GCM_CONFIDENTIALITY_LIMIT: u64 = 1 << 23;
const AES_GCM_INTEGRITY_LIMIT: u64 = 1 << 52;
const CHACHA20_CONFIDENTIALITY_LIMIT: u64 = u64::MAX;
const CHACHA20_INTEGRITY_LIMIT: u64 = 1 << 36;

const fn extract_tls13(suite: SupportedCipherSuite) -> &'static Tls13CipherSuite {
    match suite {
        SupportedCipherSuite::Tls13(s) => s,
        _ => panic!("expected TLS 1.3 cipher suite"),
    }
}

const BASE_AES_128_GCM: &Tls13CipherSuite =
    extract_tls13(rustls_rustcrypto::TLS13_AES_128_GCM_SHA256);
const BASE_AES_256_GCM: &Tls13CipherSuite =
    extract_tls13(rustls_rustcrypto::TLS13_AES_256_GCM_SHA384);
const BASE_CHACHA20_POLY1305: &Tls13CipherSuite =
    extract_tls13(rustls_rustcrypto::TLS13_CHACHA20_POLY1305_SHA256);

const fn clone_common(c: &CipherSuiteCommon) -> CipherSuiteCommon {
    CipherSuiteCommon {
        suite: c.suite,
        hash_provider: c.hash_provider,
        confidentiality_limit: c.confidentiality_limit,
    }
}

pub static TLS13_AES_128_GCM_SHA256: Tls13CipherSuite = Tls13CipherSuite {
    common: clone_common(&BASE_AES_128_GCM.common),
    hkdf_provider: BASE_AES_128_GCM.hkdf_provider,
    aead_alg: BASE_AES_128_GCM.aead_alg,
    quic: Some(&Aes128GcmQuicAlg),
};

pub static TLS13_AES_256_GCM_SHA384: Tls13CipherSuite = Tls13CipherSuite {
    common: clone_common(&BASE_AES_256_GCM.common),
    hkdf_provider: BASE_AES_256_GCM.hkdf_provider,
    aead_alg: BASE_AES_256_GCM.aead_alg,
    quic: Some(&Aes256GcmQuicAlg),
};

pub static TLS13_CHACHA20_POLY1305_SHA256: Tls13CipherSuite = Tls13CipherSuite {
    common: clone_common(&BASE_CHACHA20_POLY1305.common),
    hkdf_provider: BASE_CHACHA20_POLY1305.hkdf_provider,
    aead_alg: BASE_CHACHA20_POLY1305.aead_alg,
    quic: Some(&ChaCha20Poly1305QuicAlg),
};

/// Returns a pure-Rust `rustls::crypto::CryptoProvider` with full RFC 9001 QUIC support.
pub fn provider() -> CryptoProvider {
    let mut base = rustls_rustcrypto::provider();
    base.cipher_suites = vec![
        SupportedCipherSuite::Tls13(&TLS13_AES_128_GCM_SHA256),
        SupportedCipherSuite::Tls13(&TLS13_AES_256_GCM_SHA384),
        SupportedCipherSuite::Tls13(&TLS13_CHACHA20_POLY1305_SHA256),
    ];
    base
}

// ============================================================================
// Header Protection (RFC 9001 Section 5.4)
// ============================================================================

/// Applies or removes RFC 9001 Section 5.4.1 QUIC header protection given a 5-byte mask.
fn apply_header_mask(
    mask: [u8; 5],
    first: &mut u8,
    packet_number: &mut [u8],
    masked: bool,
) -> Result<(), Error> {
    let first_mask = mask[0];
    let pn_mask = &mask[1..];
    if packet_number.len() > pn_mask.len() {
        return Err(Error::General("packet number too long".into()));
    }

    const LONG_HEADER_FORM: u8 = 0x80;
    let bits = if *first & LONG_HEADER_FORM == LONG_HEADER_FORM {
        0x0f // Long header: 4 bits masked
    } else {
        0x1f // Short header: 5 bits masked
    };

    let first_plain = if masked {
        *first ^ (first_mask & bits)
    } else {
        *first
    };
    let pn_len = (first_plain & 0x03) as usize + 1;

    *first ^= first_mask & bits;
    for (dst, m) in packet_number.iter_mut().zip(pn_mask).take(pn_len) {
        *dst ^= *m;
    }
    Ok(())
}

struct Aes128HpKey(Aes128);

impl Aes128HpKey {
    fn new_mask(&self, sample: &[u8]) -> Result<[u8; 5], Error> {
        let mut block = Array::try_from(sample)
            .map_err(|_| Error::General("sample of invalid length".into()))?;
        self.0.encrypt_block(&mut block);
        Ok([block[0], block[1], block[2], block[3], block[4]])
    }
}

impl quic::HeaderProtectionKey for Aes128HpKey {
    fn encrypt_in_place(
        &self,
        sample: &[u8],
        first: &mut u8,
        packet_number: &mut [u8],
    ) -> Result<(), Error> {
        let mask = self.new_mask(sample)?;
        apply_header_mask(mask, first, packet_number, false)
    }

    fn decrypt_in_place(
        &self,
        sample: &[u8],
        first: &mut u8,
        packet_number: &mut [u8],
    ) -> Result<(), Error> {
        let mask = self.new_mask(sample)?;
        apply_header_mask(mask, first, packet_number, true)
    }

    #[inline]
    fn sample_len(&self) -> usize {
        SAMPLE_LEN
    }
}

struct Aes256HpKey(Aes256);

impl Aes256HpKey {
    fn new_mask(&self, sample: &[u8]) -> Result<[u8; 5], Error> {
        let mut block = Array::try_from(sample)
            .map_err(|_| Error::General("sample of invalid length".into()))?;
        self.0.encrypt_block(&mut block);
        Ok([block[0], block[1], block[2], block[3], block[4]])
    }
}

impl quic::HeaderProtectionKey for Aes256HpKey {
    fn encrypt_in_place(
        &self,
        sample: &[u8],
        first: &mut u8,
        packet_number: &mut [u8],
    ) -> Result<(), Error> {
        let mask = self.new_mask(sample)?;
        apply_header_mask(mask, first, packet_number, false)
    }

    fn decrypt_in_place(
        &self,
        sample: &[u8],
        first: &mut u8,
        packet_number: &mut [u8],
    ) -> Result<(), Error> {
        let mask = self.new_mask(sample)?;
        apply_header_mask(mask, first, packet_number, true)
    }

    #[inline]
    fn sample_len(&self) -> usize {
        SAMPLE_LEN
    }
}

/// Computes one RFC 8439 Section 2.3 ChaCha20 keystream block without panicking on `counter == u32::MAX`.
fn chacha20_block(key: &[u8; 32], counter: u32, nonce: &[u8; 12]) -> [u8; 64] {
    #[inline]
    fn qr(s: &mut [u32; 16], a: usize, b: usize, c: usize, d: usize) {
        s[a] = s[a].wrapping_add(s[b]);
        s[d] ^= s[a];
        s[d] = s[d].rotate_left(16);
        s[c] = s[c].wrapping_add(s[d]);
        s[b] ^= s[c];
        s[b] = s[b].rotate_left(12);
        s[a] = s[a].wrapping_add(s[b]);
        s[d] ^= s[a];
        s[d] = s[d].rotate_left(8);
        s[c] = s[c].wrapping_add(s[d]);
        s[b] ^= s[c];
        s[b] = s[b].rotate_left(7);
    }

    let mut initial = [0u32; 16];
    initial[0] = 0x6170_7865;
    initial[1] = 0x3320_646e;
    initial[2] = 0x7962_2d32;
    initial[3] = 0x6b20_6574;
    for i in 0..8 {
        initial[4 + i] = u32::from_le_bytes(key[i * 4..i * 4 + 4].try_into().unwrap());
    }
    initial[12] = counter;
    for i in 0..3 {
        initial[13 + i] = u32::from_le_bytes(nonce[i * 4..i * 4 + 4].try_into().unwrap());
    }

    let mut state = initial;
    for _ in 0..10 {
        // Column rounds
        qr(&mut state, 0, 4, 8, 12);
        qr(&mut state, 1, 5, 9, 13);
        qr(&mut state, 2, 6, 10, 14);
        qr(&mut state, 3, 7, 11, 15);
        // Diagonal rounds
        qr(&mut state, 0, 5, 10, 15);
        qr(&mut state, 1, 6, 11, 12);
        qr(&mut state, 2, 7, 8, 13);
        qr(&mut state, 3, 4, 9, 14);
    }

    let mut out = [0u8; 64];
    for i in 0..16 {
        let w = state[i].wrapping_add(initial[i]).to_le_bytes();
        out[i * 4..i * 4 + 4].copy_from_slice(&w);
    }
    out
}

struct ChaCha20HpKey([u8; 32]);

impl ChaCha20HpKey {
    fn new_mask(&self, sample: &[u8]) -> Result<[u8; 5], Error> {
        if sample.len() != SAMPLE_LEN {
            return Err(Error::General("sample of invalid length".into()));
        }
        // RFC 9001 Section 5.4.4: counter = sample[0..4] (LE u32), nonce = sample[4..16]
        let counter = u32::from_le_bytes(sample[0..4].try_into().unwrap());
        let nonce: [u8; 12] = sample[4..16].try_into().unwrap();
        let block = chacha20_block(&self.0, counter, &nonce);
        Ok([block[0], block[1], block[2], block[3], block[4]])
    }
}

impl quic::HeaderProtectionKey for ChaCha20HpKey {
    fn encrypt_in_place(
        &self,
        sample: &[u8],
        first: &mut u8,
        packet_number: &mut [u8],
    ) -> Result<(), Error> {
        let mask = self.new_mask(sample)?;
        apply_header_mask(mask, first, packet_number, false)
    }

    fn decrypt_in_place(
        &self,
        sample: &[u8],
        first: &mut u8,
        packet_number: &mut [u8],
    ) -> Result<(), Error> {
        let mask = self.new_mask(sample)?;
        apply_header_mask(mask, first, packet_number, true)
    }

    #[inline]
    fn sample_len(&self) -> usize {
        SAMPLE_LEN
    }
}

// ============================================================================
// Packet Protection (RFC 9001 Section 5.3 + QUIC Multipath draft)
// ============================================================================

struct AeadPacketKey<C> {
    cipher: C,
    iv: Iv,
    confidentiality_limit: u64,
    integrity_limit: u64,
}

impl<C> AeadPacketKey<C>
where
    C: AeadInOut<NonceSize = aead::consts::U12, TagSize = aead::consts::U16> + Send + Sync,
{
    fn encrypt_with_nonce(
        &self,
        nonce: [u8; 12],
        header: &[u8],
        payload: &mut [u8],
    ) -> Result<quic::Tag, Error> {
        let tag = self
            .cipher
            .encrypt_inout_detached(&nonce.into(), header, payload.into())
            .map_err(|_| Error::EncryptError)?;
        Ok(quic::Tag::from(tag.as_slice()))
    }

    fn decrypt_with_nonce<'a>(
        &self,
        nonce: [u8; 12],
        header: &[u8],
        payload: &'a mut [u8],
    ) -> Result<&'a [u8], Error> {
        if payload.len() < TAG_LEN {
            return Err(Error::DecryptError);
        }
        let plain_len = payload.len() - TAG_LEN;
        let (msg, tag_slice) = payload.split_at_mut(plain_len);
        let tag_arr: [u8; TAG_LEN] = (*tag_slice)
            .try_into()
            .map_err(|_| Error::DecryptError)?;
        self.cipher
            .decrypt_inout_detached(&nonce.into(), header, msg.into(), &tag_arr.into())
            .map_err(|_| Error::DecryptError)?;
        Ok(&payload[..plain_len])
    }
}

impl<C> quic::PacketKey for AeadPacketKey<C>
where
    C: AeadInOut<NonceSize = aead::consts::U12, TagSize = aead::consts::U16> + Send + Sync,
{
    fn encrypt_in_place(
        &self,
        packet_number: u64,
        header: &[u8],
        payload: &mut [u8],
    ) -> Result<quic::Tag, Error> {
        self.encrypt_with_nonce(Nonce::new(&self.iv, packet_number).0, header, payload)
    }

    fn encrypt_in_place_for_path(
        &self,
        path_id: u32,
        packet_number: u64,
        header: &[u8],
        payload: &mut [u8],
    ) -> Result<quic::Tag, Error> {
        self.encrypt_with_nonce(
            Nonce::for_path(path_id, &self.iv, packet_number).0,
            header,
            payload,
        )
    }

    fn decrypt_in_place<'a>(
        &self,
        packet_number: u64,
        header: &[u8],
        payload: &'a mut [u8],
    ) -> Result<&'a [u8], Error> {
        self.decrypt_with_nonce(Nonce::new(&self.iv, packet_number).0, header, payload)
    }

    fn decrypt_in_place_for_path<'a>(
        &self,
        path_id: u32,
        packet_number: u64,
        header: &[u8],
        payload: &'a mut [u8],
    ) -> Result<&'a [u8], Error> {
        self.decrypt_with_nonce(
            Nonce::for_path(path_id, &self.iv, packet_number).0,
            header,
            payload,
        )
    }

    #[inline]
    fn tag_len(&self) -> usize {
        TAG_LEN
    }

    fn confidentiality_limit(&self) -> u64 {
        self.confidentiality_limit
    }

    fn integrity_limit(&self) -> u64 {
        self.integrity_limit
    }
}

// ============================================================================
// rustls::quic::Algorithm Implementations
// ============================================================================

struct Aes128GcmQuicAlg;

impl quic::Algorithm for Aes128GcmQuicAlg {
    fn packet_key(&self, key: AeadKey, iv: Iv) -> Box<dyn quic::PacketKey> {
        Box::new(AeadPacketKey {
            cipher: Aes128Gcm::new_from_slice(key.as_ref()).expect("16-byte AES-128 key"),
            iv,
            confidentiality_limit: AES_GCM_CONFIDENTIALITY_LIMIT,
            integrity_limit: AES_GCM_INTEGRITY_LIMIT,
        })
    }

    fn header_protection_key(&self, key: AeadKey) -> Box<dyn quic::HeaderProtectionKey> {
        Box::new(Aes128HpKey(
            Aes128::new_from_slice(key.as_ref()).expect("16-byte AES-128 HP key"),
        ))
    }

    fn aead_key_len(&self) -> usize {
        16
    }

    fn fips(&self) -> bool {
        false
    }
}

struct Aes256GcmQuicAlg;

impl quic::Algorithm for Aes256GcmQuicAlg {
    fn packet_key(&self, key: AeadKey, iv: Iv) -> Box<dyn quic::PacketKey> {
        Box::new(AeadPacketKey {
            cipher: Aes256Gcm::new_from_slice(key.as_ref()).expect("32-byte AES-256 key"),
            iv,
            confidentiality_limit: AES_GCM_CONFIDENTIALITY_LIMIT,
            integrity_limit: AES_GCM_INTEGRITY_LIMIT,
        })
    }

    fn header_protection_key(&self, key: AeadKey) -> Box<dyn quic::HeaderProtectionKey> {
        Box::new(Aes256HpKey(
            Aes256::new_from_slice(key.as_ref()).expect("32-byte AES-256 HP key"),
        ))
    }

    fn aead_key_len(&self) -> usize {
        32
    }

    fn fips(&self) -> bool {
        false
    }
}

struct ChaCha20Poly1305QuicAlg;

impl quic::Algorithm for ChaCha20Poly1305QuicAlg {
    fn packet_key(&self, key: AeadKey, iv: Iv) -> Box<dyn quic::PacketKey> {
        Box::new(AeadPacketKey {
            cipher: ChaCha20Poly1305::new_from_slice(key.as_ref())
                .expect("32-byte ChaCha20 key"),
            iv,
            confidentiality_limit: CHACHA20_CONFIDENTIALITY_LIMIT,
            integrity_limit: CHACHA20_INTEGRITY_LIMIT,
        })
    }

    fn header_protection_key(&self, key: AeadKey) -> Box<dyn quic::HeaderProtectionKey> {
        let arr: [u8; 32] = key.as_ref().try_into().expect("32-byte ChaCha20 HP key");
        Box::new(ChaCha20HpKey(arr))
    }

    fn aead_key_len(&self) -> usize {
        32
    }

    fn fips(&self) -> bool {
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rustls::quic::{Algorithm, Keys, Version};
    use rustls::Side;

    #[test]
    fn rfc9001_initial_v2_aes128_vector() {
        // https://www.ietf.org/archive/id/draft-ietf-quic-v2-10.html#name-sample-packet-protection-2
        let icid = [0x83, 0x94, 0xc8, 0xf0, 0x3e, 0x51, 0x57, 0x08];
        let server = Keys::initial(
            Version::V2,
            &TLS13_AES_128_GCM_SHA256,
            TLS13_AES_128_GCM_SHA256.quic.unwrap(),
            &icid,
            Side::Server,
        );
        let mut server_payload = [
            0x02, 0x00, 0x00, 0x00, 0x00, 0x06, 0x00, 0x40, 0x5a, 0x02, 0x00, 0x00, 0x56, 0x03,
            0x03, 0xee, 0xfc, 0xe7, 0xf7, 0xb3, 0x7b, 0xa1, 0xd1, 0x63, 0x2e, 0x96, 0x67, 0x78,
            0x25, 0xdd, 0xf7, 0x39, 0x88, 0xcf, 0xc7, 0x98, 0x25, 0xdf, 0x56, 0x6d, 0xc5, 0x43,
            0x0b, 0x9a, 0x04, 0x5a, 0x12, 0x00, 0x13, 0x01, 0x00, 0x00, 0x2e, 0x00, 0x33, 0x00,
            0x24, 0x00, 0x1d, 0x00, 0x20, 0x9d, 0x3c, 0x94, 0x0d, 0x89, 0x69, 0x0b, 0x84, 0xd0,
            0x8a, 0x60, 0x99, 0x3c, 0x14, 0x4e, 0xca, 0x68, 0x4d, 0x10, 0x81, 0x28, 0x7c, 0x83,
            0x4d, 0x53, 0x11, 0xbc, 0xf3, 0x2b, 0xb9, 0xda, 0x1a, 0x00, 0x2b, 0x00, 0x02, 0x03,
            0x04,
        ];
        let mut server_header = [
            0xd1, 0x6b, 0x33, 0x43, 0xcf, 0x00, 0x08, 0xf0, 0x67, 0xa5, 0x50, 0x2a, 0x42, 0x62,
            0xb5, 0x00, 0x40, 0x75, 0x00, 0x01,
        ];
        let orig_payload = server_payload;
        let tag = server
            .local
            .packet
            .encrypt_in_place(1, &server_header, &mut server_payload)
            .unwrap();
        let (first, rest) = server_header.split_at_mut(1);
        let rest_len = rest.len();
        server
            .local
            .header
            .encrypt_in_place(&server_payload[2..18], &mut first[0], &mut rest[rest_len - 2..])
            .unwrap();
        let mut server_packet = server_header.to_vec();
        server_packet.extend(server_payload);
        server_packet.extend(tag.as_ref());
        let expected_server_packet = [
            0xdc, 0x6b, 0x33, 0x43, 0xcf, 0x00, 0x08, 0xf0, 0x67, 0xa5, 0x50, 0x2a, 0x42, 0x62,
            0xb5, 0x00, 0x40, 0x75, 0xd9, 0x2f, 0xaa, 0xf1, 0x6f, 0x05, 0xd8, 0xa4, 0x39, 0x8c,
            0x47, 0x08, 0x96, 0x98, 0xba, 0xee, 0xa2, 0x6b, 0x91, 0xeb, 0x76, 0x1d, 0x9b, 0x89,
            0x23, 0x7b, 0xbf, 0x87, 0x26, 0x30, 0x17, 0x91, 0x53, 0x58, 0x23, 0x00, 0x35, 0xf7,
            0xfd, 0x39, 0x45, 0xd8, 0x89, 0x65, 0xcf, 0x17, 0xf9, 0xaf, 0x6e, 0x16, 0x88, 0x6c,
            0x61, 0xbf, 0xc7, 0x03, 0x10, 0x6f, 0xba, 0xf3, 0xcb, 0x4c, 0xfa, 0x52, 0x38, 0x2d,
            0xd1, 0x6a, 0x39, 0x3e, 0x42, 0x75, 0x75, 0x07, 0x69, 0x80, 0x75, 0xb2, 0xc9, 0x84,
            0xc7, 0x07, 0xf0, 0xa0, 0x81, 0x2d, 0x8c, 0xd5, 0xa6, 0x88, 0x1e, 0xaf, 0x21, 0xce,
            0xda, 0x98, 0xf4, 0xbd, 0x23, 0xf6, 0xfe, 0x1a, 0x3e, 0x2c, 0x43, 0xed, 0xd9, 0xce,
            0x7c, 0xa8, 0x4b, 0xed, 0x85, 0x21, 0xe2, 0xe1, 0x40,
        ];
        assert_eq!(server_packet[..], expected_server_packet[..]);

        // Now decrypt on the client side using remote keys
        let client = Keys::initial(
            Version::V2,
            &TLS13_AES_128_GCM_SHA256,
            TLS13_AES_128_GCM_SHA256.quic.unwrap(),
            &icid,
            Side::Client,
        );
        let header_len = server_header.len();
        let (hdr, body) = server_packet.split_at_mut(header_len);
        let (first, rest) = hdr.split_at_mut(1);
        let rlen = rest.len();
        client
            .remote
            .header
            .decrypt_in_place(&body[2..18], &mut first[0], &mut rest[rlen - 2..])
            .unwrap();
        let plain = client.remote.packet.decrypt_in_place(1, hdr, body).unwrap();
        assert_eq!(plain, &orig_payload[..]);
    }

    #[test]
    fn rfc9001_chacha20_short_packet_and_max_counter() {
        // RFC 9001 Appendix A.5 (ChaCha20-Poly1305 Short Header Packet)
        let hp_key = ChaCha20HpKey([
            0x25, 0xa2, 0x82, 0xb9, 0xe8, 0x2f, 0x06, 0xf2, 0x1f, 0x48, 0x89, 0x17, 0xa4, 0xfc,
            0x8f, 0x1b, 0x73, 0x57, 0x36, 0x85, 0x60, 0x85, 0x97, 0xd0, 0xef, 0xcb, 0x07, 0x6b,
            0x0a, 0xb7, 0xa7, 0xa4,
        ]);
        let key = AeadKey::from([
            0xc6, 0xd9, 0x8f, 0xf3, 0x44, 0x1c, 0x3f, 0xe1, 0xb2, 0x18, 0x20, 0x94, 0xf6, 0x9c,
            0xaa, 0x2e, 0xd4, 0xb7, 0x16, 0xb6, 0x54, 0x88, 0x96, 0x0a, 0x7a, 0x98, 0x49, 0x79,
            0xfb, 0x23, 0xe1, 0xc8,
        ]);
        let iv = Iv::new([
            0xe0, 0x45, 0x9b, 0x34, 0x74, 0xbd, 0xd0, 0xe4, 0x4a, 0x41, 0xc1, 0x44,
        ]);
        let packet = ChaCha20Poly1305QuicAlg.packet_key(key, iv);
        const PN: u64 = 654360564;
        const PLAIN: &[u8] = &[0x42, 0x00, 0xbf, 0xf4, 0x01];
        const EXPECTED: &[u8] = &[
            0x4c, 0xfe, 0x41, 0x89, 0x65, 0x5e, 0x5c, 0xd5, 0x5c, 0x41, 0xf6, 0x90, 0x80, 0x57,
            0x5d, 0x79, 0x99, 0xc2, 0x5a, 0x5b, 0xfb,
        ];

        let mut buf = PLAIN.to_vec();
        let (header, payload) = buf.split_at_mut(4);
        let tag = packet.encrypt_in_place(PN, header, payload).unwrap();
        buf.extend_from_slice(tag.as_ref());

        let (header, sample) = buf.split_at_mut(5);
        let (first, rest) = header.split_at_mut(1);
        quic::HeaderProtectionKey::encrypt_in_place(&hp_key, &sample[..16], &mut first[0], rest)
            .unwrap();
        assert_eq!(buf.as_slice(), EXPECTED);

        // Decrypt back
        let (header, sample) = buf.split_at_mut(5);
        let (first, rest) = header.split_at_mut(1);
        quic::HeaderProtectionKey::decrypt_in_place(&hp_key, &sample[..16], &mut first[0], rest)
            .unwrap();
        let (header, payload_tag) = buf.split_at_mut(4);
        let plain = packet.decrypt_in_place(PN, header, payload_tag).unwrap();
        assert_eq!(plain, &PLAIN[4..]);

        // Edge case: sample counter == u32::MAX must not panic
        let max_sample = [0xffu8; 16];
        let mut first = 0x42u8;
        let mut pn = [0x01u8, 0x02, 0x03];
        quic::HeaderProtectionKey::encrypt_in_place(&hp_key, &max_sample, &mut first, &mut pn)
            .unwrap();
        quic::HeaderProtectionKey::decrypt_in_place(&hp_key, &max_sample, &mut first, &mut pn)
            .unwrap();
        assert_eq!(first, 0x42);
        assert_eq!(pn, [0x01, 0x02, 0x03]);
    }

    #[test]
    fn aes256_gcm_and_multipath_roundtrip() {
        let key_bytes = [0x5au8; 32];
        let iv = Iv::new([0xa5u8; 12]);
        let pkt = Aes256GcmQuicAlg.packet_key(AeadKey::from(key_bytes), iv);
        let hp = Aes256GcmQuicAlg.header_protection_key(AeadKey::from(key_bytes));

        for path_id in [0u32, 1, 2, 0xaead] {
            let mut buf = b"OpenUU WebRTC + Iroh QUIC test payload".to_vec();
            let orig = buf.clone();
            let tag = pkt
                .encrypt_in_place_for_path(path_id, 42, b"quic-hdr", &mut buf)
                .unwrap();
            buf.extend_from_slice(tag.as_ref());
            let plain = pkt
                .decrypt_in_place_for_path(path_id, 42, b"quic-hdr", &mut buf)
                .unwrap();
            assert_eq!(plain, orig.as_slice());
        }

        let sample = [0x11u8; 16];
        let mut first = 0xc3u8;
        let mut pn = [0x12, 0x34, 0x56, 0x78];
        hp.encrypt_in_place(&sample, &mut first, &mut pn).unwrap();
        hp.decrypt_in_place(&sample, &mut first, &mut pn).unwrap();
        assert_eq!(first, 0xc3);
        assert_eq!(pn, [0x12, 0x34, 0x56, 0x78]);
    }

    #[test]
    fn truncated_payload_returns_decrypt_error_without_panic() {
        let keys = Keys::initial(
            Version::V1,
            &TLS13_AES_128_GCM_SHA256,
            TLS13_AES_128_GCM_SHA256.quic.unwrap(),
            &[1, 2, 3, 4, 5, 6, 7, 8],
            Side::Client,
        );
        let mut short = [1u8; 8];
        assert!(keys.remote.packet.decrypt_in_place(0, b"hdr", &mut short).is_err());
    }
}
