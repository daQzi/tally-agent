use std::collections::{HashMap, HashSet, VecDeque};
use std::io::{Read, Write};
use std::net::{IpAddr, Ipv6Addr, SocketAddr, UdpSocket};
use std::path::PathBuf;
use std::str::FromStr;
use std::sync::{Arc, Once};
use std::time::{Duration, Instant};

use bytes::Bytes;
use iroh::{EndpointAddr, PublicKey, Signature};
use quinn::crypto::rustls::{QuicClientConfig, QuicServerConfig};
use quinn::{Connection, Endpoint, EndpointConfig, RecvStream, SendStream, TransportConfig, VarInt};
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{DigitallySignedStruct, SignatureScheme};
use serde::{Deserialize, Serialize};
use tokio::sync::{mpsc, watch};
use tracing::{debug, warn};

use crate::error::{OpenUUError, Result};
use crate::identity::{sha256_hex, DeviceIdentity};
use crate::protocol::{
    decode_control_payload, encode_control, pb, AudioFrame, StreamType, VideoFrame,
    AUDIO_FLAG_CONFIG, AUDIO_HEADER_LEN, MAX_CONTROL_FRAME_LEN, PROTOCOL_VERSION, VIDEO_HEADER_LEN,
};
use crate::video_pacing::{PathSample, VideoPacer, VideoPath};
use crate::wan::{
    inspect_iroh_connection, is_lan_or_private_ip, is_tailscale_ip, LinkMode, LinkTelemetry,
    PinRateLimiter, ALPN_OPENUU,
};
use crate::webrtc_p2p::{
    accept_browser_webrtc_offer, WebRtcBridgeHandle, DC_KIND_AUDIO, DC_KIND_VIDEO,
};

static CRYPTO_INIT: Once = Once::new();

pub fn init_crypto() {
    CRYPTO_INIT.call_once(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
    });
}

/// Verifies peer TLS 1.3 signature; if `expected_fingerprint` is provided (returning TrustedPeer),
/// enforces exact SHA-256 certificate fingerprint pinning to defeat MITM on public networks.
#[derive(Debug)]
pub(crate) struct PinnedOrTofuVerifier {
    pub(crate) expected_fingerprint: Option<String>,
}

impl ServerCertVerifier for PinnedOrTofuVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> std::result::Result<ServerCertVerified, rustls::Error> {
        if let Some(expected) = &self.expected_fingerprint {
            if !expected.is_empty() {
                let actual = sha256_hex(end_entity.as_ref());
                if !actual.eq_ignore_ascii_case(expected) {
                    return Err(rustls::Error::General(format!(
                        "TLS certificate fingerprint mismatch: expected {expected}, got {actual}"
                    )));
                }
            }
        }
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &rustls::crypto::ring::default_provider().signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &rustls::crypto::ring::default_provider().signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        rustls::crypto::ring::default_provider()
            .signature_verification_algorithms
            .supported_schemes()
    }
}

/// Low-latency LAN QUIC profile using Cubic congestion control, tight anti-Bufferbloat windows,
/// and automatic PMTUD starting at 1350 bytes for minimal LAN frame fragmentation.
pub(crate) fn lan_transport_config() -> Arc<TransportConfig> {
    let mut cfg = TransportConfig::default();
    cfg.keep_alive_interval(Some(Duration::from_secs(2)));
    cfg.max_idle_timeout(Some(Duration::from_secs(8).try_into().unwrap()));
    cfg.stream_receive_window(VarInt::from_u32(2 * 1024 * 1024));
    cfg.receive_window(VarInt::from_u32(3 * 1024 * 1024));
    cfg.send_window(1536 * 1024);
    cfg.initial_rtt(Duration::from_millis(4));
    cfg.initial_mtu(1350);
    cfg.min_mtu(1200);
    cfg.mtu_discovery_config(Some(quinn::MtuDiscoveryConfig::default()));
    let mut cubic = quinn::congestion::CubicConfig::default();
    cubic.initial_window(512 * 1024);
    cfg.congestion_controller_factory(Arc::new(cubic));
    Arc::new(cfg)
}

/// WAN / Public IPv6 / P2P / Tailscale direct QUIC profile using Cubic congestion control,
/// tight anti-Bufferbloat send window (768 KiB), and safe PMTUD from 1200 bytes.
pub(crate) fn wan_transport_config() -> Arc<TransportConfig> {
    let mut cfg = TransportConfig::default();
    cfg.keep_alive_interval(Some(Duration::from_secs(4)));
    cfg.max_idle_timeout(Some(Duration::from_secs(20).try_into().unwrap()));
    cfg.stream_receive_window(VarInt::from_u32(1024 * 1024));
    cfg.receive_window(VarInt::from_u32(2 * 1024 * 1024));
    cfg.send_window(768 * 1024);
    cfg.initial_rtt(Duration::from_millis(25));
    cfg.initial_mtu(1200);
    cfg.min_mtu(1200);
    cfg.mtu_discovery_config(Some(quinn::MtuDiscoveryConfig::default()));
    cfg.congestion_controller_factory(Arc::new(quinn::congestion::CubicConfig::default()));
    Arc::new(cfg)
}

/// Tunes a UDP socket for real-time interactive remote desktop streaming:
/// - Enlarges kernel send/recv buffers (`2 MiB -> 1 MiB -> 512 KiB`) to eliminate UDP tail drops on IDR bursts.
/// - Marks DSCP AF41 (`0x88`, ECN=0) so Wi-Fi WMM maps packets into `AC_VI` (Video queue).
pub(crate) fn configure_low_latency_udp_socket(
    sock: &socket2::SockRef<'_>,
    is_ipv6: bool,
    mark_dscp: bool,
) {
    for size in [2 * 1024 * 1024usize, 1024 * 1024, 512 * 1024] {
        if sock.set_send_buffer_size(size).is_ok() {
            break;
        }
    }
    for size in [2 * 1024 * 1024usize, 1024 * 1024, 512 * 1024] {
        if sock.set_recv_buffer_size(size).is_ok() {
            break;
        }
    }
    if mark_dscp {
        const DSCP_AF41_TOS: u32 = 0x88;
        if !is_ipv6 {
            let _ = sock.set_tos(DSCP_AF41_TOS);
        } else {
            #[cfg(any(
                target_os = "android",
                target_os = "linux",
                target_os = "macos",
                target_os = "freebsd",
                target_os = "netbsd",
                target_os = "openbsd",
                target_os = "dragonfly"
            ))]
            {
                let _ = sock.set_tclass_v6(DSCP_AF41_TOS);
            }
            let _ = sock.set_tos(DSCP_AF41_TOS);
        }
    }
}

fn bind_tuned_udp(bind_addr: SocketAddr, mark_dscp: bool) -> std::io::Result<UdpSocket> {
    let sock = socket2::Socket::new(
        socket2::Domain::for_address(bind_addr),
        socket2::Type::DGRAM,
        Some(socket2::Protocol::UDP),
    )?;
    sock.set_nonblocking(true)?;
    configure_low_latency_udp_socket(&socket2::SockRef::from(&sock), bind_addr.is_ipv6(), mark_dscp);
    sock.bind(&bind_addr.into())?;
    Ok(sock.into())
}

// ============================================================================
// Unified QUIC Stream & Connection Abstraction (LAN Quinn + WAN Iroh)
// ============================================================================

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ControlRoute {
    Normal,
    BypassWebRtc,
    SignalingOnly,
}

#[derive(Clone)]
pub enum SessionBackend {
    Quinn(Connection),
    Iroh(iroh::endpoint::Connection),
}

pub(crate) enum BackendSendStream {
    Quinn(SendStream),
    Iroh(iroh::endpoint::SendStream),
}

pub(crate) enum BackendRecvStream {
    Quinn(RecvStream),
    Iroh(iroh::endpoint::RecvStream),
}

impl SessionBackend {
    fn video_path_sample(&self) -> Option<PathSample> {
        let mode = self.link_telemetry().mode;
        match self {
            Self::Quinn(c) => {
                let stats = c.stats();
                Some(PathSample {
                    path: VideoPath::Direct(c.stable_id()),
                    rtt: c.rtt(),
                    lan: mode == LinkMode::Lan,
                    is_relay: mode == LinkMode::WanRelay,
                    sent: stats.udp_tx.bytes,
                    lost: stats.path.lost_bytes,
                    estimate_bps: None,
                })
            }
            Self::Iroh(c) => {
                let paths = c.paths();
                let path = paths.iter().find(|p| p.is_selected())?;
                let stats = path.stats();
                Some(PathSample {
                    path: VideoPath::Iroh(path.id()),
                    rtt: path.rtt(),
                    lan: mode == LinkMode::Lan,
                    is_relay: mode == LinkMode::WanRelay || path.is_relay(),
                    sent: stats.sent_bytes,
                    lost: stats.lost_bytes,
                    estimate_bps: stats.bandwidth_estimate,
                })
            }
        }
    }

    async fn open_uni(&self) -> Result<BackendSendStream> {
        match self {
            Self::Quinn(c) => Ok(BackendSendStream::Quinn(c.open_uni().await?)),
            Self::Iroh(c) => c
                .open_uni()
                .await
                .map(BackendSendStream::Iroh)
                .map_err(|e| OpenUUError::Wan(format!("iroh open_uni failed: {e}"))),
        }
    }

    async fn accept_uni(&self) -> Result<BackendRecvStream> {
        match self {
            Self::Quinn(c) => Ok(BackendRecvStream::Quinn(c.accept_uni().await?)),
            Self::Iroh(c) => c
                .accept_uni()
                .await
                .map(BackendRecvStream::Iroh)
                .map_err(|e| OpenUUError::Wan(format!("iroh accept_uni failed: {e}"))),
        }
    }

    fn export_channel_binding(&self) -> Option<[u8; 32]> {
        let mut out = [0u8; 32];
        let ok = match self {
            Self::Quinn(c) => c
                .export_keying_material(&mut out, b"openuu-auth-v1", b"")
                .is_ok(),
            Self::Iroh(c) => c
                .export_keying_material(&mut out, b"openuu-auth-v1", b"")
                .is_ok(),
        };
        if ok {
            Some(out)
        } else {
            None
        }
    }

    pub(crate) fn export_holepunch_key(&self) -> Option<[u8; 32]> {
        let mut out = [0u8; 32];
        let ok = match self {
            Self::Quinn(c) => c
                .export_keying_material(&mut out, b"openuu-holepunch-v1", b"")
                .is_ok(),
            Self::Iroh(c) => c
                .export_keying_material(&mut out, b"openuu-holepunch-v1", b"")
                .is_ok(),
        };
        if ok {
            Some(out)
        } else {
            None
        }
    }

    fn close(&self, code: u32, reason: &[u8]) {
        match self {
            Self::Quinn(c) => c.close(code.into(), reason),
            Self::Iroh(c) => c.close(code.into(), reason),
        }
    }

    fn pairing_close_reason(&self) -> Option<&'static str> {
        let code = match self {
            Self::Quinn(c) => match c.close_reason()? {
                quinn::ConnectionError::ApplicationClosed(close) => close.error_code.into_inner(),
                _ => return None,
            },
            Self::Iroh(c) => match c.close_reason()? {
                iroh::endpoint::ConnectionError::ApplicationClosed(close) => close.error_code.into_inner(),
                _ => return None,
            },
        };
        match code {
            1 => Some(crate::wan::UNIFIED_AUTH_OR_CODE_ERR),
            2 => Some(crate::wan::RATE_LIMIT_ERR),
            _ => None,
        }
    }

    pub fn link_telemetry(&self) -> LinkTelemetry {
        match self {
            Self::Quinn(c) => {
                let addr = c.remote_address();
                let mode = if is_tailscale_ip(addr.ip()) {
                    LinkMode::Tailscale
                } else if is_lan_or_private_ip(addr.ip()) {
                    LinkMode::Lan
                } else {
                    LinkMode::WanDirect
                };
                let rtt_ms = c.rtt().as_millis().min(9999) as u32;
                LinkTelemetry {
                    mode,
                    rtt_ms,
                    remote_addr: addr.to_string(),
                }
            }
            Self::Iroh(c) => inspect_iroh_connection(c),
        }
    }

    pub fn detailed_transport_metrics(&self) -> (LinkTelemetry, String, bool, u32, u64, u64) {
        match self {
            Self::Quinn(c) => {
                let tel = self.link_telemetry();
                let addr = c.remote_address();
                let is_v6 = addr.is_ipv6();
                let proto = match (tel.mode, is_v6) {
                    (LinkMode::Tailscale, true) => "QUIC Tailscale (IPv6 UDP)",
                    (LinkMode::Tailscale, false) => "QUIC Tailscale (IPv4 UDP)",
                    (LinkMode::Lan, true) => "QUIC LAN (IPv6 UDP)",
                    (LinkMode::Lan, false) => "QUIC LAN (IPv4 UDP)",
                    (_, true) => "QUIC Direct (IPv6 UDP)",
                    (_, false) => "QUIC Direct (IPv4 UDP)",
                };
                let st = c.stats();
                (
                    tel,
                    proto.to_string(),
                    is_v6,
                    1,
                    st.path.sent_packets,
                    st.path.lost_packets,
                )
            }
            Self::Iroh(c) => {
                let tel = inspect_iroh_connection(c);
                let paths = c.paths();
                let cand_cnt = (paths.len() as u32).max(1);
                let selected = paths
                    .iter()
                    .find(|p| p.is_selected())
                    .or_else(|| paths.iter().next());
                if let Some(p) = selected {
                    let pst = p.stats();
                    if p.is_relay() {
                        (
                            tel,
                            "Iroh Relay (HTTPS/QUIC)".to_string(),
                            false,
                            cand_cnt,
                            pst.sent_packets,
                            pst.lost_packets,
                        )
                    } else if let iroh::TransportAddr::Ip(sa) = p.remote_addr() {
                        let is_v6 = sa.is_ipv6();
                        let proto = if is_tailscale_ip(sa.ip()) {
                            "Iroh Tailscale P2P (UDP)"
                        } else if is_lan_or_private_ip(sa.ip()) {
                            "Iroh LAN P2P (UDP)"
                        } else if is_v6 {
                            "Iroh P2P (IPv6 Direct)"
                        } else {
                            "Iroh P2P (IPv4 Hole-Punch)"
                        };
                        (
                            tel,
                            proto.to_string(),
                            is_v6,
                            cand_cnt,
                            pst.sent_packets,
                            pst.lost_packets,
                        )
                    } else {
                        (
                            tel,
                            "Iroh P2P".to_string(),
                            false,
                            cand_cnt,
                            pst.sent_packets,
                            pst.lost_packets,
                        )
                    }
                } else {
                    (tel, "Iroh Relay".to_string(), false, cand_cnt, 0, 0)
                }
            }
        }
    }
}

impl BackendSendStream {
    // Prioritize interactive control (+10) and audio (+5) ahead of video (0) and
    // bulk file blobs (-5) on BOTH Direct Quinn and WAN/Relay Iroh connections.
    fn set_priority(&self, priority: i32) {
        match self {
            Self::Quinn(s) => {
                let _ = s.set_priority(priority);
            }
            Self::Iroh(s) => {
                let _ = s.set_priority(priority);
            }
        }
    }

    async fn write_all(&mut self, bytes: &[u8]) -> Result<()> {
        match self {
            Self::Quinn(s) => Ok(s.write_all(bytes).await?),
            Self::Iroh(s) => s
                .write_all(bytes)
                .await
                .map_err(|e| OpenUUError::Wan(format!("iroh write failed: {e}"))),
        }
    }

    fn finish(&mut self) {
        match self {
            Self::Quinn(s) => {
                let _ = s.finish();
            }
            Self::Iroh(s) => {
                let _ = s.finish();
            }
        }
    }

    fn reset_zero(&mut self) {
        match self {
            Self::Quinn(s) => {
                let _ = s.reset(0u32.into());
            }
            Self::Iroh(s) => {
                let _ = s.reset(0u32.into());
            }
        }
    }
}

impl BackendRecvStream {
    pub(crate) async fn read_exact(&mut self, buf: &mut [u8]) -> Result<()> {
        match self {
            Self::Quinn(s) => Ok(s.read_exact(buf).await?),
            Self::Iroh(s) => s
                .read_exact(buf)
                .await
                .map_err(|e| OpenUUError::Wan(format!("iroh read_exact failed: {e}"))),
        }
    }

    async fn read_chunk(&mut self, buf: &mut [u8]) -> Result<Option<usize>> {
        match self {
            Self::Quinn(s) => s
                .read(buf)
                .await
                .map_err(|e| OpenUUError::Protocol(format!("quinn read failed: {e}"))),
            Self::Iroh(s) => s
                .read(buf)
                .await
                .map_err(|e| OpenUUError::Wan(format!("iroh read failed: {e}"))),
        }
    }

    fn stop_zero(&mut self) {
        match self {
            Self::Quinn(s) => {
                let _ = s.stop(0u32.into());
            }
            Self::Iroh(s) => {
                let _ = s.stop(0u32.into());
            }
        }
    }
}

static CANCELLED_BLOBS: std::sync::LazyLock<std::sync::Mutex<std::collections::VecDeque<String>>> =
    std::sync::LazyLock::new(|| std::sync::Mutex::new(std::collections::VecDeque::new()));

pub fn cancel_incoming_blob(blob_id: &str) {
    if blob_id.is_empty() {
        return;
    }
    if let Ok(mut guard) = CANCELLED_BLOBS.lock() {
        if !guard.iter().any(|x| x == blob_id) {
            if guard.len() >= 256 {
                guard.pop_front();
            }
            guard.push_back(blob_id.to_string());
        }
    }
}

fn is_blob_cancelled(blob_id: &str) -> bool {
    CANCELLED_BLOBS
        .lock()
        .map(|g| g.iter().any(|x| x == blob_id))
        .unwrap_or(false)
}

/// Sign TLS 1.3 channel-bound authentication token `"<endpoint_id>:<sig_hex>"` so peer identity cannot be
/// spoofed or replayed over either LAN Quinn or WAN Iroh.
fn create_channel_auth_proof(identity: &DeviceIdentity, backend: &SessionBackend) -> String {
    let ep_id = identity.endpoint_id_str();
    let Some(ekm) = backend.export_channel_binding() else {
        return ep_id;
    };
    let mut msg = Vec::with_capacity(32 + identity.device_id.len() + 16);
    msg.extend_from_slice(b"openuu-bind:");
    msg.extend_from_slice(&ekm);
    msg.extend_from_slice(identity.device_id.as_bytes());
    let sig_hex = identity.sign_hex(&msg);
    format!("{ep_id}:{sig_hex}")
}

/// Verify channel-bound proof and return the cryptographically authenticated `EndpointId` (if valid).
fn verify_channel_auth_proof(
    proof: &str,
    claimed_device_id: &str,
    backend: &SessionBackend,
) -> Option<String> {
    // On Iroh connections, TLS 1.3 already mutually authenticated `conn.remote_id()`!
    if let SessionBackend::Iroh(conn) = backend {
        return Some(conn.remote_id().to_string());
    }
    let (ep_id_str, sig_hex) = proof.split_once(':')?;
    let pk = PublicKey::from_str(ep_id_str).ok()?;
    let sig_bytes: [u8; 64] = hex::decode(sig_hex).ok()?.try_into().ok()?;
    let sig = Signature::from_bytes(&sig_bytes);
    let ekm = backend.export_channel_binding()?;
    let mut msg = Vec::with_capacity(32 + claimed_device_id.len() + 16);
    msg.extend_from_slice(b"openuu-bind:");
    msg.extend_from_slice(&ekm);
    msg.extend_from_slice(claimed_device_id.as_bytes());
    pk.verify(&msg, &sig).ok()?;
    Some(pk.to_string())
}

fn extract_quinn_peer_cert_fingerprint(conn: &Connection) -> Option<String> {
    let any = conn.peer_identity()?;
    let certs = any.downcast_ref::<Vec<CertificateDer<'static>>>()?;
    let first = certs.first()?;
    Some(sha256_hex(first.as_ref()))
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct HostDiagSnapshot {
    pub host_name: String,
    pub host_os: String,
    pub active_streams: u32,
    pub target_fps: u32,
    pub dynamic_res_enabled: bool,
    pub has_screen_permission: bool,
    pub has_input_permission: bool,
    pub host_nat_type: String,
    pub host_has_ipv6: bool,
    pub host_tun_detected: bool,
    pub host_tun_interface: String,
    pub host_proxy_detected: bool,
    pub host_proxy_detail: String,
}

impl Default for HostDiagSnapshot {
    fn default() -> Self {
        let local_env = crate::wan::detect_local_network_env();
        Self {
            host_name: String::new(),
            host_os: std::env::consts::OS.to_string(),
            active_streams: 0,
            target_fps: 45,
            dynamic_res_enabled: true,
            has_screen_permission: true,
            has_input_permission: true,
            host_nat_type: "unknown".to_string(),
            host_has_ipv6: local_env.has_global_ipv6,
            host_tun_detected: local_env.tun_detected,
            host_tun_interface: local_env.tun_interface,
            host_proxy_detected: local_env.proxy_detected,
            host_proxy_detail: local_env.proxy_detail,
        }
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(default)]
pub struct LinkDiagReport {
    pub ok: bool,
    pub error: String,
    pub is_live_session: bool,
    pub path_trace: String,
    pub host_name: String,
    pub host_os: String,
    pub link_mode: String,
    pub transport_protocol: String,
    pub remote_addr: String,
    pub is_ipv6: bool,
    pub local_has_ipv6: bool,
    pub local_tun_detected: bool,
    pub local_tun_interface: String,
    pub local_proxy_detected: bool,
    pub local_proxy_detail: String,
    pub local_nat_type: String,
    pub remote_nat_type: String,
    pub remote_has_ipv6: bool,
    pub remote_has_public_ipv4: bool,
    pub remote_tun_detected: bool,
    pub remote_tun_interface: String,
    pub remote_proxy_detected: bool,
    pub remote_proxy_detail: String,
    pub same_lan_subnet_missed: bool,
    pub candidate_paths_count: u32,
    pub rtt_min_ms: u32,
    pub rtt_avg_ms: u32,
    pub rtt_max_ms: u32,
    pub jitter_ms: u32,
    pub loss_percent: f32,
    pub handshake_ms: u32,
    pub downlink_mbps: f32,
    pub probe_supported: bool,
    pub host_target_fps: u32,
    pub host_dynamic_res: bool,
    pub host_screen_perm_ok: bool,
    pub host_input_perm_ok: bool,
    pub host_active_streams: u32,
}

fn diag_echo_pattern_512k() -> &'static [u8] {
    static BUF: std::sync::OnceLock<Vec<u8>> = std::sync::OnceLock::new();
    BUF.get_or_init(|| {
        // Deterministic incompressible xorshift64 stream so middleboxes never inflate throughput via zero-compression
        let mut out = vec![0u8; 512 * 1024];
        let mut x: u64 = 0x9E37_79B9_7F4A_7C15;
        for chunk in out.chunks_exact_mut(8) {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            chunk.copy_from_slice(&x.to_le_bytes());
        }
        out
    })
}

pub(crate) type DiagWaiterMap =
    Arc<std::sync::Mutex<std::collections::HashMap<u64, tokio::sync::oneshot::Sender<pb::DiagProbeResponse>>>>;

// A completed sub-millisecond probe is common on a fast local connection.
// Keep the full duration precision instead of reporting it as zero bandwidth.
fn burst_mbps(bytes: usize, elapsed: Duration) -> f64 {
    if elapsed.is_zero() {
        return 0.0;
    }
    bytes as f64 * 8.0 / (elapsed.as_secs_f64() * 1_000_000.0)
}

// One FIFO for synchronous FFI producers. Only adjacent absolute hover events
// or continuous mid-phase scroll/momentum deltas may coalesce; button, drag,
// key, discrete wheel, and scroll phase boundaries are barriers.
#[derive(Default)]
struct ControlMailbox {
    queue: std::sync::Mutex<VecDeque<pb::ControlEnvelope>>,
    ready: tokio::sync::Notify,
}

impl ControlMailbox {
    fn push(&self, env: pb::ControlEnvelope) -> bool {
        use pb::control_envelope::Payload::{MouseEvent, ScrollEvent};
        let mut queue = self.queue.lock().unwrap();
        if let (Some(MouseEvent(prev)), Some(MouseEvent(next))) =
            (queue.back().and_then(|e| e.payload.as_ref()), env.payload.as_ref())
        {
            if prev.r#type == 0 && next.r#type == 0 && prev.window_id == next.window_id
                && prev.button == next.button && prev.modifiers == next.modifiers
                && prev.click_count == next.click_count
            {
                queue.pop_back();
            }
        }
        if let (Some(ScrollEvent(prev)), Some(ScrollEvent(next))) =
            (queue.back_mut().and_then(|e| e.payload.as_mut()), env.payload.as_ref())
        {
            let is_mid_phase = (prev.scroll_phase == 2 && prev.momentum_phase == 0)
                || (prev.scroll_phase == 0 && prev.momentum_phase == 2);
            if is_mid_phase
                && prev.is_continuous
                && next.is_continuous
                && prev.window_id == next.window_id
                && prev.modifiers == next.modifiers
                && prev.scroll_phase == next.scroll_phase
                && prev.momentum_phase == next.momentum_phase
            {
                prev.delta_x += next.delta_x;
                prev.delta_y += next.delta_y;
                prev.x = next.x;
                prev.y = next.y;
                return true;
            }
        }
        if queue.len() >= 512 {
            return false;
        }
        queue.push_back(env);
        drop(queue);
        self.ready.notify_one();
        true
    }

    async fn next(&self) -> pb::ControlEnvelope {
        loop {
            if let Some(env) = self.queue.lock().unwrap().pop_front() {
                return env;
            }
            self.ready.notified().await;
        }
    }
}

fn keyframe_request(window_id: u32) -> pb::ControlEnvelope {
    pb::ControlEnvelope {
        seq: 0,
        payload: Some(pb::control_envelope::Payload::RequestKeyframe(
            pb::RequestKeyframe { window_id },
        )),
    }
}

// Dropping a window's only sender invalidates its queue, local writer batch,
// in-flight write and feedback, even when the next capture reuses the same ID.
type WindowLifetime = watch::Receiver<()>;
struct QueuedVideo {
    bytes: Bytes,
    lifetime: WindowLifetime,
    queued_at: Instant,
}

#[derive(Default)]
struct DeliverySample {
    writes: u32,
    queue_us: u64,
    write_timeouts: u32,
    stream_resets: u32,
    idr_nudges: u32,
}

#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct VideoDeliverySnapshot {
    pub window_id: u32,
    pub write_fps: u32,
    pub queue_ms: u32,
    pub write_timeouts: u32,
    pub stream_resets: u32,
    pub idr_nudges: u32,
}

// The writer drains overflow IDRs together with the channel, under the same lock
// as submission. No detached send can overtake a newer IDR or outlive a session.
#[derive(Default)]
struct VideoAdmission {
    pacer: VideoPacer,
    pending: HashMap<u32, QueuedVideo>,
    windows: HashMap<u32, watch::Sender<()>>,
    delivery: HashMap<u32, DeliverySample>,
    broken: HashSet<u32>,
    reset: HashSet<u32>,
    last_hint: HashMap<u32, Instant>,
}

impl VideoAdmission {
    const MAX_PENDING_WINDOWS: usize = 12;
    const MAX_PENDING_BYTES: usize = 16 * 1024 * 1024 + VIDEO_HEADER_LEN;

    fn queue_frame(&mut self, frame: &VideoFrame) -> QueuedVideo {
        QueuedVideo {
            bytes: frame.encode_frame(),
            lifetime: self.windows.entry(frame.window_id).or_insert_with(|| watch::channel(()).0).subscribe(),
            queued_at: Instant::now(),
        }
    }

    fn delivered(&mut self, id: u32, lifetime: &WindowLifetime, delay: Duration) {
        if lifetime.has_changed().is_err() { return; }
        let sample = self.delivery.entry(id).or_default();
        sample.writes += 1;
        sample.queue_us += delay.as_micros() as u64;
    }

    fn record_stall(&mut self, id: u32, lifetime: &WindowLifetime, timed_out: bool, nudged_idr: bool) {
        if lifetime.has_changed().is_err() { return; }
        let sample = self.delivery.entry(id).or_default();
        if timed_out {
            sample.write_timeouts = sample.write_timeouts.saturating_add(1);
        }
        sample.stream_resets = sample.stream_resets.saturating_add(1);
        if nudged_idr {
            sample.idr_nudges = sample.idr_nudges.saturating_add(1);
        }
    }

    fn stop(&mut self, id: u32) {
        if id == 0 {
            *self = Self::default();
        } else {
            self.windows.remove(&id);
            self.delivery.remove(&id);
            self.pending.remove(&id);
            self.broken.remove(&id);
            self.reset.remove(&id);
            self.last_hint.remove(&id);
        }
    }

    fn submit(&mut self, tx: &mpsc::Sender<QueuedVideo>, frame: &VideoFrame) -> i32 {
        let id = frame.window_id;
        if !frame.is_keyframe() {
            if self.broken.contains(&id) || self.pending.contains_key(&id) ||
                tx.try_send(self.queue_frame(frame)).is_err()
            {
                // Even if the pending IDR is delivered, a missing successor breaks its GOP.
                self.broken.insert(id);
                self.reset.insert(id);
                return 1;
            }
            self.pacer.enqueued(Instant::now());
            return 0;
        }

        self.pending.remove(&id);
        match tx.try_send(self.queue_frame(frame)) {
            Ok(()) => {}
            Err(mpsc::error::TrySendError::Full(bytes))
                if self.pending.len() < Self::MAX_PENDING_WINDOWS
                    && self.pending.values().map(|q| q.bytes.len()).sum::<usize>() + bytes.bytes.len()
                        <= Self::MAX_PENDING_BYTES =>
            {
                // Membership itself blocks P-frames until the writer takes this IDR.
                self.pending.insert(id, bytes);
            }
            Err(_) => {
                self.broken.insert(id);
                self.reset.insert(id);
                return 1;
            }
        }
        self.broken.remove(&id);
        self.pacer.enqueued(Instant::now());
        0
    }

    fn collect_batch(&mut self, rx: &mut mpsc::Receiver<QueuedVideo>, batch: &mut Vec<QueuedVideo>) {
        self.pacer.begin_batch(Instant::now());
        while batch.len() <= rx.max_capacity() {
            let Ok(next) = rx.try_recv() else { break };
            batch.push(next);
        }
        batch.extend(self.pending.drain().map(|(_, frame)| frame));
    }

    fn should_hint(&mut self, id: u32) -> bool {
        self.last_hint.retain(|_, at| at.elapsed() < Duration::from_millis(1500));
        if self.last_hint.contains_key(&id) {
            return false;
        }
        self.last_hint.insert(id, Instant::now());
        true
    }
}

/// A live multiplexed QUIC session (used symmetrically by both Host and Client over LAN Quinn or WAN Iroh),
/// with optional transparent WebRTC P2P (`str0m`) or native QUIC Hole-Punch hot-swap data-plane upgrades.
pub struct PeerSession {
    pub(crate) switching_capture: std::sync::atomic::AtomicBool,
    initial_mode: LinkMode,
    backend: SessionBackend,
    direct_quic: Arc<std::sync::RwLock<Option<crate::holepunch::DirectQuicUpgradeHandle>>>,
    holepunch_retry_tx: Option<mpsc::Sender<()>>,
    webrtc_bridge: Arc<std::sync::RwLock<Option<WebRtcBridgeHandle>>>,
    control_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
    control_mailbox: Arc<ControlMailbox>,
    video_in_tx: mpsc::Sender<QueuedVideo>,
    congestion_tx: mpsc::Sender<(u32, WindowLifetime)>,
    video_stopped: Arc<tokio::sync::Notify>,
    audio_in_tx: mpsc::Sender<Bytes>,
    video_admission: Arc<std::sync::Mutex<VideoAdmission>>,
    host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: DiagWaiterMap,
    next_diag_probe_id: std::sync::atomic::AtomicU64,
    peer_os: String,
    peer_name: String,
}

impl PeerSession {
    pub(crate) fn timed_out(&self) -> bool {
        match &self.backend {
            SessionBackend::Quinn(c) => matches!(c.close_reason(), Some(quinn::ConnectionError::TimedOut)),
            SessionBackend::Iroh(c) => matches!(c.close_reason(), Some(iroh::endpoint::ConnectionError::TimedOut)),
        }
    }

    pub fn peer_os(&self) -> &str {
        &self.peer_os
    }

    pub fn peer_name(&self) -> &str {
        &self.peer_name
    }

    /// Queues one best-effort native direct-upgrade retry after a network change.
    /// A capacity-one channel coalesces repeated OS notifications while an attempt is running.
    pub(crate) fn request_holepunch_retry(&self) -> bool {
        self.holepunch_retry_tx
            .as_ref()
            .map(|tx| tx.try_send(()).is_ok())
            .unwrap_or(false)
    }

    // The optional direct socket may still look alive on the old interface.
    // Send the refresh on the underlying session which already re-probed its paths.
    pub(crate) fn refresh_video_after_network_change(&self) -> Result<()> {
        let request = keyframe_request(0);
        self.control_in_tx
            .try_send((Bytes::from(encode_control(&request)?), ControlRoute::SignalingOnly))
            .map_err(|_| OpenUUError::Protocol("control send queue full or closed".into()))
    }

    pub fn link_telemetry(&self) -> LinkTelemetry {
        if let Ok(guard) = self.direct_quic.read() {
            if let Some(handle) = guard.as_ref() {
                if let Some(tel) = handle.link_telemetry() {
                    return tel;
                }
            }
        }
        if let Ok(guard) = self.webrtc_bridge.read() {
            if let Some(handle) = guard.as_ref().filter(|h| h.is_media_ready()) {
                if let Some(tel) = handle.link_telemetry() {
                    return tel;
                }
            }
        }
        self.backend.link_telemetry()
    }

    pub fn detailed_transport_metrics(&self) -> (LinkTelemetry, String, bool, u32, u64, u64) {
        if let Ok(guard) = self.direct_quic.read() {
            if let Some(handle) = guard.as_ref() {
                if let Some(metrics) = handle.detailed_transport_metrics() {
                    return metrics;
                }
            }
        }
        if let Ok(guard) = self.webrtc_bridge.read() {
            if let Some(handle) = guard.as_ref().filter(|h| h.is_media_ready()) {
                if let Some(tel) = handle.link_telemetry() {
                    let is_v6 = tel
                        .remote_addr
                        .strip_prefix("webrtc://")
                        .and_then(|s| s.parse::<SocketAddr>().ok())
                        .is_some_and(|sa| sa.is_ipv6());
                    return (
                        tel,
                        "WebRTC P2P (UDP)".to_string(),
                        is_v6,
                        1,
                        0,
                        0,
                    );
                }
            }
        }
        self.backend.detailed_transport_metrics()
    }

    pub fn is_webrtc_p2p_active(&self) -> bool {
        self.webrtc_bridge
            .read()
            .ok()
            .and_then(|g| g.as_ref().map(|h| h.is_media_ready()))
            .unwrap_or(false)
    }

    pub fn iroh_connection(&self) -> Option<&iroh::endpoint::Connection> {
        match &self.backend {
            SessionBackend::Iroh(c) => Some(c),
            SessionBackend::Quinn(_) => None,
        }
    }

    pub fn set_host_diag_snapshot(&self, snap: HostDiagSnapshot) {
        if let Ok(mut guard) = self.host_diag.write() {
            *guard = snap;
        }
    }

    async fn send_single_diag_probe(
        &self,
        echo_bytes: u32,
        timeout_dur: Duration,
    ) -> Option<(Duration, pb::DiagProbeResponse)> {
        let probe_id = self
            .next_diag_probe_id
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let (tx, rx) = tokio::sync::oneshot::channel();
        if let Ok(mut guard) = self.diag_waiters.lock() {
            guard.insert(probe_id, tx);
        }
        let now_us = crate::identity::now_epoch_ms() * 1000;
        let req_env = pb::ControlEnvelope {
            seq: probe_id,
            payload: Some(pb::control_envelope::Payload::DiagProbeReq(
                pb::DiagProbeRequest {
                    probe_id,
                    client_send_us: now_us,
                    echo_bytes,
                    uplink_padding: Vec::new(),
                },
            )),
        };
        let framed = match encode_control(&req_env) {
            Ok(bytes) => Bytes::from(bytes),
            Err(_) => {
                if let Ok(mut guard) = self.diag_waiters.lock() {
                    guard.remove(&probe_id);
                }
                return None;
            }
        };
        let t0 = Instant::now();
        if self
            .control_in_tx
            .send((framed, ControlRoute::BypassWebRtc))
            .await
            .is_err()
        {
            if let Ok(mut guard) = self.diag_waiters.lock() {
                guard.remove(&probe_id);
            }
            return None;
        }
        match tokio::time::timeout(timeout_dur, rx).await {
            Ok(Ok(resp)) => Some((t0.elapsed(), resp)),
            _ => {
                if let Ok(mut guard) = self.diag_waiters.lock() {
                    guard.remove(&probe_id);
                }
                None
            }
        }
    }

    /// Runs a non-disruptive end-to-end link health, latency, jitter, packet-loss, and Host->Client
    /// video-direction throughput check over this `PeerSession`.
    pub async fn run_link_diagnostics<F>(
        self: &Arc<Self>,
        is_live_session: bool,
        handshake_ms: u32,
        fallback_host_name: &str,
        fallback_host_os: &str,
        same_lan_candidate_present: bool,
        mut on_progress: F,
    ) -> LinkDiagReport
    where
        F: FnMut(&str),
    {
        let check_mode = self.link_telemetry().mode;
        // 1. On fresh standalone Iroh connections starting on Relay, allow ~2.7s for parallel
        // UDP/IPv6 hole-punch + Stage 2 birthday hot-swap upgrade before sampling throughput.
        if !is_live_session
            && self.iroh_connection().is_some()
            && check_mode == LinkMode::WanRelay
        {
            on_progress("stage:path");
            for _ in 0..18 {
                tokio::time::sleep(Duration::from_millis(150)).await;
                if self.link_telemetry().mode != LinkMode::WanRelay {
                    break;
                }
            }
        }

        // 2. Latency & Jitter Sampling
        on_progress("stage:latency");
        let latency_mode = self.link_telemetry().mode;
        let mut rtt_samples_ms: Vec<f64> = Vec::with_capacity(12);
        let mut timed_out_probes: u32 = 0;
        let mut total_probes_sent: u32 = 1;
        let mut probe_supported = false;
        let mut host_meta = HostDiagSnapshot {
            host_name: fallback_host_name.to_string(),
            host_os: fallback_host_os.to_string(),
            host_has_ipv6: false,
            host_tun_detected: false,
            host_tun_interface: String::new(),
            host_proxy_detected: false,
            host_proxy_detail: String::new(),
            ..HostDiagSnapshot::default()
        };

        if let Some((warmup_dt, first_resp)) = self
            .send_single_diag_probe(64, Duration::from_millis(950))
            .await
        {
            probe_supported = true;
            // First probe wakes Wi-Fi power-save radio, ARP/NDP, and QUIC ACK pacing; keep it
            // only as a fallback if all subsequent steady-state probes fail.
            if !first_resp.host_name.is_empty() {
                host_meta.host_name = first_resp.host_name;
            }
            if !first_resp.host_os.is_empty() {
                host_meta.host_os = first_resp.host_os;
            }
            host_meta.active_streams = first_resp.active_streams;
            host_meta.target_fps = if first_resp.target_fps > 0 {
                first_resp.target_fps
            } else {
                45
            };
            host_meta.dynamic_res_enabled = first_resp.dynamic_res_enabled;
            host_meta.has_screen_permission = first_resp.has_screen_permission;
            host_meta.has_input_permission = first_resp.has_input_permission;
            if !first_resp.host_nat_type.is_empty() {
                host_meta.host_nat_type = first_resp.host_nat_type;
            }
            host_meta.host_has_ipv6 = first_resp.host_has_ipv6;
            host_meta.host_tun_detected = first_resp.host_tun_detected;
            host_meta.host_tun_interface = first_resp.host_tun_interface;
            host_meta.host_proxy_detected = first_resp.host_proxy_detected;
            host_meta.host_proxy_detail = first_resp.host_proxy_detail;

            let probe_interval_ms = match latency_mode {
                LinkMode::Lan | LinkMode::WanDirect | LinkMode::Tailscale => 25,
                LinkMode::WanRelay => 50,
            };
            for _ in 0..10 {
                tokio::time::sleep(Duration::from_millis(probe_interval_ms)).await;
                total_probes_sent += 1;
                if let Some((d, response)) = self
                    .send_single_diag_probe(64, Duration::from_millis(900))
                    .await
                {
                    if !response.host_nat_type.is_empty() {
                        host_meta.host_nat_type = response.host_nat_type;
                    }
                    rtt_samples_ms.push(d.as_secs_f64() * 1000.0);
                } else {
                    timed_out_probes += 1;
                }
            }
            if rtt_samples_ms.is_empty() {
                rtt_samples_ms.push(warmup_dt.as_secs_f64() * 1000.0);
            }
        } else {
            // Backward-compatible fallback for older v0.8.0-v0.8.3 Hosts without DiagProbeReq
            for _ in 0..6 {
                let rtt = self.link_telemetry().rtt_ms;
                if rtt > 0 {
                    rtt_samples_ms.push(rtt as f64);
                }
                tokio::time::sleep(Duration::from_millis(75)).await;
            }
        }

        // 3. Video-Direction (Host -> Client) Bandwidth & QUIC Loss Burst
        let (before, protocol_before, _, _, sent_before, lost_before) = self.detailed_transport_metrics();
        let mut downlink_mbps: f32 = 0.0;

        if probe_supported {
            on_progress("stage:bandwidth");
            let run_pipelined_burst = |sess: Arc<Self>, count: usize, chunk_bytes: u32| async move {
                let t_start = Instant::now();
                let mut tasks = Vec::with_capacity(count);
                for _ in 0..count {
                    let s = Arc::clone(&sess);
                    tasks.push(tokio::spawn(async move {
                        s.send_single_diag_probe(chunk_bytes, Duration::from_millis(2400))
                            .await
                            .map(|(_, r)| r.downlink_payload.len())
                            .unwrap_or(0)
                    }));
                }
                let mut rx_bytes: usize = 0;
                for t in tasks {
                    if let Ok(n) = t.await {
                        rx_bytes += n;
                    }
                }
                (rx_bytes, t_start.elapsed())
            };

            // Diagnostic replies share the high-priority control stream. On a
            // live relay keep the probe small and skip the confirmation burst.
            let bw_mode = self.link_telemetry().mode;
            let live_relay = is_live_session
                && host_meta.active_streams > 0
                && bw_mode == LinkMode::WanRelay;
            let chunk = if live_relay { 16 * 1024 } else { 128 * 1024 };
            let (bytes1, dt1) = run_pipelined_burst(Arc::clone(self), 2, chunk).await;
            let mut best_mbps = burst_mbps(bytes1, dt1);

            let prelim_avg_rtt_ms = if rtt_samples_ms.is_empty() {
                self.link_telemetry().rtt_ms as f64
            } else {
                rtt_samples_ms.iter().sum::<f64>() / (rtt_samples_ms.len() as f64)
            };
            let force_high_speed_burst = !is_live_session
                && (bw_mode == LinkMode::Lan
                    || (matches!(bw_mode, LinkMode::WanDirect | LinkMode::Tailscale)
                        && prelim_avg_rtt_ms > 0.0
                        && prelim_avg_rtt_ms < 40.0));

            if !is_live_session
                && ((force_high_speed_burst && bytes1 >= 128_000)
                    || (bytes1 >= 200_000 && dt1 < Duration::from_millis(80)))
            {
                // Fast LAN / Low-RTT Direct P2P / Tailscale: always run 4 x 384 KiB (1.5 MiB) burst
                // so QUIC congestion window opens past slow-start and reflects real link capacity.
                let (bytes2, dt2) = run_pipelined_burst(Arc::clone(self), 4, 393_216).await;
                best_mbps = best_mbps.max(burst_mbps(bytes2, dt2));
            } else if !live_relay && bytes1 >= 200_000 && dt1 < Duration::from_millis(340) {
                // Moderate broadband or active live session: run a gentle 2 x 256 KiB (512 KiB) confirmation burst
                let (bytes2, dt2) = run_pipelined_burst(Arc::clone(self), 2, 262_144).await;
                best_mbps = best_mbps.max(burst_mbps(bytes2, dt2));
            }
            downlink_mbps = (best_mbps * 10.0).round() as f32 / 10.0;
        }

        // 4. Finalize Path, Loss & Local Environment
        on_progress("stage:summary");
        let (tel_after, proto_str, is_ipv6, cand_cnt, sent_after, lost_after) =
            self.detailed_transport_metrics();

        if rtt_samples_ms.is_empty() && tel_after.rtt_ms > 0 {
            rtt_samples_ms.push(tel_after.rtt_ms as f64);
        }

        let (rtt_min_ms, rtt_avg_ms, rtt_max_ms, jitter_ms) = if rtt_samples_ms.is_empty() {
            (0, 0, 0, 0)
        } else {
            let mut min_v = f64::MAX;
            let mut max_v = 0.0f64;
            let mut sum_v = 0.0f64;
            let mut diff_sum = 0.0f64;
            for (idx, &v) in rtt_samples_ms.iter().enumerate() {
                if v < min_v {
                    min_v = v;
                }
                if v > max_v {
                    max_v = v;
                }
                sum_v += v;
                if idx > 0 {
                    diff_sum += (v - rtt_samples_ms[idx - 1]).abs();
                }
            }
            let avg = sum_v / (rtt_samples_ms.len() as f64);
            let jit = if rtt_samples_ms.len() > 1 {
                diff_sum / ((rtt_samples_ms.len() - 1) as f64)
            } else {
                0.0
            };
            (
                min_v.round().max(1.0) as u32,
                avg.round().max(1.0) as u32,
                max_v.round().max(1.0) as u32,
                jit.round() as u32,
            )
        };

        let delta_sent = sent_after.saturating_sub(sent_before);
        let delta_lost = lost_after.saturating_sub(lost_before);
        let same_path = before.mode == tel_after.mode
            && before.remote_addr == tel_after.remote_addr
            && protocol_before == proto_str;
        let quic_loss_pct = if !same_path {
            0.0
        } else if delta_sent >= 15 {
            (delta_lost as f32 / delta_sent as f32) * 100.0
        } else if sent_after >= 15 {
            (lost_after as f32 / sent_after as f32) * 100.0
        } else {
            0.0
        };
        let probe_timeout_pct = if probe_supported && total_probes_sent > 0 {
            (timed_out_probes as f32 / total_probes_sent as f32) * 100.0
        } else {
            0.0
        };
        let loss_percent = ((quic_loss_pct.max(probe_timeout_pct) * 10.0).round() / 10.0).min(100.0);

        let local_env = crate::wan::detect_local_network_env();
        let same_lan_subnet_missed =
            same_lan_candidate_present && tel_after.mode != LinkMode::Lan;
        let inferred_remote_pub_v4 = (tel_after.mode == LinkMode::WanDirect && !is_ipv6)
            || matches!(host_meta.host_nat_type.as_str(), "cone" | "symmetric" | "multi_exit");

        LinkDiagReport {
            ok: true,
            error: String::new(),
            is_live_session,
            path_trace: format!(
                "open={} check={} rtt={} down={} end={}",
                self.initial_mode.as_str(), check_mode.as_str(), latency_mode.as_str(),
                before.mode.as_str(), tel_after.mode.as_str(),
            ),
            host_name: host_meta.host_name,
            host_os: host_meta.host_os,
            link_mode: tel_after.mode.as_str().to_string(),
            transport_protocol: proto_str,
            remote_addr: tel_after.remote_addr,
            is_ipv6,
            local_has_ipv6: local_env.has_global_ipv6,
            local_tun_detected: local_env.tun_detected,
            local_tun_interface: local_env.tun_interface,
            local_proxy_detected: local_env.proxy_detected,
            local_proxy_detail: local_env.proxy_detail,
            local_nat_type: "unknown".to_string(),
            remote_nat_type: host_meta.host_nat_type,
            remote_has_ipv6: host_meta.host_has_ipv6 || is_ipv6,
            remote_has_public_ipv4: inferred_remote_pub_v4,
            remote_tun_detected: host_meta.host_tun_detected,
            remote_tun_interface: host_meta.host_tun_interface,
            remote_proxy_detected: host_meta.host_proxy_detected,
            remote_proxy_detail: host_meta.host_proxy_detail,
            same_lan_subnet_missed,
            candidate_paths_count: cand_cnt,
            rtt_min_ms,
            rtt_avg_ms,
            rtt_max_ms,
            jitter_ms,
            loss_percent,
            handshake_ms,
            downlink_mbps,
            probe_supported,
            host_target_fps: host_meta.target_fps,
            host_dynamic_res: host_meta.dynamic_res_enabled,
            host_screen_perm_ok: host_meta.has_screen_permission,
            host_input_perm_ok: host_meta.has_input_permission,
            host_active_streams: host_meta.active_streams,
        }
    }

    pub(crate) fn queue_control(&self, env: pb::ControlEnvelope) -> bool {
        if self.control_in_tx.is_closed() {
            return false;
        }
        if !self.control_mailbox.push(env) {
            // Never lose a release silently and leave the host holding a key.
            warn!("control backlog exhausted, ending stalled session");
            self.close();
            return false;
        }
        true
    }

    /// Enqueue a reliable Protobuf control message in strict FIFO order without spawning a new task.
    pub fn try_send_control(&self, env: &pb::ControlEnvelope) -> Result<()> {
        let route = match env.payload {
            Some(pb::control_envelope::Payload::WebrtcSignal(_))
            | Some(pb::control_envelope::Payload::HolePunchSignal(_)) => ControlRoute::SignalingOnly,
            _ => ControlRoute::Normal,
        };
        let framed = Bytes::from(encode_control(env)?);
        self.control_in_tx
            .try_send((framed, route))
            .map_err(|_| OpenUUError::Protocol("control send queue full or closed".into()))
    }

    /// Send a reliable Protobuf control message on Stream 0 (or active P2P/direct control channel).
    pub async fn send_control(&self, env: &pb::ControlEnvelope) -> Result<()> {
        let route = match env.payload {
            Some(pb::control_envelope::Payload::WebrtcSignal(_))
            | Some(pb::control_envelope::Payload::HolePunchSignal(_)) => ControlRoute::SignalingOnly,
            _ => ControlRoute::Normal,
        };
        let framed = Bytes::from(encode_control(env)?);
        self.control_in_tx
            .send((framed, route))
            .await
            .map_err(|_| OpenUUError::Protocol("control send stream closed".into()))
    }

    /// Enqueue a hardware-encoded video frame in strict FIFO order on the caller thread (zero task-spawn race).
    pub fn try_send_video_frame(&self, frame: &VideoFrame) -> Result<()> {
        let encoded = self.video_admission.lock().unwrap().queue_frame(frame);
        self.video_in_tx
            .try_send(encoded)
            .map_err(|_| OpenUUError::Protocol("video send queue full or closed".into()))
    }

    /// Zero means accepted, one means the encoder must restart from a fresh IDR.
    pub fn submit_video_frame_realtime(&self, frame: &VideoFrame) -> i32 {
        let mut state = self.video_admission.lock().unwrap();
        let rc = state.submit(&self.video_in_tx, frame);
        let id = frame.window_id;
        if rc == 1 && state.should_hint(id) {
            let window = state.windows.entry(id).or_insert_with(|| watch::channel(()).0);
            if self.congestion_tx.try_send((id, window.subscribe())).is_err() {
                state.last_hint.remove(&id);
            }
        }
        rc
    }

    pub(crate) fn video_encode_budget(&self, id: u32) -> (bool, u32) {
        let mut state = self.video_admission.lock().unwrap();
        let queued = self.video_in_tx.max_capacity() - self.video_in_tx.capacity();
        let (defer, cap) = state.pacer.budget(Instant::now(), queued);
        // A broken GOP needs to reach the existing keyframe recovery mechanism.
        (defer && !state.broken.contains(&id), cap)
    }

    pub(crate) fn set_video_unlimited_direct(&self, enabled: bool) {
        self.video_admission
            .lock()
            .unwrap()
            .pacer
            .set_unlimited_direct(enabled);
    }

    pub(crate) fn video_active(&self) -> bool {
        !self.video_admission.lock().unwrap().delivery.is_empty()
    }

    pub(crate) fn take_video_delivery(&self, elapsed: Duration) -> Vec<VideoDeliverySnapshot> {
        self.video_admission.lock().unwrap().delivery.drain().map(|(id, sample)| {
            let fps = (sample.writes as f64 / elapsed.as_secs_f64()).round() as u32;
            let queue_ms = if sample.writes > 0 {
                (sample.queue_us / 1000 / u64::from(sample.writes)) as u32
            } else {
                0
            };
            VideoDeliverySnapshot {
                window_id: id,
                write_fps: fps,
                queue_ms,
                write_timeouts: sample.write_timeouts,
                stream_resets: sample.stream_resets,
                idr_nudges: sample.idr_nudges,
            }
        }).collect()
    }

    pub(crate) fn stop_video_window(&self, id: u32) {
        self.video_admission.lock().unwrap().stop(id);
        self.video_stopped.notify_one();
    }

    /// Send a hardware-encoded video frame over the dedicated unidirectional Video Stream.
    pub async fn send_video_frame(&self, frame: &VideoFrame) -> Result<()> {
        let encoded = self.video_admission.lock().unwrap().queue_frame(frame);
        self.video_in_tx
            .send(encoded)
            .await
            .map_err(|_| OpenUUError::Protocol("video send stream closed".into()))
    }

    /// Enqueue an encoded audio frame in strict FIFO order on the caller thread.
    pub fn try_send_audio_frame(&self, frame: &AudioFrame) -> Result<()> {
        let encoded = frame.encode_frame()?;
        self.audio_in_tx
            .try_send(encoded)
            .map_err(|_| OpenUUError::Protocol("audio send queue full or closed".into()))
    }

    /// Send an encoded audio frame over the dedicated unidirectional Audio Stream (`0x02`).
    pub async fn send_audio_frame(&self, frame: &AudioFrame) -> Result<()> {
        let encoded = frame.encode_frame()?;
        self.audio_in_tx
            .send(encoded)
            .await
            .map_err(|_| OpenUUError::Protocol("audio send stream closed".into()))
    }

    /// Stream a local file over a dedicated unidirectional QUIC Blob Stream (`0x03`) without blocking video/control.
    pub async fn send_file_blob(
        &self,
        window_id: u32,
        x: f32,
        y: f32,
        blob_id: String,
        filename: String,
        local_path: PathBuf,
    ) -> Result<()> {
        const MAX_BLOB_BYTES: u64 = 512 * 1024 * 1024; // 512 MiB
        let meta = std::fs::metadata(&local_path)
            .map_err(|e| OpenUUError::Protocol(format!("stat file failed: {e}")))?;
        let file_size = meta.len();
        if file_size > MAX_BLOB_BYTES {
            return Err(OpenUUError::Protocol(format!(
                "file exceeds 512 MiB limit: {file_size}"
            )));
        }
        let mut file = std::fs::File::open(&local_path)
            .map_err(|e| OpenUUError::Protocol(format!("open file failed: {e}")))?;

        let blob_bytes = blob_id.as_bytes();
        let name_bytes = filename.as_bytes();
        if blob_bytes.len() > u16::MAX as usize || name_bytes.len() > u16::MAX as usize {
            return Err(OpenUUError::Protocol("blob header too long".into()));
        }

        let direct_conn = self
            .direct_quic
            .read()
            .ok()
            .and_then(|g| g.as_ref().filter(|h| h.is_alive()).map(|h| h.connection().clone()));
        let mut stream = if let Some(conn) = direct_conn {
            match conn.open_uni().await {
                Ok(s) => BackendSendStream::Quinn(s),
                Err(_) => self.backend.open_uni().await?,
            }
        } else {
            self.backend.open_uni().await?
        };
        stream.set_priority(-5);
        let mut header =
            Vec::with_capacity(1 + 4 + 4 + 4 + 2 + blob_bytes.len() + 2 + name_bytes.len() + 8);
        header.push(StreamType::Blob as u8);
        header.extend_from_slice(&window_id.to_be_bytes());
        header.extend_from_slice(&x.to_be_bytes());
        header.extend_from_slice(&y.to_be_bytes());
        header.extend_from_slice(&(blob_bytes.len() as u16).to_be_bytes());
        header.extend_from_slice(blob_bytes);
        header.extend_from_slice(&(name_bytes.len() as u16).to_be_bytes());
        header.extend_from_slice(name_bytes);
        header.extend_from_slice(&file_size.to_be_bytes());
        stream.write_all(&header).await?;

        let mut buf = vec![0u8; 64 * 1024];
        let mut remaining = file_size;
        while remaining > 0 {
            let to_read = (remaining as usize).min(buf.len());
            let n = file
                .read(&mut buf[..to_read])
                .map_err(|e| OpenUUError::Protocol(format!("read file failed: {e}")))?;
            if n == 0 {
                break;
            }
            stream.write_all(&buf[..n]).await?;
            remaining -= n as u64;
        }
        stream.finish();
        Ok(())
    }

    pub fn close(&self) {
        self.stop_video_window(0);
        self.control_mailbox.queue.lock().unwrap().clear();
        if let Ok(mut guard) = self.direct_quic.write() {
            if let Some(h) = guard.take() {
                h.shutdown();
            }
        }
        if let Ok(mut guard) = self.webrtc_bridge.write() {
            if let Some(h) = guard.take() {
                h.shutdown();
            }
        }
        self.backend.close(0, b"session closed");
    }
}

pub struct IncomingChannels {
    pub(crate) congestion_rx: mpsc::Receiver<(u32, WindowLifetime)>,
    pub control_rx: mpsc::Receiver<pb::ControlEnvelope>,
    pub video_rx: mpsc::Receiver<VideoFrame>,
    pub audio_rx: mpsc::Receiver<AudioFrame>,
}

/// Bind a QUIC Host server on `bind_addr`. When `0.0.0.0:port` is passed, automatically upgrades to a
/// dual-stack `[::]:port` UDP socket (`IPV6_V6ONLY = false`) when supported by the OS so Mainland China
/// native public IPv6 and LAN IPv4 both work simultaneously!
pub fn bind_host_endpoint(identity: &DeviceIdentity, bind_addr: SocketAddr) -> Result<Endpoint> {
    init_crypto();
    let (certs, key) = identity.rustls_cert_and_key();
    let mut server_crypto = rustls::ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(certs, key)
        .map_err(|e| OpenUUError::Crypto(format!("server tls config failed: {e}")))?;
    server_crypto.alpn_protocols = vec![ALPN_OPENUU.to_vec()];

    let quic_server_cfg = QuicServerConfig::try_from(server_crypto)
        .map_err(|e| OpenUUError::Crypto(format!("quic server config failed: {e}")))?;
    let mut server_config = quinn::ServerConfig::with_crypto(Arc::new(quic_server_cfg));
    server_config.transport_config(lan_transport_config());

    // Upgrade unspecified IPv4 `0.0.0.0:port` to dual-stack `[::]:port` if available.
    // IMPORTANT: If `[::]:port` fails with `AddrInUse`, propagate the error immediately instead of falling back
    // to `0.0.0.0:port` — on Windows Winsock, falling back would allow a second process to bind `0.0.0.0:port`
    // alongside an existing process's dual-stack `[::]:port` socket, causing split-brain UDP routing!
    if bind_addr.ip().is_unspecified() && bind_addr.is_ipv4() {
        match bind_dual_stack_udp(bind_addr.port()) {
            Ok(sock) => {
                let runtime = quinn::default_runtime()
                    .ok_or_else(|| OpenUUError::Protocol("no async runtime for quinn".into()))?;
                if let Ok(ep) = Endpoint::new(
                    EndpointConfig::default(),
                    Some(server_config.clone()),
                    sock,
                    runtime,
                ) {
                    return Ok(ep);
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::AddrInUse => {
                return Err(OpenUUError::Io(e));
            }
            Err(_) => {}
        }
    }

    if let Ok(sock) = bind_tuned_udp(bind_addr, true) {
        if let Some(runtime) = quinn::default_runtime() {
            if let Ok(ep) = Endpoint::new(
                EndpointConfig::default(),
                Some(server_config.clone()),
                sock,
                runtime,
            ) {
                return Ok(ep);
            }
        }
    }

    let endpoint = Endpoint::server(server_config, bind_addr)?;
    Ok(endpoint)
}

fn bind_dual_stack_udp(port: u16) -> std::io::Result<UdpSocket> {
    let sock = socket2::Socket::new(
        socket2::Domain::IPV6,
        socket2::Type::DGRAM,
        Some(socket2::Protocol::UDP),
    )?;
    sock.set_only_v6(false)?;
    sock.set_nonblocking(true)?;
    configure_low_latency_udp_socket(&socket2::SockRef::from(&sock), true, true);
    let addr = SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), port);
    sock.bind(&addr.into())?;
    Ok(sock.into())
}

/// Resolve a host string (`"192.168.1.5"`, `"240e:..."`, or DDNS `"home.example.com"`) + `port` into a `SocketAddr`.
pub async fn resolve_host_socket_addr(host: &str, port: u16) -> Result<SocketAddr> {
    let trimmed = host.trim();
    if let Ok(ip) = trimmed.parse::<IpAddr>() {
        return Ok(SocketAddr::new(ip, port));
    }
    // Strip optional brackets around IPv6 literal `[240e:...]`
    if let Some(inner) = trimmed.strip_prefix('[').and_then(|s| s.strip_suffix(']')) {
        if let Ok(ip) = inner.parse::<IpAddr>() {
            return Ok(SocketAddr::new(ip, port));
        }
    }
    let lookup_target = format!("{trimmed}:{port}");
    let mut addrs: Vec<SocketAddr> = tokio::net::lookup_host(&lookup_target)
        .await
        .map_err(|e| OpenUUError::Wan(format!("DNS resolve failed for {lookup_target}: {e}")))?
        .collect();
    if addrs.is_empty() {
        return Err(OpenUUError::Wan(format!(
            "no IP addresses resolved for {trimmed}"
        )));
    }
    // Prefer IPv6 global unicast or IPv4 cleanly
    addrs.sort_by_key(|a| if a.is_ipv6() { 0u8 } else { 1u8 });
    Ok(addrs[0])
}

/// Accept one incoming LAN/Direct Quinn Client connection with PIN verification.
pub async fn accept_client_session(
    endpoint: &Endpoint,
    host_identity: &DeviceIdentity,
    expected_pin: Option<&str>,
) -> Result<(Arc<PeerSession>, IncomingChannels, pb::Hello)> {
    let limiter = PinRateLimiter::default();
    let (session, ch, hello, _peer_pk) =
        accept_client_session_guarded(endpoint, host_identity, expected_pin, &limiter).await?;
    Ok((session, ch, hello))
}

/// Accept one incoming LAN/Direct Quinn Client connection with brute-force rate limiting & cryptographic trust check.
pub async fn accept_client_session_guarded(
    endpoint: &Endpoint,
    host_identity: &DeviceIdentity,
    expected_pin: Option<&str>,
    limiter: &PinRateLimiter,
) -> Result<(Arc<PeerSession>, IncomingChannels, pb::Hello, Option<String>)> {
    let incoming = endpoint
        .accept()
        .await
        .ok_or_else(|| OpenUUError::Protocol("host endpoint closed".into()))?;
    accept_quinn_incoming_handshake(incoming, host_identity, expected_pin, limiter).await
}

/// Complete the QUIC + OpenUU `Hello` handshake for an already-accepted Quinn `Incoming`.
/// Designed to run inside a spawned task so stalled or race-abandoned peers never block `endpoint.accept()`.
pub async fn accept_quinn_incoming_handshake(
    incoming: quinn::Incoming,
    host_identity: &DeviceIdentity,
    expected_pin: Option<&str>,
    limiter: &PinRateLimiter,
) -> Result<(Arc<PeerSession>, IncomingChannels, pb::Hello, Option<String>)> {
    let conn = incoming.await.map_err(|e| {
        debug!("quinn incoming aborted before handshake: {e}");
        OpenUUError::PreHandshakeClosed(format!("{e}"))
    })?;
    accept_quinn_connection_handshake(conn, host_identity, expected_pin, limiter).await
}

/// Complete the OpenUU `Hello` handshake for an already-connected Quinn `Connection`
/// (used by both standard LAN/Direct accept and coord-signaled P2P hole-punched sockets).
pub async fn accept_quinn_connection_handshake(
    conn: Connection,
    host_identity: &DeviceIdentity,
    expected_pin: Option<&str>,
    limiter: &PinRateLimiter,
) -> Result<(Arc<PeerSession>, IncomingChannels, pb::Hello, Option<String>)> {
    let remote_ip_key = conn.remote_address().ip().to_string();
    let backend = SessionBackend::Quinn(conn);
    let mut guard = CloseOnDrop::new(backend);
    let (ctrl_tx, ctrl_rx) = match guard.backend() {
        SessionBackend::Quinn(c) => c.accept_bi().await.map_err(|e| {
            debug!("quinn connection closed before Hello stream: {e}");
            OpenUUError::PreHandshakeClosed(format!("{e}"))
        })?,
        SessionBackend::Iroh(_) => unreachable!(),
    };

    complete_host_handshake(
        guard.take(),
        BackendSendStream::Quinn(ctrl_tx),
        BackendRecvStream::Quinn(ctrl_rx),
        host_identity,
        expected_pin,
        limiter,
        &remote_ip_key,
    )
    .await
}

/// Accept one incoming WAN/P2P `iroh` Client connection with brute-force rate limiting & Ed25519 trust check.
pub async fn accept_iroh_session(
    endpoint: &iroh::Endpoint,
    host_identity: &DeviceIdentity,
    expected_pin: Option<&str>,
    limiter: &PinRateLimiter,
) -> Result<(Arc<PeerSession>, IncomingChannels, pb::Hello, Option<String>)> {
    let incoming = endpoint
        .accept()
        .await
        .ok_or_else(|| OpenUUError::Wan("iroh endpoint closed".into()))?;
    accept_iroh_incoming_handshake(incoming, host_identity, expected_pin, limiter).await
}

/// Complete the Iroh QUIC + OpenUU `Hello` handshake for an already-accepted Iroh `Incoming`.
/// Designed to run inside a spawned task so stalled or race-abandoned peers never block `endpoint.accept()`.
pub async fn accept_iroh_incoming_handshake(
    incoming: iroh::endpoint::Incoming,
    host_identity: &DeviceIdentity,
    expected_pin: Option<&str>,
    limiter: &PinRateLimiter,
) -> Result<(Arc<PeerSession>, IncomingChannels, pb::Hello, Option<String>)> {
    let conn = incoming.await.map_err(|e| {
        debug!("iroh incoming aborted before handshake: {e}");
        OpenUUError::PreHandshakeClosed(format!("{e}"))
    })?;
    let peer_key = conn.remote_id().to_string();
    let backend = SessionBackend::Iroh(conn);
    let mut guard = CloseOnDrop::new(backend);
    let (ctrl_tx, ctrl_rx) = match guard.backend() {
        SessionBackend::Iroh(c) => c.accept_bi().await.map_err(|e| {
            debug!("iroh connection closed before Hello stream: {e}");
            OpenUUError::PreHandshakeClosed(format!("{e}"))
        })?,
        SessionBackend::Quinn(_) => unreachable!(),
    };

    complete_host_handshake(
        guard.take(),
        BackendSendStream::Iroh(ctrl_tx),
        BackendRecvStream::Iroh(ctrl_rx),
        host_identity,
        expected_pin,
        limiter,
        &peer_key,
    )
    .await
}

struct CloseOnDrop {
    backend: Option<SessionBackend>,
    reason: &'static [u8],
}

impl CloseOnDrop {
    fn new(backend: SessionBackend) -> Self {
        Self {
            backend: Some(backend),
            reason: b"handshake aborted",
        }
    }

    fn backend(&self) -> &SessionBackend {
        self.backend.as_ref().expect("CloseOnDrop backend taken")
    }

    fn take(&mut self) -> SessionBackend {
        self.backend.take().expect("CloseOnDrop backend taken")
    }
}

impl Drop for CloseOnDrop {
    fn drop(&mut self) {
        if let Some(b) = self.backend.take() {
            b.close(0, self.reason);
        }
    }
}

async fn complete_host_handshake(
    backend: SessionBackend,
    mut ctrl_tx: BackendSendStream,
    mut ctrl_rx: BackendRecvStream,
    host_identity: &DeviceIdentity,
    expected_pin: Option<&str>,
    limiter: &PinRateLimiter,
    rate_limit_key: &str,
) -> Result<(Arc<PeerSession>, IncomingChannels, pb::Hello, Option<String>)> {
    let mut guard = CloseOnDrop::new(backend);
    let first_env = read_control_frame(&mut ctrl_rx).await?;
    let hello = match first_env.payload {
        Some(pb::control_envelope::Payload::Hello(h)) => h,
        _ => {
            return Err(OpenUUError::Protocol(
                "expected Hello as first control message".into(),
            ))
        }
    };

    let verified_peer_key =
        verify_channel_auth_proof(&hello.public_key, &hello.device_id, guard.backend());

    use crate::wan::PinCheck;
    let trusted = verified_peer_key.as_deref()
        .is_some_and(|key| host_identity.is_trusted_authenticated(&hello.device_id, key));
    let cloud_grant_ok = if !trusted
        && hello.pairing_pin.starts_with("sgt_")
        && !host_identity.cloud_url.is_empty()
        && !host_identity.cloud_bearer_token.is_empty()
    {
        crate::wan::verify_cloud_session_grant(
            &host_identity.cloud_url,
            &host_identity.cloud_bearer_token,
            &hello.pairing_pin,
        )
        .await
    } else {
        false
    };
    let auth_result = match expected_pin {
        None => PinCheck::Accepted,
        Some(_) if trusted || cloud_grant_ok => PinCheck::Accepted,
        Some(pin) => limiter.check_pin(rate_limit_key, !pin.is_empty() && hello.pairing_pin == pin),
    };
    let reject_reason = match auth_result {
        PinCheck::Accepted => "",
        PinCheck::Rejected => {
            tokio::time::sleep(Duration::from_millis(300)).await;
            crate::wan::UNIFIED_AUTH_OR_CODE_ERR
        }
        PinCheck::RateLimited => crate::wan::RATE_LIMIT_ERR,
    };

    let pin_ok = reject_reason.is_empty();
    let host_proof = if pin_ok {
        create_channel_auth_proof(host_identity, guard.backend())
    } else {
        String::new()
    };
    let ack = pb::ControlEnvelope {
        seq: 1,
        payload: Some(pb::control_envelope::Payload::HelloAck(pb::HelloAck {
            accepted: pin_ok,
            reason: reject_reason.to_string(),
            device_id: if pin_ok {
                host_identity.device_id.clone()
            } else {
                String::new()
            },
            device_name: if pin_ok {
                host_identity.device_name.clone()
            } else {
                String::new()
            },
            os: if pin_ok {
                std::env::consts::OS.to_string()
            } else {
                String::new()
            },
            public_key: host_proof,
        })),
    };
    ctrl_tx.write_all(&encode_control(&ack)?).await?;

    if !pin_ok {
        ctrl_tx.finish();
        let mut drain = [0u8; 16];
        let _ = tokio::time::timeout(Duration::from_millis(350), ctrl_rx.read_chunk(&mut drain)).await;
        let code = if auth_result == PinCheck::RateLimited { 2 } else { 1 };
        guard.take().close(code, b"auth rejected");
        return Err(OpenUUError::PairingRejected(reject_reason.to_string()));
    }

    let is_web_peer = hello.os.eq_ignore_ascii_case("web");
    let (session, channels) = spawn_session_loops(
        guard.take(),
        ctrl_tx,
        ctrl_rx,
        is_web_peer,
        hello.os.clone(),
        hello.device_name.clone(),
        host_identity.clone(),
        false,
    );
    session.set_host_diag_snapshot(HostDiagSnapshot {
        host_name: host_identity.device_name.clone(),
        host_os: std::env::consts::OS.to_string(),
        ..HostDiagSnapshot::default()
    });
    Ok((session, channels, hello, verified_peer_key))
}

/// Phase 1 dialed QUIC transport (Direct Quinn or Iroh) that has finished TLS/path setup
/// but has NOT opened the control stream or sent an application-level `Hello`.
///
/// Dropping this handle without calling [`PendingClientTransport::handshake`] immediately closes
/// the underlying QUIC connection with reason `"race lost"`, so losing Happy-Eyeballs race candidates
/// never establish or replace an active session on the Host.
pub struct PendingClientTransport {
    backend: Option<SessionBackend>,
    iroh_endpoint: Option<iroh::Endpoint>,
    host_cert_fp: Option<String>,
    host_endpoint_id: Option<String>,
}

impl PendingClientTransport {
    pub(crate) fn from_quinn(
        conn: Connection,
        host_cert_fp: Option<String>,
        host_endpoint_id: Option<String>,
    ) -> Self {
        let cert_fp = host_cert_fp
            .filter(|s| !s.is_empty())
            .or_else(|| extract_quinn_peer_cert_fingerprint(&conn));
        Self {
            backend: Some(SessionBackend::Quinn(conn)),
            iroh_endpoint: None,
            host_cert_fp: cert_fp,
            host_endpoint_id,
        }
    }

    pub fn link_telemetry(&self) -> Option<LinkTelemetry> {
        self.backend.as_ref().map(|b| b.link_telemetry())
    }

    pub fn host_cert_fingerprint(&self) -> Option<&str> {
        self.host_cert_fp.as_deref()
    }

    pub fn host_endpoint_id(&self) -> Option<&str> {
        self.host_endpoint_id.as_deref()
    }

    pub fn close(mut self) {
        if let Some(backend) = self.backend.take() {
            backend.close(0, b"cancelled");
        }
    }

    /// Phase 2: Open the control bidirectional stream and perform `Hello` / `HelloAck`
    /// authentication on this single winning transport.
    pub async fn handshake(
        self,
        client_identity: &DeviceIdentity,
        pairing_pin: &str,
    ) -> Result<(
        Arc<PeerSession>,
        IncomingChannels,
        pb::HelloAck,
        Option<String>,
        Option<String>,
    )> {
        self.handshake_with_options(client_identity, pairing_pin, false)
            .await
    }

    pub async fn handshake_with_options(
        mut self,
        client_identity: &DeviceIdentity,
        pairing_pin: &str,
        diagnostic_only: bool,
    ) -> Result<(
        Arc<PeerSession>,
        IncomingChannels,
        pb::HelloAck,
        Option<String>,
        Option<String>,
    )> {
        let backend = self
            .backend
            .take()
            .ok_or_else(|| OpenUUError::Protocol("pending transport already consumed".into()))?;
        let host_cert_fp = self.host_cert_fp.take();
        let fallback_ep_id = self.host_endpoint_id.take();

        let mut guard = CloseOnDrop::new(backend);
        let (ctrl_tx, ctrl_rx) = match guard.backend() {
            SessionBackend::Quinn(c) => {
                let (tx, rx) = c.open_bi().await?;
                (BackendSendStream::Quinn(tx), BackendRecvStream::Quinn(rx))
            }
            SessionBackend::Iroh(c) => {
                let (tx, rx) = c
                    .open_bi()
                    .await
                    .map_err(|e| OpenUUError::Wan(format!("iroh open_bi failed: {e}")))?;
                (BackendSendStream::Iroh(tx), BackendRecvStream::Iroh(rx))
            }
        };

        let (session, channels, ack, verified_host_pk) = complete_client_handshake(
            guard.take(),
            ctrl_tx,
            ctrl_rx,
            client_identity,
            pairing_pin,
            diagnostic_only,
            std::env::consts::OS,
        )
        .await?;

        // Only a winning, paired client may request more traversal rounds.
        // A losing dial, a failed PIN or a one-shot diagnostic must not do so.
        if !diagnostic_only {
            if let (Some(ep), Some(conn)) = (self.iroh_endpoint.take(), session.iroh_connection()) {
                tokio::spawn(crate::wan::retry::maintain(ep, conn.clone()));
            }
        }

        Ok((
            session,
            channels,
            ack,
            host_cert_fp,
            fallback_ep_id.or(verified_host_pk),
        ))
    }
}

impl Drop for PendingClientTransport {
    fn drop(&mut self) {
        if let Some(backend) = self.backend.take() {
            backend.close(0, b"race lost");
        }
    }
}

pub fn format_iroh_tunnel_ready_step(telemetry: &LinkTelemetry) -> String {
    let mode_zh = match telemetry.mode {
        LinkMode::Lan => "局域网直连",
        LinkMode::Tailscale => "Tailscale 直连",
        LinkMode::WanDirect => "P2P 直连",
        LinkMode::WanRelay => "加密中继",
    };
    if telemetry.rtt_ms > 0 {
        format!(
            "网络隧道已打通（{mode_zh} · {}ms），正在校验访问密码与设备身份...",
            telemetry.rtt_ms
        )
    } else {
        format!("网络隧道已打通（{mode_zh}），正在校验访问密码与设备身份...")
    }
}

/// Phase 1 lightweight QUIC+TLS reachability probe without sending `Hello`
/// (hosts silently ignore `PreHandshakeClosed` with zero PIN lockout or UI noise).
pub async fn probe_lan_host_reachable(
    host_addr: SocketAddr,
    expected_cert_fingerprint: Option<&str>,
    timeout: Duration,
) -> bool {
    let expected = expected_cert_fingerprint
        .map(str::trim)
        .filter(|s| s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit()))
        .map(|s| s.to_ascii_lowercase());
    match tokio::time::timeout(timeout, dial_host_pinned(host_addr, expected)).await {
        Ok(Ok(dialed)) => {
            dialed.close();
            true
        }
        _ => false,
    }
}

/// Phase 1: Dial a direct QUIC (`ip:port`) transport without sending `Hello`.
pub async fn dial_host_pinned(
    host_addr: SocketAddr,
    expected_cert_fingerprint: Option<String>,
) -> Result<PendingClientTransport> {
    init_crypto();
    let verifier = PinnedOrTofuVerifier {
        expected_fingerprint: expected_cert_fingerprint,
    };
    let mut client_crypto = rustls::ClientConfig::builder()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_no_client_auth();
    client_crypto.alpn_protocols = vec![ALPN_OPENUU.to_vec()];

    let quic_client_cfg = QuicClientConfig::try_from(client_crypto)
        .map_err(|e| OpenUUError::Crypto(format!("quic client config failed: {e}")))?;
    let mut client_config = quinn::ClientConfig::new(Arc::new(quic_client_cfg));
    let transport_cfg = if is_lan_or_private_ip(host_addr.ip()) {
        lan_transport_config()
    } else {
        wan_transport_config()
    };
    client_config.transport_config(transport_cfg);

    let bind_addr: SocketAddr = if host_addr.is_ipv4() {
        "0.0.0.0:0".parse().unwrap()
    } else {
        "[::]:0".parse().unwrap()
    };
    let mut endpoint = match (bind_tuned_udp(bind_addr, true), quinn::default_runtime()) {
        (Ok(sock), Some(runtime)) => Endpoint::new(EndpointConfig::default(), None, sock, runtime)?,
        _ => Endpoint::client(bind_addr)?,
    };
    endpoint.set_default_client_config(client_config);

    let conn = endpoint.connect(host_addr, "openuu.local")?.await?;
    let host_cert_fp = extract_quinn_peer_cert_fingerprint(&conn);
    Ok(PendingClientTransport {
        backend: Some(SessionBackend::Quinn(conn)),
        iroh_endpoint: None,
        host_cert_fp,
        host_endpoint_id: None,
    })
}

/// Connect to a OpenUU Host over direct QUIC (`ip:port`) and perform the Hello handshake.
pub async fn connect_to_host(
    client_identity: &DeviceIdentity,
    host_addr: SocketAddr,
    pairing_pin: &str,
) -> Result<(Arc<PeerSession>, IncomingChannels, pb::HelloAck)> {
    let (session, ch, ack, _fp, _pk) =
        connect_to_host_pinned(client_identity, host_addr, pairing_pin, None).await?;
    Ok((session, ch, ack))
}

/// Connect to a OpenUU Host over direct QUIC (`ip:port`), optionally enforcing expected TLS cert fingerprint.
pub async fn connect_to_host_pinned(
    client_identity: &DeviceIdentity,
    host_addr: SocketAddr,
    pairing_pin: &str,
    expected_cert_fingerprint: Option<String>,
) -> Result<(
    Arc<PeerSession>,
    IncomingChannels,
    pb::HelloAck,
    Option<String>,
    Option<String>,
)> {
    connect_to_host_pinned_with_options(
        client_identity,
        host_addr,
        pairing_pin,
        expected_cert_fingerprint,
        false,
    )
    .await
}

pub async fn connect_to_host_pinned_with_options(
    client_identity: &DeviceIdentity,
    host_addr: SocketAddr,
    pairing_pin: &str,
    expected_cert_fingerprint: Option<String>,
    diagnostic_only: bool,
) -> Result<(
    Arc<PeerSession>,
    IncomingChannels,
    pb::HelloAck,
    Option<String>,
    Option<String>,
)> {
    let pending = dial_host_pinned(host_addr, expected_cert_fingerprint).await?;
    pending
        .handshake_with_options(client_identity, pairing_pin, diagnostic_only)
        .await
}

/// Phase 1: Dial an `iroh` P2P/Relay transport without sending `Hello`.
pub async fn dial_iroh_with_progress<F>(
    endpoint: &iroh::Endpoint,
    target_addr: EndpointAddr,
    mut on_step: F,
) -> Result<PendingClientTransport>
where
    F: FnMut(&str),
{
    let direct_cnt = target_addr.ip_addrs().count();
    let ipv6_cnt = target_addr.ip_addrs().filter(|sa| sa.is_ipv6()).count();
    let relay_cnt = target_addr.relay_urls().count();

    let initial_msg = if direct_cnt > 0 && relay_cnt > 0 {
        if ipv6_cnt > 0 {
            format!(
                "正在并发发起 IPv6 / UDP 打洞（{direct_cnt} 个候选地址）与中继保底握手..."
            )
        } else {
            format!("正在并发发起 P2P 打洞（{direct_cnt} 个候选地址）与加密中继握手...")
        }
    } else if direct_cnt > 0 {
        format!("正在向 {direct_cnt} 个候选直连地址发起 UDP / IPv6 穿透...")
    } else {
        "正在通过加密中继节点寻呼远端主机...".to_string()
    };
    on_step(&initial_msg);

    let connect_fut = endpoint.connect(target_addr, ALPN_OPENUU);
    tokio::pin!(connect_fut);

    let checkpoints: &[(u64, &str)] = &[
        (2500, "正在穿透双端路由器 NAT 防火墙，协商最优低延迟路径..."),
        (
            6000,
            "直连打洞响应较慢，正在并行等待加密中继通道兜底握手（已用时 6s）...",
        ),
        (
            11000,
            "跨网链路延迟较高，仍在持续重试握手中（已用时 11s）...",
        ),
        (
            16500,
            "仍在等待远端主机响应（16s / 22s 超时保护，请确认被控端在线）...",
        ),
    ];
    let started = std::time::Instant::now();
    let mut next_cp = 0usize;

    let conn = loop {
        if next_cp < checkpoints.len() {
            let (target_ms, msg) = checkpoints[next_cp];
            let target_dur = Duration::from_millis(target_ms);
            let wait_dur = target_dur.saturating_sub(started.elapsed());
            tokio::select! {
                biased;
                res = &mut connect_fut => {
                    break res.map_err(|e| OpenUUError::Wan(format!("iroh P2P/Relay connect failed: {e}")))?;
                }
                _ = tokio::time::sleep(wait_dur) => {
                    on_step(msg);
                    next_cp += 1;
                }
            }
        } else {
            break connect_fut
                .await
                .map_err(|e| OpenUUError::Wan(format!("iroh P2P/Relay connect failed: {e}")))?;
        }
    };

    let host_endpoint_id = conn.remote_id().to_string();
    Ok(PendingClientTransport {
        backend: Some(SessionBackend::Iroh(conn)),
        iroh_endpoint: Some(endpoint.clone()),
        host_cert_fp: None,
        host_endpoint_id: Some(host_endpoint_id),
    })
}

/// Connect to a remote OpenUU Host over `iroh` (P2P IPv6/UDP hole-punching + HK/n0 Relay fallback).
pub async fn connect_via_iroh(
    endpoint: &iroh::Endpoint,
    client_identity: &DeviceIdentity,
    target_addr: EndpointAddr,
    pairing_pin: &str,
) -> Result<(
    Arc<PeerSession>,
    IncomingChannels,
    pb::HelloAck,
    String,
)> {
    connect_via_iroh_with_progress(endpoint, client_identity, target_addr, pairing_pin, |_| {}).await
}

/// Same as [`connect_via_iroh`], emitting real-time step descriptions as NAT hole-punching,
/// relay fallback, and TLS channel-bound `Hello` authentication progress.
pub async fn connect_via_iroh_with_progress<F>(
    endpoint: &iroh::Endpoint,
    client_identity: &DeviceIdentity,
    target_addr: EndpointAddr,
    pairing_pin: &str,
    mut on_step: F,
) -> Result<(
    Arc<PeerSession>,
    IncomingChannels,
    pb::HelloAck,
    String,
)>
where
    F: FnMut(&str),
{
    let pending = dial_iroh_with_progress(endpoint, target_addr, &mut on_step).await?;
    if let Some(telemetry) = pending.link_telemetry() {
        on_step(&format_iroh_tunnel_ready_step(&telemetry));
    }
    let host_endpoint_id = pending.host_endpoint_id().unwrap_or_default().to_string();
    let (session, channels, ack, _cert_fp, verified_pk) =
        pending.handshake(client_identity, pairing_pin).await?;

    Ok((
        session,
        channels,
        ack,
        verified_pk.unwrap_or(host_endpoint_id),
    ))
}

async fn complete_client_handshake(
    backend: SessionBackend,
    mut ctrl_tx: BackendSendStream,
    mut ctrl_rx: BackendRecvStream,
    client_identity: &DeviceIdentity,
    pairing_pin: &str,
    diagnostic_only: bool,
    client_os: &str,
) -> Result<(
    Arc<PeerSession>,
    IncomingChannels,
    pb::HelloAck,
    Option<String>,
)> {
    let mut guard = CloseOnDrop::new(backend);
    let client_proof = create_channel_auth_proof(client_identity, guard.backend());
    let hello = pb::ControlEnvelope {
        seq: 1,
        payload: Some(pb::control_envelope::Payload::Hello(pb::Hello {
            protocol_version: PROTOCOL_VERSION,
            device_id: client_identity.device_id.clone(),
            device_name: client_identity.device_name.clone(),
            os: client_os.to_string(),
            pairing_pin: pairing_pin.to_string(),
            public_key: client_proof,
            diagnostic_only,
        })),
    };
    ctrl_tx.write_all(&encode_control(&hello)?).await?;

    let ack_env = match read_control_frame(&mut ctrl_rx).await {
        Ok(ack) => ack,
        Err(err) => {
            let reason = guard.backend().pairing_close_reason();
            return Err(reason.map_or(err, |msg| OpenUUError::PairingRejected(msg.to_string())));
        }
    };
    let ack = match ack_env.payload {
        Some(pb::control_envelope::Payload::HelloAck(a)) => a,
        _ => {
            return Err(OpenUUError::Protocol(
                "expected HelloAck from host".into(),
            ))
        }
    };

    if !ack.accepted {
        return Err(OpenUUError::PairingRejected(ack.reason));
    }

    let verified_host_pk = verify_channel_auth_proof(&ack.public_key, &ack.device_id, guard.backend());
    let (session, channels) = spawn_session_loops(
        guard.take(),
        ctrl_tx,
        ctrl_rx,
        false,
        ack.os.clone(),
        ack.device_name.clone(),
        client_identity.clone(),
        true,
    );
    Ok((session, channels, ack, verified_host_pk))
}

pub(crate) fn handle_diag_envelope(
    env: &pb::ControlEnvelope,
    host_diag: &Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: &DiagWaiterMap,
    ctrl_in_tx: &mpsc::Sender<(Bytes, ControlRoute)>,
) -> bool {
    match &env.payload {
        Some(pb::control_envelope::Payload::DiagProbeReq(req)) => {
            let echo_len = (req.echo_bytes as usize).min(512 * 1024);
            let payload_bytes = if echo_len == 0 {
                Vec::new()
            } else {
                diag_echo_pattern_512k()[..echo_len].to_vec()
            };
            let snap = host_diag
                .read()
                .map(|g| g.clone())
                .unwrap_or_default();
            let resp_env = pb::ControlEnvelope {
                seq: env.seq,
                payload: Some(pb::control_envelope::Payload::DiagProbeResp(
                    pb::DiagProbeResponse {
                        probe_id: req.probe_id,
                        client_send_us: req.client_send_us,
                        host_os: snap.host_os,
                        host_name: snap.host_name,
                        active_streams: snap.active_streams,
                        target_fps: snap.target_fps,
                        dynamic_res_enabled: snap.dynamic_res_enabled,
                        has_screen_permission: snap.has_screen_permission,
                        has_input_permission: snap.has_input_permission,
                        downlink_payload: payload_bytes,
                        host_nat_type: snap.host_nat_type,
                        host_has_ipv6: snap.host_has_ipv6,
                        host_tun_detected: snap.host_tun_detected,
                        host_tun_interface: snap.host_tun_interface,
                        host_proxy_detected: snap.host_proxy_detected,
                        host_proxy_detail: snap.host_proxy_detail,
                    },
                )),
            };
            if let Ok(encoded) = encode_control(&resp_env) {
                let tx = ctrl_in_tx.clone();
                let framed = Bytes::from(encoded);
                tokio::spawn(async move {
                    let _ = tx.send((framed, ControlRoute::BypassWebRtc)).await;
                });
            }
            true
        }
        Some(pb::control_envelope::Payload::DiagProbeResp(resp)) => {
            let waiter = diag_waiters
                .lock()
                .ok()
                .and_then(|mut g| g.remove(&resp.probe_id));
            if let Some(w) = waiter {
                let _ = w.send(resp.clone());
            }
            true
        }
        _ => false,
    }
}

#[allow(clippy::too_many_arguments)]
fn spawn_session_loops(
    backend: SessionBackend,
    mut control_tx: BackendSendStream,
    mut control_rx: BackendRecvStream,
    is_web_host_peer: bool,
    peer_os: String,
    peer_name: String,
    local_identity: DeviceIdentity,
    is_client_role: bool,
) -> (Arc<PeerSession>, IncomingChannels) {
    let (ctrl_out_tx, ctrl_out_rx) = mpsc::channel::<pb::ControlEnvelope>(256);
    let (vid_out_tx, vid_out_rx) = mpsc::channel::<VideoFrame>(48);
    let (aud_out_tx, aud_out_rx) = mpsc::channel::<AudioFrame>(96);
    let (ctrl_in_tx, mut ctrl_in_rx) = mpsc::channel::<(Bytes, ControlRoute)>(512);
    let (vid_in_tx, mut vid_in_rx) = mpsc::channel::<QueuedVideo>(12);
    let (congestion_tx, congestion_rx) = mpsc::channel(32);
    let video_stopped = Arc::new(tokio::sync::Notify::new());
    let stopped = video_stopped.clone();
    let (aud_in_tx, mut aud_in_rx) = mpsc::channel::<Bytes>(96);
    let video_admission = Arc::new(std::sync::Mutex::new(VideoAdmission::default()));
    let direct_quic: Arc<std::sync::RwLock<Option<crate::holepunch::DirectQuicUpgradeHandle>>> =
        Arc::new(std::sync::RwLock::new(None));
    let webrtc_bridge: Arc<std::sync::RwLock<Option<WebRtcBridgeHandle>>> =
        Arc::new(std::sync::RwLock::new(None));
    let host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>> =
        Arc::new(std::sync::RwLock::new(HostDiagSnapshot::default()));
    let diag_waiters: DiagWaiterMap =
        Arc::new(std::sync::Mutex::new(std::collections::HashMap::new()));
    // Give LAN / fast ICE a chance to avoid relay traffic. A late offer must
    // not restart this window or suspend a relay stream already on screen.
    let webrtc_hold_until: Arc<std::sync::Mutex<Option<Instant>>> = Arc::new(
        std::sync::Mutex::new(if is_web_host_peer {
            Some(Instant::now() + Duration::from_millis(600))
        } else {
            None
        }),
    );

    // Dedicated signaling relay forwarder -> routes `WebRtcSignal` & `HolePunchSignal` strictly over base control stream
    let (signal_in_tx, mut signal_in_rx) = mpsc::channel::<Bytes>(64);
    let ctrl_in_tx_for_sig = ctrl_in_tx.clone();
    tokio::spawn(async move {
        while let Some(framed) = signal_in_rx.recv().await {
            if ctrl_in_tx_for_sig
                .send((framed, ControlRoute::SignalingOnly))
                .await
                .is_err()
            {
                break;
            }
        }
    });

    // Optional Native Hole-Punch Orchestrator (only over non-Web Iroh WAN sessions)
    let mut hp_sig_tx_slot: Option<mpsc::Sender<pb::HolePunchSignal>> = None;
    let mut holepunch_retry_tx_slot: Option<mpsc::Sender<()>> = None;
    let mut holepunch_task = None;
    if let (false, SessionBackend::Iroh(connection)) = (is_web_host_peer, &backend) {
        if let Some(hp_key) = backend.export_holepunch_key() {
            let (hp_tx, mut hp_rx) = mpsc::channel::<pb::HolePunchSignal>(32);
            hp_sig_tx_slot = Some(hp_tx);
            if !is_client_role {
                crate::holepunch::spawn_host_holepunch_coordinator(
                    hp_rx,
                    signal_in_tx.clone(),
                    local_identity,
                    hp_key,
                    Arc::clone(&direct_quic),
                    ctrl_out_tx.clone(),
                    vid_out_tx.clone(),
                    aud_out_tx.clone(),
                    ctrl_in_tx.clone(),
                    Arc::clone(&host_diag),
                    Arc::clone(&diag_waiters),
                );
            } else {
                let (retry_tx, mut retry_rx) = mpsc::channel::<()>(1);
                holepunch_retry_tx_slot = Some(retry_tx);
                let connection = connection.clone();
                let sig_tx_hp = signal_in_tx.clone();
                let client_id_hp = local_identity;
                let slot_hp = Arc::clone(&direct_quic);
                let cout_hp = ctrl_out_tx.clone();
                let vout_hp = vid_out_tx.clone();
                let aout_hp = aud_out_tx.clone();
                let cin_hp = ctrl_in_tx.clone();
                let hdiag_hp = Arc::clone(&host_diag);
                let dw_hp = Arc::clone(&diag_waiters);
                holepunch_task = Some(tokio::spawn(async move {
                    let upgrade_loop = async {
                        // Allow a brief grace window for Iroh's own direct path before launching OUP1/TUR1.
                        tokio::time::sleep(Duration::from_millis(350)).await;
                        let mut paths = connection.paths_stream();
                        while paths
                            .wait_any(|path| path.is_selected() && path.is_relay())
                            .await
                            .is_some()
                        {
                            let _ = retry_rx.try_recv();
                            let outcome = crate::holepunch::run_client_holepunch_upgrade(
                                &mut hp_rx,
                                sig_tx_hp.clone(),
                                client_id_hp.clone(),
                                hp_key,
                                Arc::clone(&slot_hp),
                                cout_hp.clone(),
                                vout_hp.clone(),
                                aout_hp.clone(),
                                cin_hp.clone(),
                                Arc::clone(&hdiag_hp),
                                Arc::clone(&dw_hp),
                            )
                            .await;

                            let active_upgrade = slot_hp.read().ok().and_then(|slot| {
                                slot.as_ref().map(|handle| {
                                    (handle.connection().clone(), handle.is_udp_relay())
                                })
                            });
                            if let Some((direct_connection, is_udp_relay)) = active_upgrade {
                                let promoted_to_iroh_direct = if is_udp_relay {
                                    tokio::select! {
                                        _ = direct_connection.closed() => false,
                                        direct = paths.wait_any(|path| path.is_selected() && !path.is_relay()) => direct.is_some(),
                                    }
                                } else {
                                    direct_connection.closed().await;
                                    false
                                };
                                let was_disabled = slot_hp
                                    .write()
                                    .ok()
                                    .and_then(|mut slot| slot.take())
                                    .map(|handle| {
                                        let disabled = handle.was_disabled_by_server();
                                        handle.shutdown();
                                        disabled
                                    })
                                    .unwrap_or(false);
                                if promoted_to_iroh_direct {
                                    continue;
                                }
                                if !was_disabled {
                                    let _ = tokio::time::timeout(
                                        Duration::from_secs(4),
                                        retry_rx.recv(),
                                    )
                                    .await;
                                    continue;
                                }
                            } else if outcome == crate::holepunch::HolePunchUpgradeOutcome::Upgraded {
                                continue;
                            }

                            let retry = tokio::select! {
                                request = retry_rx.recv() => request.is_some(),
                                direct = paths.wait_any(|path| path.is_selected() && !path.is_relay()) => direct.is_some(),
                            };
                            if !retry {
                                break;
                            }
                        }
                    };
                    tokio::select! {
                        biased;
                        _ = connection.closed() => {}
                        _ = upgrade_loop => {}
                    }
                }));
            }
        }
    }

    // Control stream writer: prefers Direct QUIC upgrade -> WebRTC P2P -> Base QUIC/Iroh
    control_tx.set_priority(10);
    let backend_ctrl_tx = backend.clone();
    let control_mailbox = Arc::new(ControlMailbox::default());
    let mailbox = Arc::clone(&control_mailbox);
    let direct_for_ctrl_tx = Arc::clone(&direct_quic);
    let bridge_for_ctrl_tx = Arc::clone(&webrtc_bridge);
    tokio::spawn(async move {
        loop {
            let (framed, route) = tokio::select! {
                next = ctrl_in_rx.recv() => match next {
                    Some(msg) => msg,
                    None => break,
                },
                env = mailbox.next() => {
                    let Ok(framed) = encode_control(&env) else { continue };
                    (Bytes::from(framed), ControlRoute::Normal)
                }
            };
            if route != ControlRoute::SignalingOnly {
                let sent_direct = direct_for_ctrl_tx
                    .read()
                    .ok()
                    .and_then(|g| g.as_ref().map(|h| h.try_send_control(framed.clone())))
                    .unwrap_or(false);
                if sent_direct {
                    continue;
                }
            }
            if route == ControlRoute::Normal && framed.len() > 4 {
                let sent_via_webrtc = bridge_for_ctrl_tx
                    .read()
                    .ok()
                    .and_then(|g| {
                        g.as_ref()
                            .map(|h| h.try_send_control_payload(framed.slice(4..)))
                    })
                    .unwrap_or(false);
                if sent_via_webrtc {
                    continue;
                }
            }
            if control_tx.write_all(&framed).await.is_err() {
                backend_ctrl_tx.close(0, b"control tx write failed");
                break;
            }
        }
    });

    // Video stream writer: prefers Direct QUIC upgrade -> WebRTC P2P -> Base QUIC/Iroh per-window streams
    let backend_video_tx = backend.clone();
    let admission_writer = Arc::clone(&video_admission);
    let initial_video_tel = backend.link_telemetry();
    let mut video_lan = initial_video_tel.mode == LinkMode::Lan;
    let mut video_is_relay = initial_video_tel.mode == LinkMode::WanRelay;
    let mut video_rtt_ms: u64 = u64::from(initial_video_tel.rtt_ms);
    let direct_for_video_tx = Arc::clone(&direct_quic);
    let bridge_for_video_tx = Arc::clone(&webrtc_bridge);
    let hold_for_video_tx = Arc::clone(&webrtc_hold_until);
    // Use WeakSender so the video writer (kept alive by PeerSession.video_in_tx) never keeps
    // `ctrl_out_rx` open after `control_rx` / `accept_uni` end on disconnect.
    let ctrl_out_tx_for_vid = ctrl_out_tx.downgrade();
    tokio::spawn(async move {
        let mut video_streams: std::collections::HashMap<u32, BackendSendStream> =
            std::collections::HashMap::new();
        let mut last_kf_req: std::collections::HashMap<u32, Instant> =
            std::collections::HashMap::new();
        let mut direct_video_id = None;
        let mut next_sample = Instant::now();
        let mut stalled_windows = HashSet::new();
        let mut held = std::collections::HashSet::<u32>::new();
        let mut awaiting_webrtc_idr = std::collections::HashSet::<u32>::new();
        let holding = || {
            hold_for_video_tx
                .lock()
                .ok()
                .and_then(|g| *g)
                .is_some_and(|t| t > Instant::now())
                && !direct_for_video_tx
                    .read()
                    .ok()
                    .is_some_and(|g| g.as_ref().is_some_and(|h| h.is_alive()))
                && !bridge_for_video_tx
                    .read()
                    .ok()
                    .is_some_and(|g| g.as_ref().is_some_and(|h| h.is_media_ready()))
        };
        let mut batch: Vec<QueuedVideo> = Vec::with_capacity(16);
        let mut lifetimes = HashMap::<u32, WindowLifetime>::new();
        loop {
            // ICE can finish (or time out) while a shared window is static.
            // Ask for a fresh IDR for every skipped window on either path.
            // A deliberate startup hold is not congestion.
            if !held.is_empty() && !holding() {
                let Some(tx) = ctrl_out_tx_for_vid.upgrade() else {
                    break;
                };
                held.retain(|&window_id| tx.try_send(keyframe_request(window_id)).is_err());
            }
            let first = tokio::select! {
                biased;
                _ = stopped.notified() => {
                    lifetimes.retain(|id, token| {
                        if token.has_changed().is_ok() { return true; }
                        if let Some(mut stream) = video_streams.remove(id) { stream.reset_zero(); }
                        stalled_windows.remove(id);
                        held.remove(id);
                        awaiting_webrtc_idr.remove(id);
                        last_kf_req.remove(id);
                        false
                    });
                    continue;
                }
                frame = vid_in_rx.recv() => match frame {
                    Some(frame) => frame,
                    None => break,
                },
                _ = tokio::time::sleep(Duration::from_millis(50)), if !held.is_empty() => continue,
            };
            batch.clear();
            batch.push(first);
            admission_writer.lock().unwrap().collect_batch(&mut vid_in_rx, &mut batch);
            let len = batch.len();
            let mut reset_windows: std::collections::HashSet<u32> =
                std::collections::HashSet::new();
            for i in 0..len {
                let mut lifetime = batch[i].lifetime.clone();
                if lifetime.has_changed().is_err() { continue; }
                let frame_bytes = &batch[i].bytes;
                if frame_bytes.len() < 7 {
                    continue;
                }
                let is_idr = (frame_bytes[1] & 0x01) != 0;
                let win_id = u32::from_be_bytes([
                    frame_bytes[3],
                    frame_bytes[4],
                    frame_bytes[5],
                    frame_bytes[6],
                ]);
                if lifetimes.get(&win_id).is_some_and(|t| !t.same_channel(&lifetime)) {
                    if let Some(mut old) = video_streams.remove(&win_id) { old.reset_zero(); }
                    stalled_windows.remove(&win_id);
                    held.remove(&win_id);
                    awaiting_webrtc_idr.remove(&win_id);
                    last_kf_req.remove(&win_id);
                }
                lifetimes.insert(win_id, lifetime.clone());
                let win_slice = &frame_bytes[3..7];
                if i + 1 < len {
                    let superseded_by_idr = batch[(i + 1)..].iter().any(|later| {
                        let data = &later.bytes;
                        later.lifetime.same_channel(&lifetime) && data.len() >= 7
                            && (data[1] & 0x01) != 0 && &data[3..7] == win_slice
                    });
                    if superseded_by_idr {
                        reset_windows.insert(win_id);
                        continue;
                    }
                }

                // Fast-path 1: route directly over native QUIC Hole-Punch connection when upgraded!
                let active_direct = direct_for_video_tx
                    .read()
                    .ok()
                    .and_then(|slot| slot.as_ref().filter(|handle| handle.is_alive()).cloned());
                let active_direct_id = active_direct
                    .as_ref()
                    .map(|handle| handle.connection().stable_id());
                let now = Instant::now();
                // WebRTC media need not travel over the QUIC signaling path.
                if !is_web_host_peer && (now >= next_sample || active_direct_id != direct_video_id) {
                    let sample = match &active_direct {
                        Some(handle) => {
                            let is_udp_relay = handle.is_udp_relay();
                            let conn = handle.connection();
                            let stats = conn.stats();
                            let mode = handle.link_telemetry().map(|t| t.mode).unwrap_or(LinkMode::WanDirect);
                            Some(PathSample {
                                path: VideoPath::Direct(conn.stable_id()),
                                rtt: conn.rtt(),
                                lan: mode == LinkMode::Lan,
                                is_relay: is_udp_relay || mode == LinkMode::WanRelay,
                                sent: stats.udp_tx.bytes,
                                lost: stats.path.lost_bytes,
                                estimate_bps: None,
                            })
                        }
                        None => backend_video_tx.video_path_sample(),
                    };
                    if let Some(sample) = sample {
                        video_lan = sample.lan;
                        video_is_relay = sample.is_relay;
                        video_rtt_ms = sample.rtt.as_millis() as u64;
                        admission_writer.lock().unwrap().pacer.sample(now, sample);
                    }
                }
                if now >= next_sample || active_direct_id != direct_video_id {
                    next_sample = now + Duration::from_millis(if video_lan { 250 } else { 1000 });
                }
                if active_direct_id != direct_video_id {
                    // Changing routes invalidates every window's stream, including
                    // static windows that won't produce another frame on their own.
                    for (id, mut old_stream) in video_streams.drain() {
                        old_stream.reset_zero();
                        stalled_windows.insert(id);
                    }
                    held.clear();
                    awaiting_webrtc_idr.clear();
                    direct_video_id = active_direct_id;
                    if let Some(tx) = ctrl_out_tx_for_vid.upgrade() {
                        let _ = tx.try_send(keyframe_request(0));
                    }
                }
                let queue_delay = batch[i].queued_at.elapsed();
                if is_idr {
                    stalled_windows.remove(&win_id);
                } else if stalled_windows.contains(&win_id) {
                    continue;
                }

                // Fast-path 2: route directly over WebRTC P2P DataChannel if open!
                if active_direct.is_none() {
                    if holding() {
                        held.insert(win_id);
                        awaiting_webrtc_idr.insert(win_id);
                        continue;
                    }
                    if is_idr {
                        held.remove(&win_id);
                    } else if awaiting_webrtc_idr.contains(&win_id) {
                        continue;
                    }
                    if awaiting_webrtc_idr.remove(&win_id) {
                        reset_windows.insert(win_id);
                    }
                    let sent_webrtc = bridge_for_video_tx
                        .read()
                        .ok()
                        .and_then(|g| g.as_ref().map(|h| h.try_send_media(DC_KIND_VIDEO, frame_bytes.clone())))
                        .unwrap_or(false);
                    if sent_webrtc {
                        admission_writer.lock().unwrap().delivered(win_id, &lifetime, queue_delay);
                        continue;
                    }
                }

                if is_idr {
                    let should_reset = admission_writer.lock().unwrap().reset.remove(&win_id);
                    if should_reset {
                        reset_windows.insert(win_id);
                    }
                }
                if reset_windows.remove(&win_id) {
                    if let Some(mut old_stream) = video_streams.remove(&win_id) {
                        old_stream.reset_zero();
                    }
                }
                // Bound writes by path RTT: tight on LAN (90ms) to keep cursor crisp,
                // adaptive on WAN/Relay so ordinary TCP/WAN retransmit jitter does not
                // reset the video stream and trigger a cascading IDR storm.
                // Direct Unlimited Quality (mode 99) relaxes direct write deadlines so
                // 4K/5K native frames do not trip false backlog stream-reset loops.
                let unlimited_direct = admission_writer
                    .lock()
                    .unwrap()
                    .pacer
                    .is_unlimited_direct();
                let write_timeout = if unlimited_direct && !video_is_relay {
                    Duration::from_millis(if is_idr { 2500 } else { 900 })
                } else if video_lan && !is_idr {
                    Duration::from_millis(90).saturating_sub(batch[i].queued_at.elapsed())
                } else if video_is_relay {
                    let ms = if is_idr {
                        video_rtt_ms.saturating_mul(6).clamp(1200, 2200)
                    } else {
                        video_rtt_ms.saturating_mul(4).clamp(450, 1200)
                    };
                    Duration::from_millis(ms)
                } else {
                    Duration::from_millis(if is_idr { 1000 } else { 300 })
                };
                let write = async {
                    use std::collections::hash_map::Entry;
                    let stream = match video_streams.entry(win_id) {
                        Entry::Occupied(entry) => entry.into_mut(),
                        Entry::Vacant(entry) => {
                            let mut stream = match &active_direct {
                                Some(handle) => BackendSendStream::Quinn(handle.connection().open_uni().await?),
                                None => backend_video_tx.open_uni().await?,
                            };
                            stream.set_priority(0);
                            stream.write_all(&[StreamType::Video as u8]).await?;
                            entry.insert(stream)
                        }
                    };
                    stream.write_all(frame_bytes).await
                };
                let result = tokio::select! {
                    biased;
                    _ = lifetime.changed() => continue,
                    _ = std::future::ready(()), if write_timeout.is_zero() => None,
                    result = tokio::time::timeout(write_timeout, write) => result.ok(),
                };
                if matches!(result, Some(Ok(()))) {
                    admission_writer.lock().unwrap().delivered(win_id, &lifetime, queue_delay);
                    continue;
                }
                let timed_out = result.is_none();
                if let Some(handle) = &active_direct {
                    // Give an isolated late delta frame a chance to recover on the
                    // same link. If even the recovery IDR stalls, resume on Iroh.
                    if result.is_some() || is_idr {
                        handle.mark_dead();
                    }
                }
                if let Some(mut clogged) = video_streams.remove(&win_id) {
                    clogged.reset_zero();
                }
                stalled_windows.insert(win_id);
                let kf_cooldown = Duration::from_millis(if video_is_relay { 1500 } else { 350 });
                let mut nudged_idr = false;
                let should_nudge = last_kf_req.get(&win_id)
                    .is_none_or(|prev| prev.elapsed() >= kf_cooldown);
                if should_nudge {
                    if let Some(tx) = ctrl_out_tx_for_vid.upgrade() {
                        if tx.try_send(keyframe_request(win_id)).is_ok() {
                            last_kf_req.insert(win_id, Instant::now());
                            nudged_idr = true;
                        }
                    }
                }
                {
                    let mut state = admission_writer.lock().unwrap();
                    if lifetime.has_changed().is_err() { continue; }
                    if !state.pending.contains_key(&win_id) {
                        state.broken.insert(win_id);
                    }
                    state.reset.insert(win_id);
                    state.record_stall(win_id, &lifetime, timed_out, nudged_idr);
                }
            }
            admission_writer.lock().unwrap().pacer.end_batch();
        }
    });

    // Audio stream writer: prefers Direct QUIC upgrade -> WebRTC P2P -> QUIC/Iroh stream (`0x02`).
    let backend_audio_tx = backend.clone();
    let direct_for_audio_tx = Arc::clone(&direct_quic);
    let bridge_for_audio_tx = Arc::clone(&webrtc_bridge);
    let hold_for_audio_tx = Arc::clone(&webrtc_hold_until);
    tokio::spawn(async move {
        let mut audio_stream: Option<BackendSendStream> = None;
        let mut direct_audio_id = None;
        let mut batch: Vec<Bytes> = Vec::with_capacity(16);
        while let Some(first) = aud_in_rx.recv().await {
            batch.clear();
            batch.push(first);
            while let Ok(next) = aud_in_rx.try_recv() {
                batch.push(next);
            }
            if batch.len() > 14 {
                if let Some(mut old_stream) = audio_stream.take() {
                    old_stream.reset_zero();
                }
                let keep_from = batch.len() - 8;
                let mut trimmed: Vec<Bytes> = Vec::with_capacity(9);
                for (idx, pkt) in batch.iter().enumerate() {
                    let is_cfg = pkt.len() >= 2 && (pkt[1] & AUDIO_FLAG_CONFIG) != 0;
                    if is_cfg || idx >= keep_from {
                        trimmed.push(pkt.clone());
                    }
                }
                batch = trimmed;
            }
            let active_direct = direct_for_audio_tx
                .read()
                .ok()
                .and_then(|slot| slot.as_ref().filter(|handle| handle.is_alive()).cloned());
            let active_direct_id = active_direct
                .as_ref()
                .map(|handle| handle.connection().stable_id());
            let mut using_direct_audio = active_direct.is_some();
            if active_direct_id != direct_audio_id {
                if let Some(mut old_stream) = audio_stream.take() {
                    old_stream.reset_zero();
                }
                direct_audio_id = active_direct_id;
            }
            for frame_bytes in &batch {
                if !using_direct_audio {
                    let sent_webrtc = bridge_for_audio_tx
                        .read()
                        .ok()
                        .and_then(|g| g.as_ref().map(|h| h.try_send_media(DC_KIND_AUDIO, frame_bytes.clone())))
                        .unwrap_or(false);
                    if sent_webrtc {
                        continue;
                    }
                    let is_cfg = frame_bytes.len() >= 2 && (frame_bytes[1] & AUDIO_FLAG_CONFIG) != 0;
                    let holding = hold_for_audio_tx
                        .lock()
                        .ok()
                        .and_then(|g| *g)
                        .map(|until| Instant::now() < until)
                        .unwrap_or(false);
                    if holding && !is_cfg {
                        continue;
                    }
                }
                if audio_stream.is_none() {
                    let open_res = if let Some(handle) = active_direct.as_ref().filter(|_| using_direct_audio) {
                        match handle.connection().open_uni().await {
                            Ok(s) => Ok(BackendSendStream::Quinn(s)),
                            Err(_) => {
                                handle.mark_dead();
                                using_direct_audio = false;
                                backend_audio_tx.open_uni().await
                            }
                        }
                    } else {
                        backend_audio_tx.open_uni().await
                    };
                    match open_res {
                        Ok(mut s) => {
                            s.set_priority(5);
                            if s.write_all(&[StreamType::Audio as u8]).await.is_err() {
                                if using_direct_audio {
                                    if let Some(handle) = &active_direct {
                                        handle.mark_dead();
                                    }
                                    using_direct_audio = false;
                                    continue;
                                }
                                break;
                            }
                            audio_stream = Some(s);
                        }
                        Err(_) => break,
                    }
                }
                if let Some(s) = audio_stream.as_mut() {
                    if s.write_all(frame_bytes).await.is_err() {
                        audio_stream = None;
                        if using_direct_audio {
                            if let Some(handle) = &active_direct {
                                handle.mark_dead();
                            }
                            using_direct_audio = false;
                        }
                    }
                }
            }
        }
    });

    // Control stream reader (intercepts `HolePunchSignal`, `WebRtcSignal` & `DiagProbe` cleanly)
    let ctrl_out_tx_blob = ctrl_out_tx.clone();
    let ctrl_in_tx_for_diag = ctrl_in_tx.clone();
    let host_diag_for_rx = Arc::clone(&host_diag);
    let diag_waiters_for_rx = Arc::clone(&diag_waiters);
    let direct_for_ctrl_rx = Arc::clone(&direct_quic);
    let bridge_for_ctrl_rx = Arc::clone(&webrtc_bridge);
    let hold_for_ctrl_rx = Arc::clone(&webrtc_hold_until);
    let hp_sig_tx_for_rx = hp_sig_tx_slot;
    tokio::spawn(async move {
        type PendingOffer = std::pin::Pin<
            Box<dyn std::future::Future<Output = Result<(WebRtcBridgeHandle, String)>> + Send>,
        >;
        // The reader owns the negotiation so a second offer, fallback or
        // disconnect cancels the pending answer before it can install a bridge.
        let mut pending_offer: Option<PendingOffer> = None;
        let mut pending_ice = Vec::<String>::new();
        loop {
            // read_exact may consume a partial length or payload. Resume the
            // same read after ICE completes instead of restarting the frame.
            let frame = read_control_frame(&mut control_rx);
            tokio::pin!(frame);
            let incoming = if let Some(offer) = pending_offer.as_mut() {
                tokio::select! {
                    result = offer => {
                        pending_offer = None;
                        match result {
                            Ok((handle, _answer)) => {
                                for cand in pending_ice.drain(..) {
                                    handle.add_remote_ice_candidate(cand);
                                }
                                if let Ok(mut g) = bridge_for_ctrl_rx.write() {
                                    *g = Some(handle);
                                }
                            }
                            Err(e) => {
                                pending_ice.clear();
                                warn!("Host WebRTC offer acceptance failed (staying on iroh): {e}");
                                if let Ok(mut h) = hold_for_ctrl_rx.lock() {
                                    *h = None;
                                }
                            }
                        }
                        frame.await
                    }
                    incoming = &mut frame => incoming,
                }
            } else {
                frame.await
            };
            match incoming {
                Ok(env) => {
                    if handle_diag_envelope(
                        &env,
                        &host_diag_for_rx,
                        &diag_waiters_for_rx,
                        &ctrl_in_tx_for_diag,
                    ) {
                        continue;
                    }
                    if let Some(pb::control_envelope::Payload::HolePunchSignal(sig)) = env.payload {
                        if let Some(ref tx) = hp_sig_tx_for_rx {
                            let _ = tx.try_send(sig);
                        }
                        continue;
                    }
                    if let Some(pb::control_envelope::Payload::WebrtcSignal(sig)) = &env.payload {
                        match pb::web_rtc_signal::Kind::try_from(sig.kind) {
                            Ok(pb::web_rtc_signal::Kind::Offer) => {
                                if let Ok(mut g) = bridge_for_ctrl_rx.write() {
                                    if let Some(old) = g.take() {
                                        old.shutdown();
                                    }
                                }
                                // The browser can trickle before sending its first
                                // offer. Only a superseded offer owns stale ICE.
                                if pending_offer.is_some() {
                                    pending_ice.clear();
                                }
                                let offer_sdp = sig.sdp_or_candidate.clone();
                                let sig_tx = signal_in_tx.clone();
                                let host_tx = ctrl_out_tx.clone();
                                pending_offer = Some(Box::pin(async move {
                                    accept_browser_webrtc_offer(
                                        &offer_sdp,
                                        sig_tx,
                                        host_tx,
                                        !cfg!(test),
                                    )
                                    .await
                                }));
                            }
                            Ok(pb::web_rtc_signal::Kind::IceCandidate) => {
                                let cand = &sig.sdp_or_candidate;
                                if let Ok(g) = bridge_for_ctrl_rx.read() {
                                    if let Some(h) = g.as_ref() {
                                        h.add_remote_ice_candidate(cand.clone());
                                    } else if pending_ice.len() < 32
                                        && !cand.is_empty()
                                        && !pending_ice.contains(cand)
                                    {
                                        pending_ice.push(cand.clone());
                                    }
                                }
                            }
                            Ok(pb::web_rtc_signal::Kind::UpgradeReady) => {
                                if let Ok(mut h) = hold_for_ctrl_rx.lock() {
                                    *h = None;
                                }
                            }
                            Ok(pb::web_rtc_signal::Kind::FallbackRelay) => {
                                pending_offer = None;
                                pending_ice.clear();
                                if let Ok(mut h) = hold_for_ctrl_rx.lock() {
                                    *h = None;
                                }
                                if let Ok(mut g) = bridge_for_ctrl_rx.write() {
                                    if let Some(old) = g.take() {
                                        old.shutdown();
                                    }
                                }
                            }
                            _ => {
                                // Client side receiving Answer / UpgradeReady passes through to consumer
                                if ctrl_out_tx.send(env).await.is_err() {
                                    break;
                                }
                            }
                        }
                        continue;
                    }
                    if ctrl_out_tx.send(env).await.is_err() {
                        break;
                    }
                }
                Err(e) => {
                    debug!("control stream ended: {e}");
                    break;
                }
            }
        }
        if let Some(task) = holepunch_task {
            task.abort();
            let _ = task.await;
        }
        // Tear down WebRTC & direct QUIC upgrade handles immediately when control stream closes
        if let Ok(mut g) = direct_for_ctrl_rx.write() {
            if let Some(h) = g.take() {
                h.shutdown();
            }
        }
        if let Ok(mut g) = bridge_for_ctrl_rx.write() {
            if let Some(h) = g.take() {
                h.shutdown();
            }
        }
    });

    // Unidirectional streams acceptor (Video / Audio / Blob)
    let backend_uni = backend.clone();
    tokio::spawn(async move {
        loop {
            match backend_uni.accept_uni().await {
                Ok(mut stream) => {
                    let vid_tx = vid_out_tx.clone();
                    let aud_tx = aud_out_tx.clone();
                    let ctrl_tx_for_blob = ctrl_out_tx_blob.clone();
                    tokio::spawn(async move {
                        let mut tag = [0u8; 1];
                        if stream.read_exact(&mut tag).await.is_err() {
                            return;
                        }
                        match StreamType::try_from(tag[0]) {
                            Ok(StreamType::Video) => {
                                read_video_stream_loop(&mut stream, &vid_tx).await;
                            }
                            Ok(StreamType::Audio) => {
                                read_audio_stream_loop(&mut stream, &aud_tx).await;
                            }
                            Ok(StreamType::Blob) => {
                                read_blob_stream(&mut stream, &ctrl_tx_for_blob).await;
                            }
                            Err(e) => warn!("{e}"),
                        }
                    });
                }
                Err(e) => {
                    debug!("uni stream accept ended: {e}");
                    break;
                }
            }
        }
    });

    let session = Arc::new(PeerSession {
        switching_capture: std::sync::atomic::AtomicBool::new(false),
        initial_mode: backend.link_telemetry().mode,
        backend,
        direct_quic,
        holepunch_retry_tx: holepunch_retry_tx_slot,
        webrtc_bridge,
        control_in_tx: ctrl_in_tx,
        control_mailbox,
        video_in_tx: vid_in_tx,
        congestion_tx,
        video_stopped,
        audio_in_tx: aud_in_tx,
        video_admission,
        host_diag,
        diag_waiters,
        next_diag_probe_id: std::sync::atomic::AtomicU64::new(1),
        peer_os,
        peer_name,
    });

    (
        session,
        IncomingChannels {
            control_rx: ctrl_out_rx,
            congestion_rx,
            video_rx: vid_out_rx,
            audio_rx: aud_out_rx,
        },
    )
}

pub(crate) async fn read_blob_stream(
    stream: &mut BackendRecvStream,
    ctrl_tx: &mpsc::Sender<pb::ControlEnvelope>,
) {
    const MAX_BLOB_BYTES: u64 = 512 * 1024 * 1024;
    let mut fixed = [0u8; 14];
    if stream.read_exact(&mut fixed).await.is_err() {
        return;
    }
    let window_id = u32::from_be_bytes([fixed[0], fixed[1], fixed[2], fixed[3]]);
    let x = f32::from_be_bytes([fixed[4], fixed[5], fixed[6], fixed[7]]);
    let y = f32::from_be_bytes([fixed[8], fixed[9], fixed[10], fixed[11]]);
    let blob_id_len = u16::from_be_bytes([fixed[12], fixed[13]]) as usize;
    let mut blob_id_buf = vec![0u8; blob_id_len];
    if stream.read_exact(&mut blob_id_buf).await.is_err() {
        return;
    }
    let blob_id = String::from_utf8_lossy(&blob_id_buf).to_string();

    let mut name_len_buf = [0u8; 2];
    if stream.read_exact(&mut name_len_buf).await.is_err() {
        return;
    }
    let name_len = u16::from_be_bytes(name_len_buf) as usize;
    let mut name_buf = vec![0u8; name_len];
    if stream.read_exact(&mut name_buf).await.is_err() {
        return;
    }
    let raw_name = String::from_utf8_lossy(&name_buf).to_string();

    let mut size_buf = [0u8; 8];
    if stream.read_exact(&mut size_buf).await.is_err() {
        return;
    }
    let file_size = u64::from_be_bytes(size_buf);
    if file_size > MAX_BLOB_BYTES {
        warn!("incoming blob exceeds 512 MiB limit: {file_size}");
        return;
    }

    let safe_blob_id: String = blob_id
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '-' || *c == '_')
        .take(64)
        .collect();
    let safe_blob_id = if safe_blob_id.is_empty() {
        "blob".to_string()
    } else {
        safe_blob_id
    };
    let safe_filename = std::path::Path::new(&raw_name)
        .file_name()
        .and_then(|s| s.to_str())
        .filter(|s| !s.is_empty() && *s != "." && *s != "..")
        .unwrap_or("file.bin")
        .to_string();

    let inbox_dir = crate::identity::default_cache_dir()
        .join("openuu-inbox")
        .join(&safe_blob_id);
    if std::fs::create_dir_all(&inbox_dir).is_err() {
        return;
    }
    let part_path = inbox_dir.join(format!(".{safe_filename}.part"));
    let dest_path = inbox_dir.join(&safe_filename);
    let Ok(mut out_file) = std::fs::File::create(&part_path) else {
        return;
    };

    // Notify local UI immediately with file metadata before streaming body bytes.
    let _ = ctrl_tx
        .send(pb::ControlEnvelope {
            seq: 0,
            payload: Some(pb::control_envelope::Payload::FileDrop(pb::FileDropAction {
                window_id,
                x,
                y,
                blob_id: blob_id.clone(),
                filename: safe_filename.clone(),
                total_bytes: file_size,
                received_bytes: 0,
                state: 1, // STARTED
            })),
        })
        .await;

    let mut buf = vec![0u8; 64 * 1024];
    let mut remaining = file_size;
    let mut last_progress_emit = Instant::now();
    let mut failed = false;
    while remaining > 0 {
        if is_blob_cancelled(&blob_id) || is_blob_cancelled(&safe_blob_id) {
            stream.stop_zero();
            failed = true;
            break;
        }
        let to_read = (remaining as usize).min(buf.len());
        match stream.read_chunk(&mut buf[..to_read]).await {
            Ok(Some(n)) if n > 0 => {
                if out_file.write_all(&buf[..n]).is_err() {
                    failed = true;
                    break;
                }
                remaining -= n as u64;
                if remaining > 0 && last_progress_emit.elapsed() >= Duration::from_millis(100) {
                    last_progress_emit = Instant::now();
                    let _ = ctrl_tx
                        .send(pb::ControlEnvelope {
                            seq: 0,
                            payload: Some(pb::control_envelope::Payload::FileDrop(
                                pb::FileDropAction {
                                    window_id,
                                    x,
                                    y,
                                    blob_id: blob_id.clone(),
                                    filename: safe_filename.clone(),
                                    total_bytes: file_size,
                                    received_bytes: file_size - remaining,
                                    state: 2, // PROGRESS
                                },
                            )),
                        })
                        .await;
                }
            }
            _ => {
                failed = true;
                break;
            }
        }
    }

    let _ = out_file.flush();
    drop(out_file);

    if failed || is_blob_cancelled(&blob_id) || is_blob_cancelled(&safe_blob_id) {
        let _ = std::fs::remove_dir_all(&inbox_dir);
        let _ = ctrl_tx
            .send(pb::ControlEnvelope {
                seq: 0,
                payload: Some(pb::control_envelope::Payload::FileDrop(pb::FileDropAction {
                    window_id,
                    x,
                    y,
                    blob_id,
                    filename: safe_filename,
                    total_bytes: file_size,
                    received_bytes: file_size.saturating_sub(remaining),
                    state: 3, // FAILED / CANCELLED
                })),
            })
            .await;
        return;
    }

    if std::fs::rename(&part_path, &dest_path).is_err() {
        let _ = std::fs::remove_dir_all(&inbox_dir);
        let _ = ctrl_tx
            .send(pb::ControlEnvelope {
                seq: 0,
                payload: Some(pb::control_envelope::Payload::FileDrop(pb::FileDropAction {
                    window_id,
                    x,
                    y,
                    blob_id,
                    filename: safe_filename,
                    total_bytes: file_size,
                    received_bytes: file_size,
                    state: 3, // FAILED
                })),
            })
            .await;
        return;
    }

    let saved_path = dest_path.to_string_lossy().to_string();
    let env = pb::ControlEnvelope {
        seq: 0,
        payload: Some(pb::control_envelope::Payload::FileDrop(pb::FileDropAction {
            window_id,
            x,
            y,
            blob_id,
            filename: saved_path,
            total_bytes: file_size,
            received_bytes: file_size,
            state: 0, // COMPLETED
        })),
    };
    let _ = ctrl_tx.send(env).await;
}

pub(crate) async fn read_control_frame(stream: &mut BackendRecvStream) -> Result<pb::ControlEnvelope> {
    let mut len_buf = [0u8; 4];
    stream.read_exact(&mut len_buf).await?;
    let len = u32::from_be_bytes(len_buf) as usize;
    if len > MAX_CONTROL_FRAME_LEN {
        return Err(OpenUUError::Protocol(format!(
            "incoming control frame exceeds limit: {len}"
        )));
    }
    let mut payload = vec![0u8; len];
    stream.read_exact(&mut payload).await?;
    decode_control_payload(&payload)
}

pub(crate) async fn read_video_stream_loop(stream: &mut BackendRecvStream, tx: &mpsc::Sender<VideoFrame>) {
    let mut header = [0u8; VIDEO_HEADER_LEN];
    loop {
        if stream.read_exact(&mut header).await.is_err() {
            break;
        }
        let Ok((codec, flags, window_id, timestamp_us, width, height, payload_len)) =
            VideoFrame::decode_header(&header)
        else {
            warn!("corrupt video frame header");
            break;
        };
        let mut payload = vec![0u8; payload_len];
        if stream.read_exact(&mut payload).await.is_err() {
            break;
        }
        let frame = VideoFrame {
            codec,
            flags,
            window_id,
            timestamp_us,
            width,
            height,
            payload: Bytes::from(payload),
        };
        if tx.send(frame).await.is_err() {
            break;
        }
    }
}

pub(crate) async fn read_audio_stream_loop(stream: &mut BackendRecvStream, tx: &mpsc::Sender<AudioFrame>) {
    let mut header = [0u8; AUDIO_HEADER_LEN];
    loop {
        if stream.read_exact(&mut header).await.is_err() {
            break;
        }
        let Ok((codec, flags, channels, sample_rate, timestamp_us, payload_len)) =
            AudioFrame::decode_header(&header)
        else {
            warn!("corrupt audio frame header");
            break;
        };
        let mut payload = vec![0u8; payload_len];
        if stream.read_exact(&mut payload).await.is_err() {
            break;
        }
        let frame = AudioFrame {
            codec,
            flags,
            channels,
            sample_rate,
            timestamp_us,
            payload: Bytes::from(payload),
        };
        if tx.send(frame).await.is_err() {
            break;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::identity::TrustedPeer;
    use crate::protocol::{AudioCodec, VideoCodec, VIDEO_FLAG_KEYFRAME};
    use crate::wan::{bind_iroh_endpoint, OpenUUTicket};

    #[test]
    fn bandwidth_probe_keeps_sub_millisecond_measurements() {
        assert_eq!(burst_mbps(50_000, Duration::from_micros(500)), 800.0);
        assert_eq!(burst_mbps(50_000, Duration::from_millis(80)), 5.0);
        assert_eq!(burst_mbps(0, Duration::from_millis(10)), 0.0);
        assert_eq!(burst_mbps(50_000, Duration::ZERO), 0.0);
    }

    #[tokio::test]
    async fn hover_coalescing_respects_window_modifier_and_button_boundaries() {
        let queue = ControlMailbox::default();
        for (seq, window_id, modifiers, kind) in [
            (1, 1, 0, 0), (2, 1, 0, 0), (3, 1, 1, 0), (4, 2, 1, 0),
            (5, 2, 1, 1), (6, 2, 1, 3), (7, 2, 1, 3), (8, 2, 1, 2),
            (9, 2, 1, 0), (10, 2, 1, 0),
        ] {
            assert!(queue.push(pb::ControlEnvelope {
                seq,
                payload: Some(pb::control_envelope::Payload::MouseEvent(pb::MouseEvent {
                    window_id, modifiers, r#type: kind, x: seq as f32, ..Default::default()
                })),
            }));
        }
        assert_eq!(queue.queue.lock().unwrap().len(), 8);
        for seq in [2, 3, 4, 5, 6, 7, 8, 10] {
            assert_eq!(queue.next().await.seq, seq);
        }
    }

    #[tokio::test]
    async fn scroll_coalescing_merges_continuous_mid_phase_and_preserves_phase_barriers() {
        let queue = ControlMailbox::default();
        let make = |seq: u64, window_id: u32, modifiers: u32, cont: bool, sp: u32, mp: u32, x: f32, y: f32, dx: f32, dy: f32| {
            pb::ControlEnvelope {
                seq,
                payload: Some(pb::control_envelope::Payload::ScrollEvent(pb::ScrollEvent {
                    window_id,
                    x,
                    y,
                    delta_x: dx,
                    delta_y: dy,
                    is_continuous: cont,
                    modifiers,
                    scroll_phase: sp,
                    momentum_phase: mp,
                })),
            }
        };

        // 1: BEGAN barrier
        assert!(queue.push(make(1, 10, 0, true, 1, 0, 10.0, 20.0, 0.0, 0.0)));
        // 2+3: continuous CHANGED same window/mods -> merged into seq 2
        assert!(queue.push(make(2, 10, 0, true, 2, 0, 11.0, 21.0, 1.5, -4.0)));
        assert!(queue.push(make(3, 10, 0, true, 2, 0, 12.0, 22.0, 2.5, -6.0)));
        // 4: different modifiers -> NOT merged
        assert!(queue.push(make(4, 10, 1, true, 2, 0, 12.0, 22.0, 0.0, -3.0)));
        // 5: different window -> NOT merged
        assert!(queue.push(make(5, 11, 1, true, 2, 0, 12.0, 22.0, 0.0, -2.0)));
        // 6: ENDED barrier
        assert!(queue.push(make(6, 11, 1, true, 4, 0, 12.0, 22.0, 0.0, 0.0)));
        // 7: momentum BEGIN barrier
        assert!(queue.push(make(7, 11, 1, true, 0, 1, 12.0, 22.0, 0.0, -1.0)));
        // 8+9: momentum CONTINUE same window/mods -> merged into seq 8
        assert!(queue.push(make(8, 11, 1, true, 0, 2, 13.0, 23.0, -1.0, -5.0)));
        assert!(queue.push(make(9, 11, 1, true, 0, 2, 14.0, 24.0, -2.0, -7.0)));
        // 10: momentum END barrier
        assert!(queue.push(make(10, 11, 1, true, 0, 3, 14.0, 24.0, 0.0, 0.0)));
        // 11+12: discrete wheel -> NOT merged
        assert!(queue.push(make(11, 11, 1, false, 2, 0, 14.0, 24.0, 0.0, -1.0)));
        assert!(queue.push(make(12, 11, 1, false, 2, 0, 14.0, 24.0, 0.0, -1.0)));
        // 13+14: unphased continuous (0, 0) -> NOT merged
        assert!(queue.push(make(13, 11, 1, true, 0, 0, 14.0, 24.0, 0.0, -1.0)));
        assert!(queue.push(make(14, 11, 1, true, 0, 0, 14.0, 24.0, 0.0, -1.0)));

        assert_eq!(queue.queue.lock().unwrap().len(), 12);
        let mut drained = Vec::new();
        for _ in 0..12 {
            drained.push(queue.next().await);
        }
        assert_eq!(
            drained.iter().map(|e| e.seq).collect::<Vec<_>>(),
            vec![1, 2, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14]
        );
        let Some(pb::control_envelope::Payload::ScrollEvent(changed)) = drained[1].payload.as_ref() else {
            panic!("expected ScrollEvent");
        };
        assert_eq!((changed.x, changed.y, changed.delta_x, changed.delta_y), (12.0, 22.0, 4.0, -10.0));
        let Some(pb::control_envelope::Payload::ScrollEvent(momentum)) = drained[6].payload.as_ref() else {
            panic!("expected ScrollEvent");
        };
        assert_eq!((momentum.x, momentum.y, momentum.delta_x, momentum.delta_y), (14.0, 24.0, -3.0, -12.0));
    }

    fn video(id: u32, key: bool, pts: u64) -> VideoFrame {
        VideoFrame {
            codec: VideoCodec::H264,
            flags: if key { VIDEO_FLAG_KEYFRAME } else { 0 },
            window_id: id,
            timestamp_us: pts,
            width: 640,
            height: 480,
            payload: Bytes::from_static(&[1]),
        }
    }

    #[tokio::test]
    async fn stopping_capture_cancels_only_the_old_generation() {
        let mut state = VideoAdmission::default();
        let (tx, mut rx) = mpsc::channel(1);
        for i in 0..50 {
            assert_eq!(state.submit(&tx, &video(7, true, i)), 0);
            let mut active = rx.recv().await.unwrap();
            let sibling = state.queue_frame(&video(8, true, i));
            assert_eq!(state.submit(&tx, &video(7, false, i)), 0);
            assert_eq!(state.submit(&tx, &video(7, true, i + 1)), 0);
            state.stop(7);
            assert!(active.lifetime.changed().await.is_err());
            assert!(rx.recv().await.unwrap().lifetime.has_changed().is_err());
            assert!(state.pending.is_empty());
            assert!(sibling.lifetime.has_changed().is_ok());
            let next = state.queue_frame(&video(7, true, i + 2));
            assert!(!next.lifetime.same_channel(&active.lifetime));
            state.stop(0);
            assert!(next.lifetime.has_changed().is_err());
            assert!(sibling.lifetime.has_changed().is_err());
        }
    }

    #[test]
    fn video_admission_keeps_latest_idr_for_each_window() {
        let (tx, mut rx) = mpsc::channel(1);
        let mut state = VideoAdmission::default();
        tx.try_send(VideoAdmission::default().queue_frame(&video(0, true, 0))).unwrap();
        assert_eq!(state.submit(&tx, &video(1, true, 1)), 0);
        assert_eq!(state.submit(&tx, &video(2, true, 2)), 0);
        assert_eq!(state.submit(&tx, &video(1, true, 3)), 0);
        let mut batch = vec![rx.try_recv().unwrap()];
        state.collect_batch(&mut rx, &mut batch);
        assert_eq!(batch.len(), 3);
        assert!(batch.iter().any(|q| q.bytes == video(1, true, 3).encode_frame()));
        assert!(batch.iter().any(|q| q.bytes == video(2, true, 2).encode_frame()));
        assert_eq!(state.submit(&tx, &video(2, false, 4)), 0);
    }

    #[test]
    fn video_admission_requires_new_idr_after_gap_during_handoff() {
        let (tx, mut rx) = mpsc::channel(1);
        let mut state = VideoAdmission::default();
        tx.try_send(VideoAdmission::default().queue_frame(&video(0, true, 0))).unwrap();
        assert_eq!(state.submit(&tx, &video(1, true, 1)), 0);
        let mut batch = vec![rx.try_recv().unwrap()];
        assert_eq!(state.submit(&tx, &video(1, false, 2)), 1);
        state.collect_batch(&mut rx, &mut batch);
        assert_eq!(state.submit(&tx, &video(1, false, 3)), 1);
        assert!(state.should_hint(1));
        assert!(!state.should_hint(1));
        assert!(state.should_hint(2));
        assert_eq!(state.submit(&tx, &video(1, true, 4)), 0);
        assert_eq!(rx.try_recv().unwrap().bytes, video(1, true, 4).encode_frame());
        assert_eq!(state.submit(&tx, &video(1, false, 5)), 0);
    }

    #[test]
    fn video_admission_reports_overflow_and_closed_channel() {
        let (tx, rx) = mpsc::channel(1);
        tx.try_send(VideoAdmission::default().queue_frame(&video(0, true, 0))).unwrap();
        let mut state = VideoAdmission::default();
        for id in 1..=VideoAdmission::MAX_PENDING_WINDOWS {
            assert_eq!(state.submit(&tx, &video(id as u32, true, 1)), 0);
        }
        assert_eq!(state.submit(&tx, &video(99, true, 2)), 1);
        drop(rx);
        assert_eq!(state.submit(&tx, &video(1, true, 3)), 1);
    }

    #[tokio::test]
    async fn loopback_quic_handshake_control_and_video() {
        let host_id = DeviceIdentity::ephemeral("Host-Mac").unwrap();
        let client_id = DeviceIdentity::ephemeral("Client-Mac").unwrap();
        let pin = "123456";

        let endpoint = bind_host_endpoint(&host_id, "127.0.0.1:0".parse().unwrap()).unwrap();
        let addr = endpoint.local_addr().unwrap();

        let host_task = tokio::spawn(async move {
            accept_client_session(&endpoint, &host_id, Some(pin))
                .await
                .unwrap()
        });

        let (client_session, mut client_ch, ack) =
            connect_to_host(&client_id, addr, pin).await.unwrap();
        assert!(ack.accepted);
        assert_eq!(ack.device_name, "Host-Mac");

        let (host_session, mut host_ch, hello) = host_task.await.unwrap();
        assert_eq!(hello.device_name, "Client-Mac");

        // The FFI producer must only enqueue local feedback. No control packet
        // on the wire, no reentrant callback, and no hint survives stop/reopen.
        host_session.video_admission.lock().unwrap().broken.insert(7);
        for _ in 0..2 {
            assert_eq!(host_session.submit_video_frame_realtime(&video(7, false, 1)), 1);
        }
        let (id, token) = host_ch.congestion_rx.try_recv().unwrap();
        assert_eq!(id, 7);
        assert!(host_ch.congestion_rx.try_recv().is_err());
        host_session.stop_video_window(7);
        assert!(token.has_changed().is_err());

        let text_env = pb::ControlEnvelope {
            seq: 2,
            payload: Some(pb::control_envelope::Payload::TextCommit(
                pb::TextCommitEvent {
                    window_id: 99,
                    text: "局域网微信同步测试".to_string(),
                },
            )),
        };
        client_session.send_control(&text_env).await.unwrap();
        let received_env = host_ch.control_rx.recv().await.unwrap();
        assert_eq!(received_env, text_env);

        client_session.refresh_video_after_network_change().unwrap();
        let refresh = tokio::time::timeout(Duration::from_secs(2), host_ch.control_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(refresh, keyframe_request(0));

        let sample_frame = VideoFrame {
            codec: VideoCodec::Hevc,
            flags: VIDEO_FLAG_KEYFRAME,
            window_id: 99,
            timestamp_us: 1_000_000,
            width: 1440,
            height: 900,
            payload: Bytes::from_static(&[0x00, 0x00, 0x00, 0x01, 0x26, 0x01, 0xAF]),
        };
        host_session.send_video_frame(&sample_frame).await.unwrap();
        let received_frame = client_ch.video_rx.recv().await.unwrap();
        assert_eq!(received_frame, sample_frame);

        // No yield on this current-thread runtime: reproduce the encoder getting
        // ahead of the writer. Recovery must still deliver the latest image.
        for pts in 1..=3 {
            assert_eq!(host_session.submit_video_frame_realtime(&video(7, pts == 1, pts)), 0);
        }
        assert!(host_session.video_encode_budget(7).0);
        let latest = video(7, true, 4);
        assert_eq!(host_session.submit_video_frame_realtime(&latest), 0);
        let received = tokio::time::timeout(Duration::from_secs(2), client_ch.video_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(received, latest);
        assert!(!host_session.video_encode_budget(7).0);

        let sample_audio = AudioFrame {
            codec: AudioCodec::AacLc,
            flags: 0,
            channels: 2,
            sample_rate: 48_000,
            timestamp_us: 1_021_333,
            payload: Bytes::from_static(&[0x21, 0x10, 0x04, 0x60]),
        };
        host_session.send_audio_frame(&sample_audio).await.unwrap();
        let received_audio = client_ch.audio_rx.recv().await.unwrap();
        assert_eq!(received_audio, sample_audio);

        client_session.close();
        host_session.close();
    }

    #[tokio::test]
    async fn outbound_trust_does_not_allow_passwordless_inbound() {
        let mut host = DeviceIdentity::ephemeral("Host").unwrap();
        let client = DeviceIdentity::ephemeral("Client").unwrap();
        let mut peer = TrustedPeer {
            device_id: client.device_id.clone(),
            device_name: client.device_name.clone(),
            cert_fingerprint: client.cert_fingerprint.clone(),
            endpoint_id: client.endpoint_id_str(),
            device_code: client.device_code.clone(),
            last_relay_url: String::new(),
            last_ticket: String::new(),
            last_connected_ms: 1,
            last_tailscale_ip: String::new(),
            last_lan_ip: String::new(),
            inbound_endpoint_id: String::new(),
        };
        host.trust_peer(peer.clone()).unwrap();

        let endpoint = bind_host_endpoint(&host, "127.0.0.1:0".parse().unwrap()).unwrap();
        let addr = endpoint.local_addr().unwrap();
        let host_task = tokio::spawn({
            let (endpoint, host) = (endpoint.clone(), host.clone());
            async move { accept_client_session(&endpoint, &host, Some("584217")).await }
        });
        let result = connect_to_host(&client, addr, "").await;
        assert!(matches!(result, Err(OpenUUError::PairingRejected(ref reason))
            if reason == crate::wan::UNIFIED_AUTH_OR_CODE_ERR));
        assert!(matches!(host_task.await.unwrap(), Err(OpenUUError::PairingRejected(_))));

        peer.inbound_endpoint_id = client.endpoint_id_str();
        host.trust_peer(peer.clone()).unwrap();
        let other = DeviceIdentity::ephemeral("Other").unwrap();
        peer.inbound_endpoint_id.clear();
        peer.endpoint_id = other.endpoint_id_str();
        peer.cert_fingerprint = other.cert_fingerprint.clone();
        host.trust_peer(peer).unwrap();
        assert!(!host.is_trusted_authenticated(&client.device_id, &other.endpoint_id_str()));
        assert!(host.is_trusted_authenticated(&client.device_id, &client.endpoint_id_str()));
    }

    #[tokio::test]
    async fn loopback_iroh_p2p_and_passwordless_trusted_reconnect() {
        let mut host_id = DeviceIdentity::ephemeral("HK-Remote-Host").unwrap();
        let client_id = DeviceIdentity::ephemeral("Mainland-Client").unwrap();
        let pin = "AB89XY23";

        // Pre-trust client's Ed25519 EndpointId on Host so empty PIN reconnect succeeds!
        host_id
            .trust_peer(TrustedPeer {
                device_id: client_id.device_id.clone(),
                device_name: client_id.device_name.clone(),
                cert_fingerprint: String::new(),
                endpoint_id: client_id.endpoint_id_str(),
                device_code: client_id.device_code.clone(),
                last_relay_url: String::new(),
                last_ticket: String::new(),
                last_connected_ms: 1,
                last_tailscale_ip: String::new(),
                last_lan_ip: String::new(),
                inbound_endpoint_id: client_id.endpoint_id_str(),
            })
            .unwrap();

        let host_ep = bind_iroh_endpoint(&host_id, true).await.unwrap();
        let client_ep = bind_iroh_endpoint(&client_id, true).await.unwrap();

        let ticket = OpenUUTicket::from_endpoint(&host_ep, &host_id, 0);
        let encoded_ticket = ticket.encode().unwrap();
        let decoded_ticket = OpenUUTicket::decode(&encoded_ticket).unwrap();
        let target_addr = decoded_ticket.to_endpoint_addr(&[]).unwrap();

        let limiter = PinRateLimiter::default();
        let host_ep_clone = host_ep.clone();
        let host_task = tokio::spawn(async move {
            accept_iroh_session(&host_ep_clone, &host_id, Some(pin), &limiter)
                .await
                .unwrap()
        });

        // Connect with EMPTY PIN because Client's Ed25519 EndpointId is already trusted!
        let (client_sess, mut client_ch, ack, verified_host_pk) =
            connect_via_iroh(&client_ep, &client_id, target_addr, "")
                .await
                .unwrap();
        assert!(ack.accepted);
        assert_eq!(verified_host_pk, host_ep.id().to_string());

        let (host_sess, _host_ch, hello, verified_client_pk) = host_task.await.unwrap();
        assert_eq!(hello.device_name, "Mainland-Client");
        assert_eq!(verified_client_pk.as_deref(), Some(client_ep.id().to_string().as_str()));

        for session in [&host_sess, &client_sess] {
            let conn = session.iroh_connection().unwrap();
            let paths = conn.paths();
            let selected = paths.iter().find(|p| p.is_selected()).unwrap();
            let controller = conn.congestion_state(selected.id()).unwrap();
            assert!(controller.into_any().is::<noq_proto::congestion::Bbr3>());
        }

        // Verify HEVC video frame streaming over Iroh QUIC stream
        let frame = VideoFrame {
            codec: VideoCodec::Hevc,
            flags: VIDEO_FLAG_KEYFRAME,
            window_id: 7,
            timestamp_us: 88_000,
            width: 1280,
            height: 800,
            payload: Bytes::from_static(&[0x00, 0x00, 0x00, 0x01, 0x40, 0x01]),
        };
        host_sess.send_video_frame(&frame).await.unwrap();
        let recv = client_ch.video_rx.recv().await.unwrap();
        assert_eq!(recv, frame);

        assert!(client_sess.request_holepunch_retry());
        host_sess.close();
        let remaining_control = tokio::time::timeout(
            Duration::from_secs(2),
            client_ch.control_rx.recv(),
        )
        .await
        .expect("the retry worker must release control_rx after the peer closes");
        assert!(remaining_control.is_none());
        host_ep.close().await;
        client_ep.close().await;
    }

    #[tokio::test]
    async fn two_phase_race_loser_drop_never_triggers_host_session() {
        use std::sync::atomic::{AtomicUsize, Ordering};

        for direct_wins in [true, false] {
            let host_id = DeviceIdentity::ephemeral("DualPath-Host").unwrap();
            let client_id = DeviceIdentity::ephemeral("DualPath-Client").unwrap();
            let pin = "742913";

            let quinn_ep = bind_host_endpoint(&host_id, "127.0.0.1:0".parse().unwrap()).unwrap();
            let quinn_addr = quinn_ep.local_addr().unwrap();
            let iroh_host_ep = bind_iroh_endpoint(&host_id, true).await.unwrap();
            let iroh_client_ep = bind_iroh_endpoint(&client_id, true).await.unwrap();
            let iroh_target = OpenUUTicket::from_endpoint(&iroh_host_ep, &host_id, 0)
                .to_endpoint_addr(&[])
                .unwrap();

            let completed_sessions = Arc::new(AtomicUsize::new(0));
            let pre_handshake_closed = Arc::new(AtomicUsize::new(0));
            let limiter = PinRateLimiter::default();

            let (host_sess_tx, mut host_sess_rx) = mpsc::channel(4);

            // Spawn Host LAN Quinn concurrent acceptor
            let q_ep = quinn_ep.clone();
            let q_id = host_id.clone();
            let q_lim = limiter.clone();
            let q_done = Arc::clone(&completed_sessions);
            let q_pre = Arc::clone(&pre_handshake_closed);
            let q_tx = host_sess_tx.clone();
            let q_task = tokio::spawn(async move {
                if let Some(inc) = q_ep.accept().await {
                    match accept_quinn_incoming_handshake(inc, &q_id, Some(pin), &q_lim).await {
                        Ok((sess, ch, _hello, _pk)) => {
                            q_done.fetch_add(1, Ordering::SeqCst);
                            let _ = q_tx.send((sess, ch)).await;
                        }
                        Err(OpenUUError::PreHandshakeClosed(_)) => {
                            q_pre.fetch_add(1, Ordering::SeqCst);
                        }
                        Err(e) => panic!("unexpected quinn accept error: {e}"),
                    }
                }
            });

            // Spawn Host WAN Iroh concurrent acceptor
            let i_ep = iroh_host_ep.clone();
            let i_id = host_id.clone();
            let i_lim = limiter.clone();
            let i_done = Arc::clone(&completed_sessions);
            let i_pre = Arc::clone(&pre_handshake_closed);
            let i_tx = host_sess_tx.clone();
            let i_task = tokio::spawn(async move {
                if let Some(inc) = i_ep.accept().await {
                    match accept_iroh_incoming_handshake(inc, &i_id, Some(pin), &i_lim).await {
                        Ok((sess, ch, _hello, _pk)) => {
                            i_done.fetch_add(1, Ordering::SeqCst);
                            let _ = i_tx.send((sess, ch)).await;
                        }
                        Err(OpenUUError::PreHandshakeClosed(_)) => {
                            i_pre.fetch_add(1, Ordering::SeqCst);
                        }
                        Err(e) => panic!("unexpected iroh accept error: {e}"),
                    }
                }
            });

            // Force worst-case simultaneous arrival: BOTH Phase 1 transports connect completely
            // BEFORE either one starts Phase 2 (`Hello`).
            let (direct_pending, iroh_pending) = tokio::join!(
                dial_host_pinned(quinn_addr, None),
                dial_iroh_with_progress(&iroh_client_ep, iroh_target, |_| {}),
            );
            let direct_pending = direct_pending.expect("direct Phase 1 dial must succeed");
            let iroh_pending = iroh_pending.expect("iroh Phase 1 dial must succeed");

            // Drop the loser first (mirroring `race_set.shutdown().await`), then handshake winner.
            let winner = if direct_wins {
                drop(iroh_pending);
                direct_pending
            } else {
                drop(direct_pending);
                iroh_pending
            };

            let (client_sess, _client_ch, ack, _fp, _pk) =
                winner.handshake(&client_id, pin).await.unwrap();
            assert!(ack.accepted);

            let (host_sess, mut host_ch) =
                tokio::time::timeout(Duration::from_secs(3), host_sess_rx.recv())
                    .await
                    .expect("host must accept winning session")
                    .unwrap();

            tokio::time::timeout(Duration::from_secs(3), q_task)
                .await
                .unwrap()
                .unwrap();
            tokio::time::timeout(Duration::from_secs(3), i_task)
                .await
                .unwrap()
                .unwrap();

            assert_eq!(
                completed_sessions.load(Ordering::SeqCst),
                1,
                "exactly one session must complete Hello when direct_wins={direct_wins}"
            );
            assert_eq!(
                pre_handshake_closed.load(Ordering::SeqCst),
                1,
                "dropped race loser must resolve cleanly as PreHandshakeClosed when direct_wins={direct_wins}"
            );

            // Prove winning session remains healthy and passes control frames
            let ping = pb::ControlEnvelope {
                seq: 7,
                payload: Some(pb::control_envelope::Payload::TextCommit(
                    pb::TextCommitEvent {
                        window_id: 1,
                        text: format!("winner-direct-{direct_wins}"),
                    },
                )),
            };
            client_sess.send_control(&ping).await.unwrap();
            let got = tokio::time::timeout(Duration::from_secs(2), host_ch.control_rx.recv())
                .await
                .unwrap()
                .unwrap();
            assert_eq!(got, ping);

            client_sess.close();
            host_sess.close();
            quinn_ep.close(0u32.into(), b"test done");
            iroh_host_ep.close().await;
            iroh_client_ep.close().await;
        }
    }

    #[cfg(feature = "webrtc")]
    #[tokio::test]
    async fn peer_session_transparent_webrtc_upgrade_and_fallback() {
        use crate::webrtc_p2p::{
            chunk_dc_message, ChunkReassembler, DC_KIND_CONTROL, DC_KIND_VIDEO, DC_LABEL_CONTROL,
            DC_LABEL_MEDIA,
        };
        use str0m::net::{Protocol, Receive};
        use str0m::{Candidate, Event, Input, Output, RtcConfig};

        let host_id = DeviceIdentity::ephemeral("WebHost-Mac").unwrap();
        let client_id = DeviceIdentity::ephemeral("WebBrowser-Client").unwrap();
        let pin = "888666";

        let host_ep = bind_iroh_endpoint(&host_id, true).await.unwrap();
        let client_ep = bind_iroh_endpoint(&client_id, true).await.unwrap();
        let target_addr = OpenUUTicket::from_endpoint(&host_ep, &host_id, 0)
            .to_endpoint_addr(&[])
            .unwrap();

        let limiter = PinRateLimiter::default();
        let host_ep_clone = host_ep.clone();
        let host_task = tokio::spawn(async move {
            accept_iroh_session(&host_ep_clone, &host_id, Some(pin), &limiter)
                .await
                .unwrap()
        });

        // The browser identifies as "web" in Hello. This starts the single
        // bounded ICE grace period before signaling arrives.
        let conn = client_ep.connect(target_addr, ALPN_OPENUU).await.unwrap();
        let (tx, rx) = conn.open_bi().await.unwrap();
        let (client_sess, mut client_ch, ack, _) = complete_client_handshake(
            SessionBackend::Iroh(conn),
            BackendSendStream::Iroh(tx),
            BackendRecvStream::Iroh(rx),
            &client_id,
            pin,
            false,
            "web",
        )
        .await
        .unwrap();
        let connected_at = Instant::now();
        assert!(ack.accepted);
        let (host_sess, mut host_ch, _hello, _) = host_task.await.unwrap();

        let p2p_frame = VideoFrame {
            codec: VideoCodec::H264,
            flags: VIDEO_FLAG_KEYFRAME,
            window_id: 501,
            timestamp_us: 123_456,
            width: 1280,
            height: 720,
            payload: Bytes::from(vec![0x55u8; 32 * 1024]),
        };

        // Queue during the initial hold, before SDP creation / candidate gathering
        // can consume the 600ms grace on a busy runner. Do not extend the hold.
        host_sess.send_video_frame(&p2p_frame).await.unwrap();
        eprintln!("first frame queued: {:?}", connected_at.elapsed());

        // Browser creates str0m WebRTC offer with "openuu-ctrl" + "openuu-media"
        let browser_sock = tokio::net::UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let browser_addr = browser_sock.local_addr().unwrap();
        let mut browser_rtc = RtcConfig::new()
            .set_crypto_provider(Arc::new(str0m::crypto::from_feature_flags()))
            .build(Instant::now());
        browser_rtc.add_local_candidate(Candidate::host(browser_addr, Protocol::Udp).unwrap());
        let mut api = browser_rtc.sdp_api();
        let c_ctrl = api.add_channel(DC_LABEL_CONTROL.to_string());
        let c_media = api.add_channel(DC_LABEL_MEDIA.to_string());
        let (offer, pending) = api.apply().unwrap();

        // Browser onicecandidate may run before the offer is sent. Leave
        // that address out of SDP and prove the host starts checks to it.
        let offer_sdp = offer.to_sdp_string();
        let early = offer_sdp
            .lines()
            .find_map(|line| line.strip_prefix("a=candidate:"))
            .unwrap();
        client_sess
            .send_control(&pb::ControlEnvelope {
                seq: 9,
                payload: Some(pb::control_envelope::Payload::WebrtcSignal(
                    pb::WebRtcSignal {
                        kind: pb::web_rtc_signal::Kind::IceCandidate as i32,
                        sdp_or_candidate: format!("candidate:{early}"),
                        mid: String::new(),
                        mline_index: 0,
                    },
                )),
            })
            .await
            .unwrap();
        let partial_sdp = offer_sdp
            .lines()
            .filter(|l| !l.starts_with("a=candidate:") && *l != "a=end-of-candidates")
            .map(|l| format!("{l}\r\n"))
            .collect();

        // Send WebRtcSignal::Offer over the iroh control stream
        client_sess
            .send_control(&pb::ControlEnvelope {
                seq: 10,
                payload: Some(pb::control_envelope::Payload::WebrtcSignal(
                    pb::WebRtcSignal {
                        kind: pb::web_rtc_signal::Kind::Offer as i32,
                        sdp_or_candidate: partial_sdp,
                        mid: String::new(),
                        mline_index: 0,
                    },
                )),
            })
            .await
            .unwrap();

        // Receive Host's WebRtcSignal::Answer over iroh control stream
        let ans_env = tokio::time::timeout(Duration::from_secs(4), client_ch.control_rx.recv())
            .await
            .unwrap()
            .unwrap();
        let answer_sdp = match ans_env.payload {
            Some(pb::control_envelope::Payload::WebrtcSignal(sig)) => {
                assert_eq!(sig.kind, pb::web_rtc_signal::Kind::Answer as i32);
                sig.sdp_or_candidate
            }
            other => panic!("expected WebRtcSignal::Answer, got {other:?}"),
        };
        tokio::time::timeout(Duration::from_secs(2), browser_sock.peek_from(&mut [0; 64]))
            .await
            .expect("host must check an ICE candidate received before the offer")
            .unwrap();
        let answer = str0m::change::SdpAnswer::from_sdp_string(&answer_sdp).unwrap();
        browser_rtc.sdp_api().accept_answer(pending, answer).unwrap();

        // Pump browser WebRTC until P2P opens, then prove Host video goes over WebRTC (NOT iroh!)
        let mut media_reasm = ChunkReassembler::default();
        let mut got_p2p_video = None;
        let mut sent_p2p_frame = false;
        let mut sent_p2p_ctrl = false;
        let mut ctrl_open = false;
        let mut media_open = false;
        let mut buf = vec![0u8; 2048];

        // The first frame was queued before signaling. The bounded grace must
        // request a fresh IDR even when the browser has not pumped ICE yet.
        eprintln!("ICE answer accepted: {:?}", connected_at.elapsed());
        let request = tokio::time::timeout(Duration::from_millis(1200), host_ch.control_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert!(matches!(
            request.payload,
            Some(pb::control_envelope::Payload::RequestKeyframe(
                pb::RequestKeyframe { window_id: 501 }
            ))
        ));
        eprintln!("recovery request received: {:?}", connected_at.elapsed());
        let mut delta = p2p_frame.clone();
        delta.flags = 0;
        host_sess.send_video_frame(&delta).await.unwrap();
        assert!(
            tokio::time::timeout(Duration::from_millis(80), client_ch.video_rx.recv())
                .await
                .is_err()
        );
        host_sess.send_video_frame(&p2p_frame).await.unwrap();
        let recovered = tokio::time::timeout(Duration::from_secs(1), client_ch.video_rx.recv())
            .await
            .unwrap()
            .unwrap();
        eprintln!(
            "WebRTC pending, first fallback IDR (includes 80ms P-frame check): {:?}",
            connected_at.elapsed()
        );
        assert_eq!(recovered, p2p_frame);

        let deadline = Instant::now() + Duration::from_secs(6);
        while Instant::now() < deadline && got_p2p_video.is_none() {
            let timeout = loop {
                match browser_rtc.poll_output().unwrap() {
                    Output::Timeout(t) => break t,
                    Output::Transmit(tx) => {
                        let _ = browser_sock.send_to(&tx.contents, tx.destination).await;
                    }
                    Output::Event(Event::ChannelOpen(cid, _)) => {
                        if cid == c_ctrl {
                            ctrl_open = true;
                        }
                        if cid == c_media {
                            media_open = true;
                        }
                    }
                    Output::Event(Event::ChannelData(cd)) => {
                        if cd.id == c_media {
                            if let Some((DC_KIND_VIDEO, full)) = media_reasm.push(&cd.data) {
                                got_p2p_video = Some(full);
                            }
                        }
                    }
                    _ => {}
                }
            };

            if ctrl_open && !sent_p2p_ctrl {
                sent_p2p_ctrl = true;
                let tc = pb::ControlEnvelope {
                    seq: 20,
                    payload: Some(pb::control_envelope::Payload::TextCommit(
                        pb::TextCommitEvent {
                            window_id: 501,
                            text: "升级成功".to_string(),
                        },
                    )),
                };
                let framed = encode_control(&tc).unwrap();
                let chunks = chunk_dc_message(DC_KIND_CONTROL, 1, &framed[4..]);
                let mut ch = browser_rtc.channel(c_ctrl).unwrap();
                for c in chunks {
                    assert!(ch.write(true, &c).unwrap());
                }
                continue;
            }

            if media_open && host_sess.is_webrtc_p2p_active() && !sent_p2p_frame {
                sent_p2p_frame = true;
                host_sess.send_video_frame(&p2p_frame).await.unwrap();
            }

            let wait = timeout
                .saturating_duration_since(Instant::now())
                .max(Duration::from_millis(1))
                .min(Duration::from_millis(20));
            match tokio::time::timeout(wait, browser_sock.recv_from(&mut buf)).await {
                Ok(Ok((n, source))) => {
                    if let Ok(r) = Receive::new(Protocol::Udp, source, browser_addr, &buf[..n]) {
                        let inp = Input::Receive(Instant::now(), r);
                        if browser_rtc.accepts(&inp) {
                            browser_rtc.handle_input(inp).unwrap();
                        }
                    }
                }
                _ => {
                    browser_rtc
                        .handle_input(Input::Timeout(Instant::now()))
                        .unwrap();
                }
            }
        }

        // Verify Host received TextCommit over WebRTC control channel
        let host_got = tokio::time::timeout(Duration::from_secs(2), host_ch.control_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            host_got.payload,
            Some(pb::control_envelope::Payload::TextCommit(
                pb::TextCommitEvent {
                    window_id: 501,
                    text: "升级成功".to_string(),
                }
            ))
        );

        // Verify Browser received video over WebRTC P2P, and ZERO frames leaked onto iroh QUIC video_rx!
        let (link, _, ipv6, ..) = host_sess.detailed_transport_metrics();
        assert!(link.remote_addr.starts_with("webrtc://127.0.0.1:"));
        assert!(!ipv6, "the webrtc:// prefix is not part of the IP");
        assert_eq!(got_p2p_video.unwrap(), p2p_frame.encode_frame().as_ref());
        assert!(
            client_ch.video_rx.try_recv().is_err(),
            "video frame must travel over WebRTC P2P, not iroh fallback"
        );

        // Now send FallbackRelay -> Host tears down WebRTC and immediately resumes video on iroh!
        client_sess
            .send_control(&pb::ControlEnvelope {
                seq: 21,
                payload: Some(pb::control_envelope::Payload::WebrtcSignal(
                    pb::WebRtcSignal {
                        kind: pb::web_rtc_signal::Kind::FallbackRelay as i32,
                        sdp_or_candidate: String::new(),
                        mid: String::new(),
                        mline_index: 0,
                    },
                )),
            })
            .await
            .unwrap();
        tokio::time::sleep(Duration::from_millis(120)).await;
        assert!(!host_sess.is_webrtc_p2p_active());

        let fallback_frame = VideoFrame {
            codec: VideoCodec::H264,
            flags: VIDEO_FLAG_KEYFRAME,
            window_id: 501,
            timestamp_us: 222_222,
            width: 1280,
            height: 720,
            payload: Bytes::from_static(&[0x00, 0x00, 0x00, 0x01, 0x65, 0x88]),
        };
        host_sess.send_video_frame(&fallback_frame).await.unwrap();
        let recv_fallback = tokio::time::timeout(Duration::from_secs(3), client_ch.video_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(recv_fallback, fallback_frame);

        client_sess.close();
        host_sess.close();
        host_ep.close().await;
        client_ep.close().await;
    }

    #[test]
    fn tuned_udp_socket_enlarges_buffers_and_marks_dscp_safely() {
        let v4 = bind_tuned_udp("127.0.0.1:0".parse().unwrap(), true).expect("bind tuned v4");
        let sock_ref = socket2::SockRef::from(&v4);
        assert!(sock_ref.send_buffer_size().unwrap_or(0) >= 64 * 1024);
        assert!(sock_ref.recv_buffer_size().unwrap_or(0) >= 64 * 1024);
        if let Ok(v6) = bind_tuned_udp("[::1]:0".parse().unwrap(), true) {
            let v6_ref = socket2::SockRef::from(&v6);
            assert!(v6_ref.send_buffer_size().unwrap_or(0) >= 64 * 1024);
        }
    }

    #[test]
    fn quinn_transport_profiles_build_with_cubic() {
        let _lan = lan_transport_config();
        let _wan = wan_transport_config();
    }
}
