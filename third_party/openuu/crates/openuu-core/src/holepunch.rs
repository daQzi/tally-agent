//! Native Dual-Engine Simultaneous QUIC Hole-Puncher (`OUP1`) & Seamless Hot-Swap Upgrade.
//!
//! Architecture (Zero new external servers, works without Tailscale):
//! 1. Establishes base authenticated control stream over `iroh` (using HK `/healthz` relay).
//! 2. Stage 1 (IPv6 Simultaneous Open + Cone IPv4):
//!    - Queries outbound Global IPv6 and per-socket STUN external IPv4 mappings.
//!    - Exchanges candidates over base `HolePunchSignal(PUNCH_OFFER / PUNCH_READY)`.
//!    - Fires synchronized `OUP1` HMAC-SHA256 authenticated 32B UDP probes from exact bound sockets.
//! 3. Stage 2 (5G Symmetric <-> Home Cone Asymmetric `96 x 384` Birthday Attack):
//!    - When Stage 1 times out behind carrier Symmetric NAT, Symmetric side allocates up to 96
//!      ephemeral UDP sockets toward Cone's STUN `IPv4:Port`, while Cone sprays up to 384
//!      randomized unique non-privileged ports across Symmetric's public IPv4 in <= 3 rounds (< 45 KB).
//! 4. Seamless QUIC Hot-Swap (`DirectQuicUpgradeHandle`):
//!    - Converts the winning punched `tokio::net::UdpSocket` directly into a `quinn::Endpoint`
//!      (Server on Host with `DeviceIdentity` TLS key; Client pinned to Host `cert_fingerprint`).
//!    - Replaces `PeerSession` media/control streams live while preserving base `iroh` as zero-drop fallback.

use std::collections::HashSet;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use bytes::Bytes;
use quinn::crypto::rustls::{QuicClientConfig, QuicServerConfig};
use quinn::{Connection, Endpoint, EndpointConfig, RecvStream, SendStream};
use sha2::{Digest, Sha256};
use tokio::net::UdpSocket;
use tokio::sync::mpsc;
use tokio::task::JoinSet;
use tracing::{debug, info, warn};

use crate::error::{OpenUUError, Result};
use crate::identity::DeviceIdentity;
use crate::protocol::{encode_control, pb, AudioFrame, StreamType, VideoFrame};
use crate::transport::{
    handle_diag_envelope, init_crypto, lan_transport_config, read_audio_stream_loop,
    read_blob_stream, read_control_frame, read_video_stream_loop, wan_transport_config,
    BackendRecvStream, ControlRoute, DiagWaiterMap, HostDiagSnapshot, PendingClientTransport,
    PinnedOrTofuVerifier,
};
use crate::wan::{
    build_stun_binding_request, coord_punch_answer, coord_punch_offer, coord_punch_wait_answer,
    detect_primary_outbound_ipv6, is_lan_or_private_ip, is_tailscale_ip,
    parse_stun_binding_response, CoordPunchOfferItem, LinkMode, LinkTelemetry, StunProbeOutcome,
    ALPN_OPENUU,
};

pub const OUP1_MAGIC: &[u8; 4] = b"OUP1";
pub const OUP1_FLAG_PROBE: u8 = 0x01;
pub const OUP1_FLAG_ACK: u8 = 0x02;
pub const OUP1_PACKET_LEN: usize = 32;

pub const STAGE2_MULTI_SOCKETS: usize = 96;
pub const STAGE2_SPRAY_PORTS: usize = 384;

const PUNCH_STUN_SERVERS: &[&str] = &[
    "stun.chat.bilibili.com:3478",
    "stun.miwifi.com:3478",
    "stun.douyucdn.cn:18000",
    "stun.qq.com:3478",
    "stun.cloudflare.com:3478",
];

// ============================================================================
// RFC 2104 HMAC-SHA256 & 32-byte OUP1 Wire Framing
// ============================================================================

pub fn hmac_sha256(key: &[u8], msg: &[u8]) -> [u8; 32] {
    let mut k_block = [0u8; 64];
    if key.len() > 64 {
        let mut hasher = Sha256::new();
        hasher.update(key);
        let hashed = hasher.finalize();
        k_block[..32].copy_from_slice(&hashed);
    } else {
        k_block[..key.len()].copy_from_slice(key);
    }

    let mut ipad = [0x36u8; 64];
    let mut opad = [0x5cu8; 64];
    for i in 0..64 {
        ipad[i] ^= k_block[i];
        opad[i] ^= k_block[i];
    }

    let mut inner = Sha256::new();
    inner.update(&ipad);
    inner.update(msg);
    let inner_digest = inner.finalize();

    let mut outer = Sha256::new();
    outer.update(&opad);
    outer.update(&inner_digest);
    let final_digest = outer.finalize();
    let mut out = [0u8; 32];
    out.copy_from_slice(&final_digest);
    out
}

pub fn encode_oup1_packet(
    flags: u8,
    stage: u8,
    seq: u16,
    session_nonce: u64,
    session_key: &[u8; 32],
) -> [u8; OUP1_PACKET_LEN] {
    let mut pkt = [0u8; OUP1_PACKET_LEN];
    pkt[0..4].copy_from_slice(OUP1_MAGIC);
    pkt[4] = flags;
    pkt[5] = stage;
    pkt[6..8].copy_from_slice(&seq.to_be_bytes());
    pkt[8..16].copy_from_slice(&session_nonce.to_be_bytes());
    let tag = hmac_sha256(session_key, &pkt[0..16]);
    pkt[16..32].copy_from_slice(&tag[..16]);
    pkt
}

pub fn verify_oup1_packet(
    pkt: &[u8],
    session_key: &[u8; 32],
    expected_nonce: u64,
) -> Option<(u8, u8, u16)> {
    if pkt.len() != OUP1_PACKET_LEN || &pkt[0..4] != OUP1_MAGIC {
        return None;
    }
    let pkt_nonce = u64::from_be_bytes(pkt[8..16].try_into().ok()?);
    if pkt_nonce != expected_nonce {
        return None;
    }
    let expected_tag = hmac_sha256(session_key, &pkt[0..16]);
    let mut diff: u8 = 0;
    for i in 0..16 {
        diff |= pkt[16 + i] ^ expected_tag[i];
    }
    if diff != 0 {
        return None;
    }
    let flags = pkt[4];
    let stage = pkt[5];
    let seq = u16::from_be_bytes([pkt[6], pkt[7]]);
    Some((flags, stage, seq))
}

// ============================================================================
// Direct QUIC Hot-Swap Runtime Handle
// ============================================================================

#[derive(Clone)]
pub struct DirectQuicUpgradeHandle {
    endpoint: Endpoint,
    conn: Connection,
    ctrl_tx: mpsc::Sender<Bytes>,
    alive: Arc<AtomicBool>,
    via_stage: u8,
    udp_relay_socket: Option<Arc<crate::udp_relay::UdpRelaySocket>>,
}

impl DirectQuicUpgradeHandle {
    pub fn is_alive(&self) -> bool {
        self.alive.load(Ordering::Relaxed) && self.conn.close_reason().is_none()
    }

    pub fn is_udp_relay(&self) -> bool {
        self.via_stage == 3
    }

    pub fn was_disabled_by_server(&self) -> bool {
        self.udp_relay_socket
            .as_ref()
            .is_some_and(|sock| sock.was_disabled_by_server())
    }

    pub fn mark_dead(&self) {
        self.shutdown();
    }

    pub fn connection(&self) -> &Connection {
        &self.conn
    }

    pub fn try_send_control(&self, framed: Bytes) -> bool {
        if !self.is_alive() {
            return false;
        }
        self.ctrl_tx.try_send(framed).is_ok()
    }

    pub fn link_telemetry(&self) -> Option<LinkTelemetry> {
        if !self.is_alive() {
            return None;
        }
        let addr = self.conn.remote_address();
        let rtt_ms = self.conn.rtt().as_millis().min(9999) as u32;
        if self.via_stage == 3 {
            return Some(LinkTelemetry {
                mode: LinkMode::WanRelay,
                rtt_ms,
                remote_addr: format!("udp-relay://{addr}"),
            });
        }
        let mode = if is_tailscale_ip(addr.ip()) {
            LinkMode::Tailscale
        } else if is_lan_or_private_ip(addr.ip()) {
            LinkMode::Lan
        } else {
            LinkMode::WanDirect
        };
        Some(LinkTelemetry {
            mode,
            rtt_ms,
            remote_addr: addr.to_string(),
        })
    }

    pub fn detailed_transport_metrics(
        &self,
    ) -> Option<(LinkTelemetry, String, bool, u32, u64, u64)> {
        let tel = self.link_telemetry()?;
        let addr = self.conn.remote_address();
        let is_v6 = addr.is_ipv6();
        let proto = match (tel.mode, is_v6, self.via_stage) {
            (_, _, 3) => "QUIC UDP Relay (UDP)",
            (LinkMode::Tailscale, true, _) => "Direct QUIC Tailscale (IPv6 UDP)",
            (LinkMode::Tailscale, false, _) => "Direct QUIC Tailscale (IPv4 UDP)",
            (LinkMode::Lan, true, _) => "Direct QUIC LAN (IPv6 UDP)",
            (LinkMode::Lan, false, _) => "Direct QUIC LAN (IPv4 UDP)",
            (_, true, _) => "Direct QUIC Hole-Punch (IPv6 UDP)",
            (_, false, 2) => "Direct QUIC Hole-Punch (IPv4 Birthday UDP)",
            (_, false, _) => "Direct QUIC Hole-Punch (IPv4 UDP)",
        };
        let st = self.conn.stats();
        Some((
            tel,
            proto.to_string(),
            is_v6,
            1,
            st.path.sent_packets,
            st.path.lost_packets,
        ))
    }

    pub fn shutdown(&self) {
        self.alive.store(false, Ordering::Relaxed);
        if let Some(ref sock) = self.udp_relay_socket {
            sock.shutdown();
        }
        self.conn.close(0u32.into(), b"direct upgrade closed");
        self.endpoint.close(0u32.into(), b"direct upgrade closed");
    }

    #[allow(clippy::too_many_arguments)]
    fn spawn_attached(
        endpoint: Endpoint,
        conn: Connection,
        mut quic_ctrl_tx: SendStream,
        quic_ctrl_rx: RecvStream,
        via_stage: u8,
        udp_relay_socket: Option<Arc<crate::udp_relay::UdpRelaySocket>>,
        ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
        vid_out_tx: mpsc::Sender<VideoFrame>,
        aud_out_tx: mpsc::Sender<AudioFrame>,
        ctrl_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
        host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
        diag_waiters: DiagWaiterMap,
    ) -> Self {
        let (tx, mut rx) = mpsc::channel::<Bytes>(256);
        let alive = Arc::new(AtomicBool::new(true));

        let handle = Self {
            endpoint: endpoint.clone(),
            conn: conn.clone(),
            ctrl_tx: tx,
            alive: Arc::clone(&alive),
            via_stage,
            udp_relay_socket: udp_relay_socket.clone(),
        };

        if let Some(u_sock) = udp_relay_socket {
            let alive_rev = Arc::clone(&alive);
            let conn_rev = conn.clone();
            let ep_rev = endpoint.clone();
            tokio::spawn(async move {
                tokio::select! {
                    _ = u_sock.wait_revoked() => {
                        alive_rev.store(false, Ordering::Relaxed);
                        conn_rev.close(1u32.into(), b"udp relay revoked");
                        ep_rev.close(1u32.into(), b"udp relay revoked");
                    }
                    _ = conn_rev.closed() => {
                        u_sock.shutdown();
                    }
                }
            });
        }

        let _ = quic_ctrl_tx.set_priority(10);

        // Direct control stream writer (bounded timeout so dead NAT paths fall back promptly)
        let alive_tx = Arc::clone(&alive);
        let conn_tx = conn.clone();
        tokio::spawn(async move {
            while let Some(framed) = rx.recv().await {
                if !alive_tx.load(Ordering::Relaxed) {
                    break;
                }
                match tokio::time::timeout(
                    Duration::from_millis(1500),
                    quic_ctrl_tx.write_all(&framed),
                )
                .await
                {
                    Ok(Ok(())) => {}
                    _ => break,
                }
            }
            alive_tx.store(false, Ordering::Relaxed);
            conn_tx.close(0u32.into(), b"direct ctrl write closed");
        });

        // Direct control stream reader
        let alive_rx = Arc::clone(&alive);
        let conn_rx = conn.clone();
        let ctrl_out_for_rx = ctrl_out_tx.clone();
        tokio::spawn(async move {
            let mut stream = BackendRecvStream::Quinn(quic_ctrl_rx);
            loop {
                match read_control_frame(&mut stream).await {
                    Ok(env) => {
                        if handle_diag_envelope(&env, &host_diag, &diag_waiters, &ctrl_in_tx) {
                            continue;
                        }
                        if ctrl_out_for_rx.send(env).await.is_err() {
                            break;
                        }
                    }
                    Err(e) => {
                        debug!("direct quic control stream ended: {e}");
                        break;
                    }
                }
            }
            alive_rx.store(false, Ordering::Relaxed);
            conn_rx.close(0u32.into(), b"direct ctrl read closed");
        });

        // Direct uni-stream acceptor (Video / Audio / Blob)
        let alive_uni = Arc::clone(&alive);
        let conn_uni = conn;
        tokio::spawn(async move {
            loop {
                match conn_uni.accept_uni().await {
                    Ok(stream) => {
                        let mut stream = BackendRecvStream::Quinn(stream);
                        let vid_tx = vid_out_tx.clone();
                        let aud_tx = aud_out_tx.clone();
                        let ctrl_tx_blob = ctrl_out_tx.clone();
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
                                    read_blob_stream(&mut stream, &ctrl_tx_blob).await;
                                }
                                Err(e) => warn!("direct quic unknown uni stream tag: {e}"),
                            }
                        });
                    }
                    Err(e) => {
                        debug!("direct quic uni accept ended: {e}");
                        break;
                    }
                }
            }
            alive_uni.store(false, Ordering::Relaxed);
            endpoint.close(0u32.into(), b"direct uni accept ended");
        });

        handle
    }
}

// ============================================================================
// Per-Socket STUN & Quinn Endpoint Construction
// ============================================================================

async fn probe_stun_on_existing_socket(sock: &UdpSocket) -> (Vec<SocketAddr>, String) {
    let mut resolve_tasks = Vec::with_capacity(PUNCH_STUN_SERVERS.len());
    for &srv in PUNCH_STUN_SERVERS {
        resolve_tasks.push(tokio::spawn(async move {
            tokio::time::timeout(Duration::from_millis(280), tokio::net::lookup_host(srv))
                .await
                .ok()
                .and_then(|r| r.ok())
                .and_then(|mut it| it.find(|sa| sa.is_ipv4()))
        }));
    }

    let mut probes: Vec<(SocketAddr, [u8; 12])> = Vec::new();
    for task in resolve_tasks {
        if let Ok(Some(srv_sa)) = task.await {
            if probes.iter().any(|(server, _)| server.ip() == srv_sa.ip()) {
                continue;
            }
            let mut tx_id = [0u8; 12];
            rand::RngCore::fill_bytes(&mut rand::thread_rng(), &mut tx_id);
            let req = build_stun_binding_request(&tx_id);
            if sock.send_to(&req, srv_sa).await.is_ok() {
                probes.push((srv_sa, tx_id));
            }
        }
    }
    if probes.is_empty() {
        return (Vec::new(), "unknown".to_string());
    }

    let mut mapped: Vec<(IpAddr, SocketAddr)> = Vec::new();
    let deadline = Instant::now() + Duration::from_millis(420);
    let mut buf = [0u8; 512];
    while Instant::now() < deadline && mapped.len() < probes.len() {
        let rem = deadline.saturating_duration_since(Instant::now());
        match tokio::time::timeout(rem, sock.recv_from(&mut buf)).await {
            Ok(Ok((n, src))) => {
                for (srv_sa, tx_id) in &probes {
                    if *srv_sa == src {
                        if let Some(ext) = parse_stun_binding_response(&buf[..n], tx_id) {
                            if !mapped.iter().any(|(server, _)| *server == srv_sa.ip()) {
                                mapped.push((srv_sa.ip(), ext));
                            }
                        }
                        break;
                    }
                }
            }
            _ => break,
        }
    }

    let outcome = StunProbeOutcome::from_mappings(
        probes.len(),
        mapped.into_iter().map(|(_, addr)| addr),
    );
    let nat_type = outcome.nat_type_code().to_string();
    (outcome.external_addrs, nat_type)
}

fn quinn_server_config_for_identity(
    identity: &DeviceIdentity,
    peer_ip: IpAddr,
) -> Result<quinn::ServerConfig> {
    init_crypto();
    let (certs, key) = identity.rustls_cert_and_key();
    let mut server_crypto = rustls::ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(certs, key)
        .map_err(|e| OpenUUError::Crypto(format!("direct punch server tls failed: {e}")))?;
    server_crypto.alpn_protocols = vec![ALPN_OPENUU.to_vec()];
    let quic_server_cfg = QuicServerConfig::try_from(server_crypto)
        .map_err(|e| OpenUUError::Crypto(format!("direct punch quic server failed: {e}")))?;
    let mut cfg = quinn::ServerConfig::with_crypto(Arc::new(quic_server_cfg));
    let t_cfg = if is_tailscale_ip(peer_ip) || is_lan_or_private_ip(peer_ip) {
        lan_transport_config()
    } else {
        wan_transport_config()
    };
    cfg.transport_config(t_cfg);
    Ok(cfg)
}

fn quinn_client_config_pinned(expected_fingerprint: Option<String>, peer_ip: IpAddr) -> Result<quinn::ClientConfig> {
    init_crypto();
    let verifier = PinnedOrTofuVerifier {
        expected_fingerprint,
    };
    let mut client_crypto = rustls::ClientConfig::builder()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_no_client_auth();
    client_crypto.alpn_protocols = vec![ALPN_OPENUU.to_vec()];
    let quic_client_cfg = QuicClientConfig::try_from(client_crypto)
        .map_err(|e| OpenUUError::Crypto(format!("direct punch client tls failed: {e}")))?;
    let mut cfg = quinn::ClientConfig::new(Arc::new(quic_client_cfg));
    let t_cfg = if is_tailscale_ip(peer_ip) || is_lan_or_private_ip(peer_ip) {
        lan_transport_config()
    } else {
        wan_transport_config()
    };
    cfg.transport_config(t_cfg);
    Ok(cfg)
}

fn drain_udp_rx_nonblocking(sock: &UdpSocket) {
    let mut buf = [0u8; 256];
    for _ in 0..32 {
        match sock.try_recv_from(&mut buf) {
            Ok(_) => continue,
            Err(_) => break,
        }
    }
}

pub(crate) async fn connect_direct_quic_on_punched_socket(
    sock: UdpSocket,
    peer_addr: SocketAddr,
    expected_cert_fingerprint: Option<String>,
    via_stage: u8,
    ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
    vid_out_tx: mpsc::Sender<VideoFrame>,
    aud_out_tx: mpsc::Sender<AudioFrame>,
    ctrl_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
    host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: DiagWaiterMap,
) -> Result<DirectQuicUpgradeHandle> {
    drain_udp_rx_nonblocking(&sock);
    let std_sock = sock
        .into_std()
        .map_err(|e| OpenUUError::Wan(format!("into_std punched socket failed: {e}")))?;
    let _ = std_sock.set_nonblocking(true);
    let is_v6 = std_sock
        .local_addr()
        .map(|a| a.is_ipv6())
        .unwrap_or(peer_addr.is_ipv6());
    crate::transport::configure_low_latency_udp_socket(
        &socket2::SockRef::from(&std_sock),
        is_v6,
        true,
    );
    let runtime = quinn::default_runtime()
        .ok_or_else(|| OpenUUError::Protocol("no async runtime for direct quinn".into()))?;
    let client_cfg = quinn_client_config_pinned(expected_cert_fingerprint, peer_addr.ip())?;
    let mut ep = Endpoint::new(EndpointConfig::default(), None, std_sock, runtime)
        .map_err(|e| OpenUUError::Wan(format!("direct quinn client endpoint failed: {e}")))?;
    ep.set_default_client_config(client_cfg);

    let conn = tokio::time::timeout(
        Duration::from_secs(4),
        ep.connect(peer_addr, "openuu.local")?,
    )
    .await
    .map_err(|_| OpenUUError::Wan("direct quinn connect timeout".into()))??;

    let (mut ctrl_tx, ctrl_rx) = tokio::time::timeout(Duration::from_secs(3), conn.open_bi())
        .await
        .map_err(|_| OpenUUError::Wan("direct quinn open_bi timeout".into()))??;
    // Flush a 1-byte opening marker so Quinn transmits the bidirectional STREAM frame immediately.
    ctrl_tx.write_all(&[0x01]).await?;

    Ok(DirectQuicUpgradeHandle::spawn_attached(
        ep,
        conn,
        ctrl_tx,
        ctrl_rx,
        via_stage,
        None,
        ctrl_out_tx,
        vid_out_tx,
        aud_out_tx,
        ctrl_in_tx,
        host_diag,
        diag_waiters,
    ))
}

fn quinn_server_config_udp_relay(identity: &DeviceIdentity) -> Result<quinn::ServerConfig> {
    init_crypto();
    let (certs, key) = identity.rustls_cert_and_key();
    let mut server_crypto = rustls::ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(certs, key)
        .map_err(|e| OpenUUError::Crypto(format!("udp relay server tls failed: {e}")))?;
    server_crypto.alpn_protocols = vec![ALPN_OPENUU.to_vec()];
    let quic_server_cfg = QuicServerConfig::try_from(server_crypto)
        .map_err(|e| OpenUUError::Crypto(format!("udp relay quic server failed: {e}")))?;
    let mut cfg = quinn::ServerConfig::with_crypto(Arc::new(quic_server_cfg));
    cfg.transport_config(crate::udp_relay::udp_relay_transport_config());
    Ok(cfg)
}

fn quinn_client_config_udp_relay(expected_fingerprint: Option<String>) -> Result<quinn::ClientConfig> {
    init_crypto();
    let verifier = PinnedOrTofuVerifier {
        expected_fingerprint,
    };
    let mut client_crypto = rustls::ClientConfig::builder()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(verifier))
        .with_no_client_auth();
    client_crypto.alpn_protocols = vec![ALPN_OPENUU.to_vec()];
    let quic_client_cfg = QuicClientConfig::try_from(client_crypto)
        .map_err(|e| OpenUUError::Crypto(format!("udp relay quic client failed: {e}")))?;
    let mut cfg = quinn::ClientConfig::new(Arc::new(quic_client_cfg));
    cfg.transport_config(crate::udp_relay::udp_relay_transport_config());
    Ok(cfg)
}

pub(crate) async fn accept_direct_quic_on_punched_sockets(
    host_identity: &DeviceIdentity,
    winners: Vec<(UdpSocket, SocketAddr, u8)>,
    ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
    vid_out_tx: mpsc::Sender<VideoFrame>,
    aud_out_tx: mpsc::Sender<AudioFrame>,
    ctrl_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
    host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: DiagWaiterMap,
) -> Result<DirectQuicUpgradeHandle> {
    let mut accept_set: JoinSet<Option<(Endpoint, Connection, SendStream, RecvStream, u8)>> =
        JoinSet::new();
    let mut spawned_endpoints: Vec<Endpoint> = Vec::with_capacity(winners.len());

    for (sock, peer_sa, via_stage) in winners {
        drain_udp_rx_nonblocking(&sock);
        let Ok(std_sock) = sock.into_std() else {
            continue;
        };
        let _ = std_sock.set_nonblocking(true);
        let is_v6 = std_sock
            .local_addr()
            .map(|a| a.is_ipv6())
            .unwrap_or(peer_sa.is_ipv6());
        crate::transport::configure_low_latency_udp_socket(
            &socket2::SockRef::from(&std_sock),
            is_v6,
            true,
        );
        let Some(runtime) = quinn::default_runtime() else {
            continue;
        };
        let Ok(server_cfg) = quinn_server_config_for_identity(host_identity, peer_sa.ip()) else {
            continue;
        };
        let Ok(ep) = Endpoint::new(EndpointConfig::default(), Some(server_cfg), std_sock, runtime)
        else {
            continue;
        };
        spawned_endpoints.push(ep.clone());
        accept_set.spawn(async move {
            let incoming = tokio::time::timeout(Duration::from_secs(4), ep.accept())
                .await
                .ok()??;
            let conn = tokio::time::timeout(Duration::from_secs(3), incoming)
                .await
                .ok()?
                .ok()?;
            let (ctrl_tx, mut ctrl_rx) =
                tokio::time::timeout(Duration::from_secs(3), conn.accept_bi())
                    .await
                    .ok()?
                    .ok()?;
            let mut marker = [0u8; 1];
            tokio::time::timeout(Duration::from_secs(2), ctrl_rx.read_exact(&mut marker))
                .await
                .ok()?
                .ok()?;
            Some((ep, conn, ctrl_tx, ctrl_rx, via_stage))
        });
    }

    while let Some(joined) = accept_set.join_next().await {
        if let Ok(Some((ep, conn, ctrl_tx, ctrl_rx, via_stage))) = joined {
            accept_set.abort_all();
            for other in spawned_endpoints {
                if other.local_addr().ok() != ep.local_addr().ok() {
                    other.close(0u32.into(), b"another punched path won");
                }
            }
            return Ok(DirectQuicUpgradeHandle::spawn_attached(
                ep,
                conn,
                ctrl_tx,
                ctrl_rx,
                via_stage,
                None,
                ctrl_out_tx,
                vid_out_tx,
                aud_out_tx,
                ctrl_in_tx,
                host_diag,
                diag_waiters,
            ));
        }
    }

    for other in spawned_endpoints {
        other.close(0u32.into(), b"punch accept timed out");
    }
    Err(OpenUUError::Wan("direct punched quic accept timed out".into()))
}

// ============================================================================
// Stage 1 & Stage 2 UDP Punch Engines
// ============================================================================

async fn punch_single_socket_loop(
    sock: UdpSocket,
    targets: Vec<SocketAddr>,
    session_key: [u8; 32],
    session_nonce: u64,
    stage: u8,
    window: Duration,
    stop_on_first_hit: bool,
) -> Option<(UdpSocket, SocketAddr)> {
    if targets.is_empty() {
        return None;
    }
    let deadline = Instant::now() + window;
    let mut seq: u16 = 0;
    let mut tick = tokio::time::interval(Duration::from_millis(70));
    let mut buf = [0u8; 256];
    let mut winning_peer: Option<SocketAddr> = None;

    loop {
        if Instant::now() >= deadline {
            break;
        }
        tokio::select! {
            biased;
            recv_res = sock.recv_from(&mut buf) => {
                if let Ok((n, src)) = recv_res {
                    if let Some((_flags, _st, _s)) = verify_oup1_packet(&buf[..n], &session_key, session_nonce) {
                        let ack = encode_oup1_packet(OUP1_FLAG_ACK, stage, seq.wrapping_add(1), session_nonce, &session_key);
                        for _ in 0..3 {
                            let _ = sock.send_to(&ack, src).await;
                        }
                        winning_peer = Some(src);
                        if stop_on_first_hit {
                            return Some((sock, src));
                        }
                        break;
                    }
                }
            }
            _ = tick.tick() => {
                seq = seq.wrapping_add(1);
                let pkt = encode_oup1_packet(OUP1_FLAG_PROBE, stage, seq, session_nonce, &session_key);
                for &dst in &targets {
                    let _ = sock.send_to(&pkt, dst).await;
                }
            }
        }
    }

    winning_peer.map(|peer| (sock, peer))
}

fn generate_birthday_ports(count: usize, seed: u64) -> Vec<u16> {
    let mut used = HashSet::with_capacity(count);
    let mut out = Vec::with_capacity(count);
    let mut x = if seed == 0 { 0x9E37_79B9_7F4A_7C15 } else { seed ^ 0xA076_1D64_78BD_642F };

    let mut next_u32 = || -> u32 {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        (x >> 16) as u32
    };

    // Prioritize ephemeral carrier CGNAT port window [32768..=65535] for ~2/3 of probes
    // and [1024..32768) for ~1/3 so coverage hits both Linux/carrier allocators and uniform random NATs.
    let high_quota = (count * 2) / 3;
    let mut guard = 0usize;
    while out.len() < high_quota && guard < count * 12 {
        guard += 1;
        let port = 32768u16 + (next_u32() % (65535 - 32768 + 1)) as u16;
        if used.insert(port) {
            out.push(port);
        }
    }
    guard = 0;
    while out.len() < count && guard < count * 16 {
        guard += 1;
        let port = 1024u16 + (next_u32() % (32768 - 1024)) as u16;
        if used.insert(port) {
            out.push(port);
        }
    }
    out
}

/// Stage 2 Symmetric Side: opens `socket_count` ephemeral UDP sockets (`0.0.0.0:0`), sends `OUP1`
/// probes toward Cone peer's known `IPv4:Port`, and races receives across all bound sockets.
pub async fn run_stage2_multi_socket_punch(
    socket_count: usize,
    peer_cone_targets: Vec<SocketAddr>,
    session_key: [u8; 32],
    session_nonce: u64,
    window: Duration,
) -> Option<(UdpSocket, SocketAddr)> {
    let v4_targets: Vec<SocketAddr> = peer_cone_targets
        .into_iter()
        .filter(|sa| sa.is_ipv4())
        .collect();
    if v4_targets.is_empty() || socket_count == 0 {
        return None;
    }

    let mut sockets: Vec<Arc<UdpSocket>> = Vec::with_capacity(socket_count);
    for _ in 0..socket_count {
        if let Ok(s) = UdpSocket::bind("0.0.0.0:0").await {
            sockets.push(Arc::new(s));
        }
    }
    if sockets.is_empty() {
        return None;
    }

    let (hit_tx, mut hit_rx) = mpsc::channel::<(usize, SocketAddr)>(4);
    let mut workers = JoinSet::new();
    for (idx, sock) in sockets.iter().enumerate() {
        let s = Arc::clone(sock);
        let htx = hit_tx.clone();
        workers.spawn(async move {
            let mut buf = [0u8; 256];
            loop {
                let Ok((n, src)) = s.recv_from(&mut buf).await else {
                    break;
                };
                if verify_oup1_packet(&buf[..n], &session_key, session_nonce).is_some() {
                    let ack = encode_oup1_packet(
                        OUP1_FLAG_ACK,
                        2,
                        1,
                        session_nonce,
                        &session_key,
                    );
                    for _ in 0..3 {
                        let _ = s.send_to(&ack, src).await;
                    }
                    let _ = htx.send((idx, src)).await;
                    break;
                }
            }
        });
    }
    drop(hit_tx);

    // Send 2 quick probe rounds across all sockets so Symmetric NAT binds stable outward mappings.
    let probe_pkt_1 = encode_oup1_packet(OUP1_FLAG_PROBE, 2, 1, session_nonce, &session_key);
    let probe_pkt_2 = encode_oup1_packet(OUP1_FLAG_PROBE, 2, 2, session_nonce, &session_key);
    for sock in &sockets {
        for &dst in &v4_targets {
            let _ = sock.send_to(&probe_pkt_1, dst).await;
        }
    }

    let sender_sockets = sockets.clone();
    let v4_clone = v4_targets.clone();
    workers.spawn(async move {
        tokio::time::sleep(Duration::from_millis(650)).await;
        for sock in &sender_sockets {
            for &dst in &v4_clone {
                let _ = sock.send_to(&probe_pkt_2, dst).await;
            }
        }
    });

    let winner = tokio::time::timeout(window, hit_rx.recv())
        .await
        .ok()
        .flatten();

    workers.shutdown().await;

    let (win_idx, peer_sa) = winner?;
    let mut chosen: Option<Arc<UdpSocket>> = None;
    for (idx, s) in sockets.into_iter().enumerate() {
        if idx == win_idx {
            chosen = Some(s);
        } else {
            drop(s);
        }
    }
    let arc_sock = chosen?;
    Arc::try_unwrap(arc_sock).ok().map(|s| (s, peer_sa))
}

/// Stage 2 Cone Side: from a single STUN-mapped UDP socket, sprays up to `spray_count` unique
/// candidate ports on Symmetric peer's public `Ipv4Addr` in <= 3 rounds (paced, < 45 KB) and promotes
/// the socket as soon as an `OUP1` PROBE or ACK arrives from the matched NAT pinhole.
pub async fn run_stage2_port_spray_punch(
    sock: UdpSocket,
    peer_pub_ip: Ipv4Addr,
    extra_seed_ports: Vec<u16>,
    spray_count: usize,
    session_key: [u8; 32],
    session_nonce: u64,
    window: Duration,
) -> Option<(UdpSocket, SocketAddr)> {
    let mut ports = extra_seed_ports;
    let rand_ports = generate_birthday_ports(spray_count, session_nonce);
    for p in rand_ports {
        if !ports.contains(&p) {
            ports.push(p);
        }
        if ports.len() >= spray_count {
            break;
        }
    }

    let pkt = encode_oup1_packet(OUP1_FLAG_PROBE, 2, 1, session_nonce, &session_key);
    let mut buf = [0u8; 256];
    let deadline = Instant::now() + window;
    let chunk_size = (ports.len() / 3).max(1);
    let mut sent_idx = 0usize;
    let mut wave = 0u8;

    loop {
        if Instant::now() >= deadline {
            return None;
        }
        if sent_idx < ports.len() {
            let end = (sent_idx + chunk_size).min(ports.len());
            for &port in &ports[sent_idx..end] {
                let dst = SocketAddr::V4(SocketAddrV4::new(peer_pub_ip, port));
                let _ = sock.send_to(&pkt, dst).await;
            }
            sent_idx = end;
        } else if wave < 1 {
            // Re-spray once after a brief interval if still unconfirmed (still < 25 KB total).
            wave += 1;
            sent_idx = 0;
        }

        let listen_slice = if sent_idx < ports.len() {
            Duration::from_millis(12)
        } else {
            deadline.saturating_duration_since(Instant::now()).min(Duration::from_millis(250))
        };

        if let Ok(Ok((n, src))) = tokio::time::timeout(listen_slice, sock.recv_from(&mut buf)).await {
            if verify_oup1_packet(&buf[..n], &session_key, session_nonce).is_some() {
                let ack = encode_oup1_packet(OUP1_FLAG_ACK, 2, 2, session_nonce, &session_key);
                for _ in 0..3 {
                    let _ = sock.send_to(&ack, src).await;
                }
                return Some((sock, src));
            }
        }
    }
}

// ============================================================================
// Host & Client Signaling Orchestrators
// ============================================================================

fn parse_socket_addrs(raw: &[String], want_v6: bool) -> Vec<SocketAddr> {
    raw.iter()
        .filter_map(|s| s.parse::<SocketAddr>().ok())
        .filter(|sa| sa.is_ipv6() == want_v6)
        .collect()
}

pub(crate) fn spawn_host_holepunch_coordinator(
    mut punch_rx: mpsc::Receiver<pb::HolePunchSignal>,
    sig_tx: mpsc::Sender<Bytes>,
    host_identity: DeviceIdentity,
    session_key: [u8; 32],
    direct_quic_slot: Arc<std::sync::RwLock<Option<DirectQuicUpgradeHandle>>>,
    ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
    vid_out_tx: mpsc::Sender<VideoFrame>,
    aud_out_tx: mpsc::Sender<AudioFrame>,
    ctrl_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
    host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: DiagWaiterMap,
) {
    tokio::spawn(async move {
        let mut active_task: Option<tokio::task::JoinHandle<()>> = None;
        while let Some(sig) = punch_rx.recv().await {
            let Ok(kind) = pb::hole_punch_signal::Kind::try_from(sig.kind) else {
                continue;
            };
            match kind {
                pb::hole_punch_signal::Kind::PunchOffer => {
                    if let Some(prev) = active_task.take() {
                        prev.abort();
                    }
                    let id = host_identity.clone();
                    let stx = sig_tx.clone();
                    let slot = Arc::clone(&direct_quic_slot);
                    let cout = ctrl_out_tx.clone();
                    let vout = vid_out_tx.clone();
                    let aout = aud_out_tx.clone();
                    let cin = ctrl_in_tx.clone();
                    let hdiag = Arc::clone(&host_diag);
                    let dw = Arc::clone(&diag_waiters);
                    active_task = Some(tokio::spawn(async move {
                        run_host_stage1(
                            sig, id, session_key, stx, slot, cout, vout, aout, cin, hdiag, dw,
                        )
                        .await;
                    }));
                }
                pb::hole_punch_signal::Kind::PunchStage2Req => {
                    if let Some(prev) = active_task.take() {
                        prev.abort();
                    }
                    let id = host_identity.clone();
                    let stx = sig_tx.clone();
                    let slot = Arc::clone(&direct_quic_slot);
                    let cout = ctrl_out_tx.clone();
                    let vout = vid_out_tx.clone();
                    let aout = aud_out_tx.clone();
                    let cin = ctrl_in_tx.clone();
                    let hdiag = Arc::clone(&host_diag);
                    let dw = Arc::clone(&diag_waiters);
                    active_task = Some(tokio::spawn(async move {
                        run_host_stage2(
                            sig, id, session_key, stx, slot, cout, vout, aout, cin, hdiag, dw,
                        )
                        .await;
                    }));
                }
                pb::hole_punch_signal::Kind::UdpRelayOffer => {
                    if let Some(prev) = active_task.take() {
                        prev.abort();
                    }
                    let id = host_identity.clone();
                    let stx = sig_tx.clone();
                    let slot = Arc::clone(&direct_quic_slot);
                    let cout = ctrl_out_tx.clone();
                    let vout = vid_out_tx.clone();
                    let aout = aud_out_tx.clone();
                    let cin = ctrl_in_tx.clone();
                    let hdiag = Arc::clone(&host_diag);
                    let dw = Arc::clone(&diag_waiters);
                    active_task = Some(tokio::spawn(async move {
                        run_host_stage3_udp_relay(
                            sig, id, stx, slot, cout, vout, aout, cin, hdiag, dw,
                        )
                        .await;
                    }));
                }
                pb::hole_punch_signal::Kind::PunchAbort => {
                    if let Some(prev) = active_task.take() {
                        prev.abort();
                    }
                }
                pb::hole_punch_signal::Kind::PunchAck
                | pb::hole_punch_signal::Kind::PunchReady
                | pb::hole_punch_signal::Kind::UdpRelayReady => {}
            }
        }
        if let Some(prev) = active_task.take() {
            prev.abort();
        }
    });
}

async fn send_holepunch_signal(sig_tx: &mpsc::Sender<Bytes>, sig: pb::HolePunchSignal) {
    let env = pb::ControlEnvelope {
        seq: 0,
        payload: Some(pb::control_envelope::Payload::HolePunchSignal(sig)),
    };
    if let Ok(encoded) = encode_control(&env) {
        let _ = sig_tx.send(Bytes::from(encoded)).await;
    }
}

#[allow(clippy::too_many_arguments)]
async fn run_host_stage1(
    offer: pb::HolePunchSignal,
    host_identity: DeviceIdentity,
    session_key: [u8; 32],
    sig_tx: mpsc::Sender<Bytes>,
    direct_quic_slot: Arc<std::sync::RwLock<Option<DirectQuicUpgradeHandle>>>,
    ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
    vid_out_tx: mpsc::Sender<VideoFrame>,
    aud_out_tx: mpsc::Sender<AudioFrame>,
    ctrl_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
    host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: DiagWaiterMap,
) {
    let nonce = offer.session_nonce;
    let peer_v6 = parse_socket_addrs(&offer.ipv6_addrs, true);
    let peer_v4 = parse_socket_addrs(&offer.ipv4_addrs, false);

    let sock_v6 = match detect_primary_outbound_ipv6() {
        Some(v6) => UdpSocket::bind(SocketAddr::new(IpAddr::V6(v6), 0)).await.ok(),
        None => None,
    };
    let v6_addrs: Vec<String> = sock_v6
        .as_ref()
        .and_then(|s| s.local_addr().ok())
        .map(|sa| vec![sa.to_string()])
        .unwrap_or_default();

    let sock_v4 = UdpSocket::bind("0.0.0.0:0").await.ok();
    let (v4_addrs_raw, host_nat) = if let Some(ref s4) = sock_v4 {
        probe_stun_on_existing_socket(s4).await
    } else {
        (Vec::new(), "unknown".to_string())
    };
    let v4_addrs: Vec<String> = v4_addrs_raw.iter().map(ToString::to_string).collect();

    send_holepunch_signal(
        &sig_tx,
        pb::HolePunchSignal {
            kind: pb::hole_punch_signal::Kind::PunchReady as i32,
            stage: 1,
            session_nonce: nonce,
            nat_type: host_nat,
            cert_fingerprint: host_identity.cert_fingerprint.clone(),
            ipv6_addrs: v6_addrs,
            ipv4_addrs: v4_addrs,
            start_delay_ms: 40,
            spray_port_count: 0,
            ..Default::default()
        },
    )
    .await;

    tokio::time::sleep(Duration::from_millis(40)).await;

    let (hit_v6, hit_v4) = tokio::join!(
        async {
            match sock_v6 {
                Some(s) if !peer_v6.is_empty() => {
                    punch_single_socket_loop(
                        s,
                        peer_v6,
                        session_key,
                        nonce,
                        1,
                        Duration::from_millis(1250),
                        true,
                    )
                    .await
                }
                _ => None,
            }
        },
        async {
            match sock_v4 {
                Some(s) if !peer_v4.is_empty() => {
                    punch_single_socket_loop(
                        s,
                        peer_v4,
                        session_key,
                        nonce,
                        1,
                        Duration::from_millis(1250),
                        true,
                    )
                    .await
                }
                _ => None,
            }
        }
    );

    let mut winners = Vec::new();
    if let Some((s, peer_sa)) = hit_v6 {
        winners.push((s, peer_sa, 1));
    }
    if let Some((s, peer_sa)) = hit_v4 {
        winners.push((s, peer_sa, 1));
    }
    if winners.is_empty() {
        return;
    }

    match accept_direct_quic_on_punched_sockets(
        &host_identity,
        winners,
        ctrl_out_tx.clone(),
        vid_out_tx,
        aud_out_tx,
        ctrl_in_tx,
        host_diag,
        diag_waiters,
    )
    .await
    {
        Ok(handle) => {
            info!("Host upgraded connection via Stage 1 Direct QUIC Hole-Punch");
            if let Ok(mut g) = direct_quic_slot.write() {
                if let Some(old) = g.replace(handle) {
                    old.shutdown();
                }
            }
            send_holepunch_signal(
                &sig_tx,
                pb::HolePunchSignal {
                    kind: pb::hole_punch_signal::Kind::PunchAck as i32,
                    stage: 1,
                    session_nonce: nonce,
                    ..Default::default()
                },
            )
            .await;
            let _ = ctrl_out_tx
                .try_send(pb::ControlEnvelope {
                    seq: 0,
                    payload: Some(pb::control_envelope::Payload::RequestKeyframe(
                        pb::RequestKeyframe { window_id: 0 },
                    )),
                });
        }
        Err(e) => debug!("Host Stage 1 direct QUIC upgrade declined: {e}"),
    }
}

#[allow(clippy::too_many_arguments)]
async fn run_host_stage2(
    req: pb::HolePunchSignal,
    host_identity: DeviceIdentity,
    session_key: [u8; 32],
    sig_tx: mpsc::Sender<Bytes>,
    direct_quic_slot: Arc<std::sync::RwLock<Option<DirectQuicUpgradeHandle>>>,
    ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
    vid_out_tx: mpsc::Sender<VideoFrame>,
    aud_out_tx: mpsc::Sender<AudioFrame>,
    ctrl_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
    host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: DiagWaiterMap,
) {
    let nonce = req.session_nonce;
    let peer_v4 = parse_socket_addrs(&req.ipv4_addrs, false);
    if peer_v4.is_empty() {
        return;
    }

    let Ok(single_sock) = UdpSocket::bind("0.0.0.0:0").await else {
        return;
    };
    let (host_v4_addrs, host_nat) = probe_stun_on_existing_socket(&single_sock).await;
    let host_v4_strs: Vec<String> = host_v4_addrs.iter().map(ToString::to_string).collect();
    if host_v4_addrs.is_empty() {
        return;
    }

    let host_is_multi = req.nat_type == "cone" && host_nat == "symmetric";

    send_holepunch_signal(
        &sig_tx,
        pb::HolePunchSignal {
            kind: pb::hole_punch_signal::Kind::PunchReady as i32,
            stage: 2,
            session_nonce: nonce,
            nat_type: host_nat,
            cert_fingerprint: host_identity.cert_fingerprint.clone(),
            ipv6_addrs: Vec::new(),
            ipv4_addrs: host_v4_strs,
            start_delay_ms: 85,
            spray_port_count: STAGE2_SPRAY_PORTS as u32,
            ..Default::default()
        },
    )
    .await;

    let hit = if host_is_multi {
        drop(single_sock);
        run_stage2_multi_socket_punch(
            STAGE2_MULTI_SOCKETS,
            peer_v4,
            session_key,
            nonce,
            Duration::from_millis(3200),
        )
        .await
    } else {
        // Wait briefly so Client opens all 96 Symmetric NAT mappings first.
        tokio::time::sleep(Duration::from_millis(95)).await;
        let Some(peer_v4_ip) = peer_v4.iter().find_map(|sa| match sa.ip() {
            IpAddr::V4(v4) => Some(v4),
            IpAddr::V6(_) => None,
        }) else {
            return;
        };
        let seed_ports: Vec<u16> = peer_v4.iter().map(|sa| sa.port()).collect();
        run_stage2_port_spray_punch(
            single_sock,
            peer_v4_ip,
            seed_ports,
            STAGE2_SPRAY_PORTS,
            session_key,
            nonce,
            Duration::from_millis(3200),
        )
        .await
    };

    let Some((win_sock, peer_sa)) = hit else {
        return;
    };

    match accept_direct_quic_on_punched_sockets(
        &host_identity,
        vec![(win_sock, peer_sa, 2)],
        ctrl_out_tx.clone(),
        vid_out_tx,
        aud_out_tx,
        ctrl_in_tx,
        host_diag,
        diag_waiters,
    )
    .await
    {
        Ok(handle) => {
            info!("Host upgraded connection via Stage 2 Birthday Direct QUIC");
            if let Ok(mut g) = direct_quic_slot.write() {
                if let Some(old) = g.replace(handle) {
                    old.shutdown();
                }
            }
            send_holepunch_signal(
                &sig_tx,
                pb::HolePunchSignal {
                    kind: pb::hole_punch_signal::Kind::PunchAck as i32,
                    stage: 2,
                    session_nonce: nonce,
                    ..Default::default()
                },
            )
            .await;
            let _ = ctrl_out_tx
                .try_send(pb::ControlEnvelope {
                    seq: 0,
                    payload: Some(pb::control_envelope::Payload::RequestKeyframe(
                        pb::RequestKeyframe { window_id: 0 },
                    )),
                });
        }
        Err(e) => debug!("Host Stage 2 direct QUIC upgrade declined: {e}"),
    }
}

#[allow(clippy::too_many_arguments)]
async fn run_host_stage3_udp_relay(
    offer: pb::HolePunchSignal,
    host_identity: DeviceIdentity,
    sig_tx: mpsc::Sender<Bytes>,
    direct_quic_slot: Arc<std::sync::RwLock<Option<DirectQuicUpgradeHandle>>>,
    ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
    vid_out_tx: mpsc::Sender<VideoFrame>,
    aud_out_tx: mpsc::Sender<AudioFrame>,
    ctrl_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
    host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: DiagWaiterMap,
) {
    let nonce = offer.session_nonce;
    let Ok(session_id) = <[u8; 16]>::try_from(offer.udp_session_id.as_slice()) else {
        return;
    };
    let wan = host_identity.live_wan_config();
    if !wan.udp_relay_enabled || wan.udp_relay_port == 0 || wan.direct_only_no_relay {
        send_holepunch_signal(
            &sig_tx,
            pb::HolePunchSignal {
                kind: pb::hole_punch_signal::Kind::PunchAbort as i32,
                stage: 3,
                session_nonce: nonce,
                nat_type: "udp_disabled".to_string(),
                ..Default::default()
            },
        )
        .await;
        return;
    }

    let allowed_hosts = crate::udp_relay::extract_all_relay_hosts(&wan.relay_url);
    let matched_host = allowed_hosts
        .iter()
        .find(|h| h.eq_ignore_ascii_case(&offer.udp_relay_host))
        .cloned();
    let Some(expected_host) = matched_host else {
        debug!(
            offered_host = %offer.udp_relay_host,
            offered_port = offer.udp_relay_port,
            allowed_hosts = ?allowed_hosts,
            expected_port = wan.udp_relay_port,
            "Host rejected Stage 3 UDP relay offer for unauthorized relay host"
        );
        send_holepunch_signal(
            &sig_tx,
            pb::HolePunchSignal {
                kind: pb::hole_punch_signal::Kind::PunchAbort as i32,
                stage: 3,
                session_nonce: nonce,
                ..Default::default()
            },
        )
        .await;
        return;
    };
    if offer.udp_relay_port != wan.udp_relay_port as u32 {
        debug!(
            offered_host = %offer.udp_relay_host,
            offered_port = offer.udp_relay_port,
            expected_host = %expected_host,
            expected_port = wan.udp_relay_port,
            "Host rejected Stage 3 UDP relay offer for mismatched relay port"
        );
        send_holepunch_signal(
            &sig_tx,
            pb::HolePunchSignal {
                kind: pb::hole_punch_signal::Kind::PunchAbort as i32,
                stage: 3,
                session_nonce: nonce,
                ..Default::default()
            },
        )
        .await;
        return;
    }

    let Some(relay_addr) =
        crate::udp_relay::resolve_udp_relay_addr(&expected_host, wan.udp_relay_port).await
    else {
        return;
    };

    let udp_sock = match crate::udp_relay::UdpRelaySocket::bind_and_connect(
        relay_addr,
        session_id,
        crate::udp_relay::TUR1_ROLE_HOST,
        *host_identity.iroh_secret.public().as_bytes(),
        Arc::clone(&host_identity.live_wan),
    )
    .await
    {
        Ok(s) => s,
        Err(err) => {
            let reason = match err {
                crate::udp_relay::UdpRelayBindError::DisabledByServer
                | crate::udp_relay::UdpRelayBindError::DisabledLocally => "udp_disabled",
                _ => "",
            };
            debug!(%err, "Host Stage 3 TUR1 UDP relay bind declined");
            send_holepunch_signal(
                &sig_tx,
                pb::HolePunchSignal {
                    kind: pb::hole_punch_signal::Kind::PunchAbort as i32,
                    stage: 3,
                    session_nonce: nonce,
                    nat_type: reason.to_string(),
                    ..Default::default()
                },
            )
            .await;
            return;
        }
    };

    let Some(runtime) = quinn::default_runtime() else {
        udp_sock.shutdown();
        return;
    };
    let Ok(server_cfg) = quinn_server_config_udp_relay(&host_identity) else {
        udp_sock.shutdown();
        return;
    };
    let Ok(ep) = Endpoint::new_with_abstract_socket(
        EndpointConfig::default(),
        Some(server_cfg),
        udp_sock.clone(),
        runtime,
    ) else {
        udp_sock.shutdown();
        return;
    };

    send_holepunch_signal(
        &sig_tx,
        pb::HolePunchSignal {
            kind: pb::hole_punch_signal::Kind::UdpRelayReady as i32,
            stage: 3,
            session_nonce: nonce,
            cert_fingerprint: host_identity.cert_fingerprint.clone(),
            udp_session_id: session_id.to_vec(),
            udp_relay_host: expected_host,
            udp_relay_port: wan.udp_relay_port as u32,
            ..Default::default()
        },
    )
    .await;

    let accepted = async {
        let incoming = tokio::time::timeout(Duration::from_secs(5), ep.accept())
            .await
            .ok()??;
        let conn = tokio::time::timeout(Duration::from_secs(4), incoming)
            .await
            .ok()?
            .ok()?;
        let (ctrl_tx, mut ctrl_rx) = tokio::time::timeout(Duration::from_secs(3), conn.accept_bi())
            .await
            .ok()?
            .ok()?;
        let mut marker = [0u8; 1];
        tokio::time::timeout(Duration::from_secs(2), ctrl_rx.read_exact(&mut marker))
            .await
            .ok()?
            .ok()?;
        Some((conn, ctrl_tx, ctrl_rx))
    }
    .await;

    let Some((conn, ctrl_tx, ctrl_rx)) = accepted else {
        udp_sock.shutdown();
        ep.close(0u32.into(), b"udp relay accept timed out");
        return;
    };

    let handle = DirectQuicUpgradeHandle::spawn_attached(
        ep,
        conn,
        ctrl_tx,
        ctrl_rx,
        3,
        Some(udp_sock),
        ctrl_out_tx.clone(),
        vid_out_tx,
        aud_out_tx,
        ctrl_in_tx,
        host_diag,
        diag_waiters,
    );
    info!(%relay_addr, "Host upgraded connection via Stage 3 TUR1 QUIC UDP Relay");
    if let Ok(mut g) = direct_quic_slot.write() {
        if let Some(old) = g.replace(handle) {
            old.shutdown();
        }
    }
    send_holepunch_signal(
        &sig_tx,
        pb::HolePunchSignal {
            kind: pb::hole_punch_signal::Kind::PunchAck as i32,
            stage: 3,
            session_nonce: nonce,
            ..Default::default()
        },
    )
    .await;
    let _ = ctrl_out_tx.try_send(pb::ControlEnvelope {
        seq: 0,
        payload: Some(pb::control_envelope::Payload::RequestKeyframe(
            pb::RequestKeyframe { window_id: 0 },
        )),
    });
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum HolePunchUpgradeOutcome {
    Upgraded,
    UdpDisabled,
    Failed,
}

#[allow(clippy::too_many_arguments)]
pub(crate) async fn run_client_holepunch_upgrade(
    punch_rx: &mut mpsc::Receiver<pb::HolePunchSignal>,
    sig_tx: mpsc::Sender<Bytes>,
    client_identity: DeviceIdentity,
    session_key: [u8; 32],
    direct_quic_slot: Arc<std::sync::RwLock<Option<DirectQuicUpgradeHandle>>>,
    ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
    vid_out_tx: mpsc::Sender<VideoFrame>,
    aud_out_tx: mpsc::Sender<AudioFrame>,
    ctrl_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
    host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: DiagWaiterMap,
) -> HolePunchUpgradeOutcome {
    if try_client_p2p_stages_1_and_2(
        punch_rx,
        sig_tx.clone(),
        session_key,
        Arc::clone(&direct_quic_slot),
        ctrl_out_tx.clone(),
        vid_out_tx.clone(),
        aud_out_tx.clone(),
        ctrl_in_tx.clone(),
        Arc::clone(&host_diag),
        Arc::clone(&diag_waiters),
    )
    .await
    {
        return HolePunchUpgradeOutcome::Upgraded;
    }

    try_client_stage3_udp_relay(
        punch_rx,
        sig_tx,
        client_identity,
        direct_quic_slot,
        ctrl_out_tx,
        vid_out_tx,
        aud_out_tx,
        ctrl_in_tx,
        host_diag,
        diag_waiters,
    )
    .await
}

#[allow(clippy::too_many_arguments)]
async fn try_client_stage3_udp_relay(
    punch_rx: &mut mpsc::Receiver<pb::HolePunchSignal>,
    sig_tx: mpsc::Sender<Bytes>,
    client_identity: DeviceIdentity,
    direct_quic_slot: Arc<std::sync::RwLock<Option<DirectQuicUpgradeHandle>>>,
    ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
    vid_out_tx: mpsc::Sender<VideoFrame>,
    aud_out_tx: mpsc::Sender<AudioFrame>,
    ctrl_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
    host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: DiagWaiterMap,
) -> HolePunchUpgradeOutcome {
    let wan = client_identity.live_wan_config();
    if !wan.udp_relay_enabled || wan.udp_relay_port == 0 || wan.direct_only_no_relay {
        return HolePunchUpgradeOutcome::UdpDisabled;
    }
    if wan.relay_auth_token.trim().is_empty() {
        return HolePunchUpgradeOutcome::Failed;
    }
    let Some(relay_host) = crate::udp_relay::extract_relay_host(&wan.relay_url) else {
        return HolePunchUpgradeOutcome::Failed;
    };
    let Some(relay_addr) =
        crate::udp_relay::resolve_udp_relay_addr(&relay_host, wan.udp_relay_port).await
    else {
        return HolePunchUpgradeOutcome::Failed;
    };

    let nonce = (rand::random::<u64>() | 1).max(1);
    let session_id: [u8; 16] = rand::random();
    send_holepunch_signal(
        &sig_tx,
        pb::HolePunchSignal {
            kind: pb::hole_punch_signal::Kind::UdpRelayOffer as i32,
            stage: 3,
            session_nonce: nonce,
            udp_session_id: session_id.to_vec(),
            udp_relay_host: relay_host,
            udp_relay_port: wan.udp_relay_port as u32,
            ..Default::default()
        },
    )
    .await;

    let ready = match wait_for_udp_relay_ready(punch_rx, nonce, Duration::from_millis(3500)).await {
        UdpRelaySignalWait::Ready(sig) => sig,
        UdpRelaySignalWait::Disabled => return HolePunchUpgradeOutcome::UdpDisabled,
        UdpRelaySignalWait::AbortedOrTimeout => return HolePunchUpgradeOutcome::Failed,
    };

    let host_fp = Some(ready.cert_fingerprint.clone()).filter(|s| !s.is_empty());
    let udp_sock = match crate::udp_relay::UdpRelaySocket::bind_and_connect(
        relay_addr,
        session_id,
        crate::udp_relay::TUR1_ROLE_CLIENT,
        *client_identity.iroh_secret.public().as_bytes(),
        Arc::clone(&client_identity.live_wan),
    )
    .await
    {
        Ok(s) => s,
        Err(err) => {
            debug!(%err, "Client Stage 3 TUR1 UDP relay bind declined");
            let disabled = matches!(
                err,
                crate::udp_relay::UdpRelayBindError::DisabledByServer
                    | crate::udp_relay::UdpRelayBindError::DisabledLocally
            );
            send_holepunch_signal(
                &sig_tx,
                pb::HolePunchSignal {
                    kind: pb::hole_punch_signal::Kind::PunchAbort as i32,
                    stage: 3,
                    session_nonce: nonce,
                    nat_type: if disabled { "udp_disabled" } else { "" }.to_string(),
                    ..Default::default()
                },
            )
            .await;
            return if disabled {
                HolePunchUpgradeOutcome::UdpDisabled
            } else {
                HolePunchUpgradeOutcome::Failed
            };
        }
    };

    let Some(runtime) = quinn::default_runtime() else {
        udp_sock.shutdown();
        return HolePunchUpgradeOutcome::Failed;
    };
    let Ok(client_cfg) = quinn_client_config_udp_relay(host_fp) else {
        udp_sock.shutdown();
        return HolePunchUpgradeOutcome::Failed;
    };
    let Ok(mut ep) = Endpoint::new_with_abstract_socket(
        EndpointConfig::default(),
        None,
        udp_sock.clone(),
        runtime,
    ) else {
        udp_sock.shutdown();
        return HolePunchUpgradeOutcome::Failed;
    };
    ep.set_default_client_config(client_cfg);

    let connected = async {
        let connecting = ep.connect(relay_addr, "openuu.local").ok()?;
        let conn = tokio::time::timeout(Duration::from_secs(4), connecting)
            .await
            .ok()?
            .ok()?;
        let (mut ctrl_tx, ctrl_rx) = tokio::time::timeout(Duration::from_secs(3), conn.open_bi())
            .await
            .ok()?
            .ok()?;
        ctrl_tx.write_all(&[0x01]).await.ok()?;
        Some((conn, ctrl_tx, ctrl_rx))
    }
    .await;

    let Some((conn, ctrl_tx, ctrl_rx)) = connected else {
        let disabled = udp_sock.was_disabled_by_server();
        udp_sock.shutdown();
        ep.close(0u32.into(), b"udp relay connect failed");
        return if disabled {
            HolePunchUpgradeOutcome::UdpDisabled
        } else {
            HolePunchUpgradeOutcome::Failed
        };
    };

    let handle = DirectQuicUpgradeHandle::spawn_attached(
        ep,
        conn,
        ctrl_tx,
        ctrl_rx,
        3,
        Some(udp_sock),
        ctrl_out_tx,
        vid_out_tx,
        aud_out_tx,
        ctrl_in_tx,
        host_diag,
        diag_waiters,
    );
    info!(%relay_addr, "Client upgraded connection via Stage 3 TUR1 QUIC UDP Relay");
    if let Ok(mut g) = direct_quic_slot.write() {
        if let Some(old) = g.replace(handle) {
            old.shutdown();
        }
    }
    send_holepunch_signal(
        &sig_tx,
        pb::HolePunchSignal {
            kind: pb::hole_punch_signal::Kind::PunchAck as i32,
            stage: 3,
            session_nonce: nonce,
            ..Default::default()
        },
    )
    .await;
    HolePunchUpgradeOutcome::Upgraded
}

enum UdpRelaySignalWait {
    Ready(pb::HolePunchSignal),
    Disabled,
    AbortedOrTimeout,
}

async fn wait_for_udp_relay_ready(
    rx: &mut mpsc::Receiver<pb::HolePunchSignal>,
    want_nonce: u64,
    timeout_dur: Duration,
) -> UdpRelaySignalWait {
    let deadline = Instant::now() + timeout_dur;
    while Instant::now() < deadline {
        let rem = deadline.saturating_duration_since(Instant::now());
        match tokio::time::timeout(rem, rx.recv()).await {
            Ok(Some(sig)) if sig.session_nonce == want_nonce && sig.stage == 3 => {
                if sig.kind == pb::hole_punch_signal::Kind::UdpRelayReady as i32 {
                    return UdpRelaySignalWait::Ready(sig);
                }
                if sig.kind == pb::hole_punch_signal::Kind::PunchAbort as i32 {
                    return if sig.nat_type == "udp_disabled" {
                        UdpRelaySignalWait::Disabled
                    } else {
                        UdpRelaySignalWait::AbortedOrTimeout
                    };
                }
            }
            Ok(Some(_)) => continue,
            _ => break,
        }
    }
    UdpRelaySignalWait::AbortedOrTimeout
}

#[allow(clippy::too_many_arguments)]
async fn try_client_p2p_stages_1_and_2(
    punch_rx: &mut mpsc::Receiver<pb::HolePunchSignal>,
    sig_tx: mpsc::Sender<Bytes>,
    session_key: [u8; 32],
    direct_quic_slot: Arc<std::sync::RwLock<Option<DirectQuicUpgradeHandle>>>,
    ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
    vid_out_tx: mpsc::Sender<VideoFrame>,
    aud_out_tx: mpsc::Sender<AudioFrame>,
    ctrl_in_tx: mpsc::Sender<(Bytes, ControlRoute)>,
    host_diag: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    diag_waiters: DiagWaiterMap,
) -> bool {
    let nonce = (rand::random::<u64>() | 1).max(1);
    let sock_v6 = match detect_primary_outbound_ipv6() {
        Some(v6) => UdpSocket::bind(SocketAddr::new(IpAddr::V6(v6), 0)).await.ok(),
        None => None,
    };
    let v6_addrs: Vec<String> = sock_v6
        .as_ref()
        .and_then(|s| s.local_addr().ok())
        .map(|sa| vec![sa.to_string()])
        .unwrap_or_default();

    let sock_v4 = UdpSocket::bind("0.0.0.0:0").await.ok();
    let (v4_addrs_raw, client_nat) = if let Some(ref s4) = sock_v4 {
        probe_stun_on_existing_socket(s4).await
    } else {
        (Vec::new(), "unknown".to_string())
    };
    let v4_addrs: Vec<String> = v4_addrs_raw.iter().map(ToString::to_string).collect();

    if v6_addrs.is_empty() && v4_addrs.is_empty() {
        return false;
    }

    send_holepunch_signal(
        &sig_tx,
        pb::HolePunchSignal {
            kind: pb::hole_punch_signal::Kind::PunchOffer as i32,
            stage: 1,
            session_nonce: nonce,
            nat_type: client_nat.clone(),
            cert_fingerprint: String::new(),
            ipv6_addrs: v6_addrs,
            ipv4_addrs: v4_addrs.clone(),
            start_delay_ms: 0,
            spray_port_count: 0,
            ..Default::default()
        },
    )
    .await;

    let ready_1 = wait_for_punch_ready(punch_rx, 1, nonce, Duration::from_secs(2)).await;
    let Some(ready_1) = ready_1 else {
        return false;
    };

    let host_fp = Some(ready_1.cert_fingerprint.clone()).filter(|s| !s.is_empty());
    let host_v6 = parse_socket_addrs(&ready_1.ipv6_addrs, true);
    let host_v4 = parse_socket_addrs(&ready_1.ipv4_addrs, false);
    let delay_ms = ready_1.start_delay_ms.min(120) as u64;
    if delay_ms > 0 {
        tokio::time::sleep(Duration::from_millis(delay_ms)).await;
    }

    // Stage 1 race: prefer v6, accept whichever punches first.
    let mut stage1_hit: Option<(UdpSocket, SocketAddr)> = None;
    let mut race = JoinSet::new();
    if let Some(s6) = sock_v6 {
        if !host_v6.is_empty() {
            race.spawn(async move {
                punch_single_socket_loop(
                    s6,
                    host_v6,
                    session_key,
                    nonce,
                    1,
                    Duration::from_millis(1150),
                    true,
                )
                .await
            });
        }
    }
    if let Some(s4) = sock_v4 {
        if !host_v4.is_empty() {
            race.spawn(async move {
                punch_single_socket_loop(
                    s4,
                    host_v4.clone(),
                    session_key,
                    nonce,
                    1,
                    Duration::from_millis(1150),
                    true,
                )
                .await
            });
        }
    }
    while let Some(joined) = race.join_next().await {
        if let Ok(Some(hit)) = joined {
            stage1_hit = Some(hit);
            race.abort_all();
            break;
        }
    }

    if let Some((win_sock, peer_sa)) = stage1_hit {
        tokio::time::sleep(Duration::from_millis(25)).await;
        if let Ok(handle) = connect_direct_quic_on_punched_socket(
            win_sock,
            peer_sa,
            host_fp.clone(),
            1,
            ctrl_out_tx.clone(),
            vid_out_tx.clone(),
            aud_out_tx.clone(),
            ctrl_in_tx.clone(),
            Arc::clone(&host_diag),
            Arc::clone(&diag_waiters),
        )
        .await
        {
            info!("Client upgraded connection via Stage 1 Direct QUIC Hole-Punch ({peer_sa})");
            if let Ok(mut g) = direct_quic_slot.write() {
                if let Some(old) = g.replace(handle) {
                    old.shutdown();
                }
            }
            send_holepunch_signal(
                &sig_tx,
                pb::HolePunchSignal {
                    kind: pb::hole_punch_signal::Kind::PunchAck as i32,
                    stage: 1,
                    session_nonce: nonce,
                    ..Default::default()
                },
            )
            .await;
            return true;
        }
    }

    // Stage 2 escalation: only if both sides have STUN public IPv4 and NOT both symmetric.
    if v4_addrs.is_empty()
        || ready_1.ipv4_addrs.is_empty()
        || (client_nat == "symmetric" && ready_1.nat_type == "symmetric")
    {
        send_holepunch_signal(
            &sig_tx,
            pb::HolePunchSignal {
                kind: pb::hole_punch_signal::Kind::PunchAbort as i32,
                stage: 1,
                session_nonce: nonce,
                ..Default::default()
            },
        )
        .await;
        return false;
    }

    send_holepunch_signal(
        &sig_tx,
        pb::HolePunchSignal {
            kind: pb::hole_punch_signal::Kind::PunchStage2Req as i32,
            stage: 2,
            session_nonce: nonce,
            nat_type: client_nat.clone(),
            cert_fingerprint: String::new(),
            ipv6_addrs: Vec::new(),
            ipv4_addrs: v4_addrs,
            start_delay_ms: 0,
            spray_port_count: STAGE2_SPRAY_PORTS as u32,
            ..Default::default()
        },
    )
    .await;

    let Some(ready_2) = wait_for_punch_ready(punch_rx, 2, nonce, Duration::from_secs(2)).await
    else {
        return false;
    };
    let host_v4_2 = parse_socket_addrs(&ready_2.ipv4_addrs, false);
    if host_v4_2.is_empty() {
        return false;
    }
    let host_fp_2 = Some(ready_2.cert_fingerprint.clone())
        .filter(|s| !s.is_empty())
        .or(host_fp);

    let host_is_multi = client_nat == "cone" && ready_2.nat_type == "symmetric";
    let stage2_hit = if !host_is_multi {
        run_stage2_multi_socket_punch(
            STAGE2_MULTI_SOCKETS,
            host_v4_2,
            session_key,
            nonce,
            Duration::from_millis(3200),
        )
        .await
    } else {
        let Ok(single_sock) = UdpSocket::bind("0.0.0.0:0").await else {
            return false;
        };
        let Some(host_pub_ip) = host_v4_2.iter().find_map(|sa| match sa.ip() {
            IpAddr::V4(v4) => Some(v4),
            IpAddr::V6(_) => None,
        }) else {
            return false;
        };
        tokio::time::sleep(Duration::from_millis(95)).await;
        let seeds: Vec<u16> = host_v4_2.iter().map(|sa| sa.port()).collect();
        run_stage2_port_spray_punch(
            single_sock,
            host_pub_ip,
            seeds,
            STAGE2_SPRAY_PORTS,
            session_key,
            nonce,
            Duration::from_millis(3200),
        )
        .await
    };

    if let Some((win_sock, peer_sa)) = stage2_hit {
        tokio::time::sleep(Duration::from_millis(25)).await;
        if let Ok(handle) = connect_direct_quic_on_punched_socket(
            win_sock,
            peer_sa,
            host_fp_2,
            2,
            ctrl_out_tx,
            vid_out_tx,
            aud_out_tx,
            ctrl_in_tx,
            host_diag,
            diag_waiters,
        )
        .await
        {
            info!("Client upgraded connection via Stage 2 Birthday Direct QUIC ({peer_sa})");
            if let Ok(mut g) = direct_quic_slot.write() {
                if let Some(old) = g.replace(handle) {
                    old.shutdown();
                }
            }
            send_holepunch_signal(
                &sig_tx,
                pb::HolePunchSignal {
                    kind: pb::hole_punch_signal::Kind::PunchAck as i32,
                    stage: 2,
                    session_nonce: nonce,
                    ..Default::default()
                },
            )
            .await;
            return true;
        }
    }

    send_holepunch_signal(
        &sig_tx,
        pb::HolePunchSignal {
            kind: pb::hole_punch_signal::Kind::PunchAbort as i32,
            stage: 2,
            session_nonce: nonce,
            ..Default::default()
        },
    )
    .await;
    false
}

async fn wait_for_punch_ready(
    rx: &mut mpsc::Receiver<pb::HolePunchSignal>,
    want_stage: u32,
    want_nonce: u64,
    timeout_dur: Duration,
) -> Option<pb::HolePunchSignal> {
    let deadline = Instant::now() + timeout_dur;
    while Instant::now() < deadline {
        let rem = deadline.saturating_duration_since(Instant::now());
        match tokio::time::timeout(rem, rx.recv()).await {
            Ok(Some(sig)) => {
                if sig.session_nonce == want_nonce
                    && sig.stage == want_stage
                    && sig.kind == pb::hole_punch_signal::Kind::PunchReady as i32
                {
                    return Some(sig);
                }
            }
            _ => break,
        }
    }
    None
}

// ============================================================================
// Standalone Zero-Relay-Bandwidth P2P Hole-Punching via Coord Rendezvous
// ============================================================================

pub(crate) fn derive_coord_punch_key(
    host_ep: &str,
    client_ep: &str,
    nonce_hex: &str,
) -> ([u8; 32], u64) {
    let h = host_ep.trim().to_ascii_lowercase();
    let c = client_ep.trim().to_ascii_lowercase();
    let n = nonce_hex.trim().to_ascii_lowercase();
    let mut hasher = Sha256::new();
    hasher.update(b"openuu-coord-punch-v1:");
    hasher.update(h.as_bytes());
    hasher.update(b":");
    hasher.update(c.as_bytes());
    hasher.update(b":");
    hasher.update(n.as_bytes());
    let digest = hasher.finalize();
    let mut key = [0u8; 32];
    key.copy_from_slice(&digest);
    let prefix = n.get(..16).unwrap_or(n.as_str());
    let nonce_u64 = u64::from_str_radix(prefix, 16).unwrap_or(1).max(1);
    (key, nonce_u64)
}

async fn connect_standalone_quinn_on_punched_socket(
    sock: UdpSocket,
    peer_addr: SocketAddr,
    expected_cert_fingerprint: Option<String>,
    target_endpoint_id: String,
) -> Result<PendingClientTransport> {
    drain_udp_rx_nonblocking(&sock);
    let std_sock = sock
        .into_std()
        .map_err(|e| OpenUUError::Wan(format!("into_std punched socket failed: {e}")))?;
    let _ = std_sock.set_nonblocking(true);
    let is_v6 = std_sock
        .local_addr()
        .map(|a| a.is_ipv6())
        .unwrap_or(peer_addr.is_ipv6());
    crate::transport::configure_low_latency_udp_socket(
        &socket2::SockRef::from(&std_sock),
        is_v6,
        true,
    );
    let runtime = quinn::default_runtime()
        .ok_or_else(|| OpenUUError::Protocol("no async runtime for coord punch quinn".into()))?;
    let client_cfg = quinn_client_config_pinned(expected_cert_fingerprint.clone(), peer_addr.ip())?;
    let mut ep = Endpoint::new(EndpointConfig::default(), None, std_sock, runtime)
        .map_err(|e| OpenUUError::Wan(format!("coord punch quinn client endpoint failed: {e}")))?;
    ep.set_default_client_config(client_cfg);

    let conn = tokio::time::timeout(
        Duration::from_secs(4),
        ep.connect(peer_addr, "openuu.local")?,
    )
    .await
    .map_err(|_| OpenUUError::Wan("coord punch quinn connect timeout".into()))??;

    Ok(PendingClientTransport::from_quinn(
        conn,
        expected_cert_fingerprint,
        Some(target_endpoint_id),
    ))
}

async fn accept_standalone_quinn_on_punched_sockets(
    host_identity: &DeviceIdentity,
    winners: Vec<(UdpSocket, SocketAddr)>,
) -> Result<Connection> {
    let mut accept_set: JoinSet<Option<(Endpoint, Connection)>> = JoinSet::new();
    let mut spawned_endpoints: Vec<Endpoint> = Vec::with_capacity(winners.len());

    for (sock, peer_sa) in winners {
        drain_udp_rx_nonblocking(&sock);
        let Ok(std_sock) = sock.into_std() else {
            continue;
        };
        let _ = std_sock.set_nonblocking(true);
        let is_v6 = std_sock
            .local_addr()
            .map(|a| a.is_ipv6())
            .unwrap_or(peer_sa.is_ipv6());
        crate::transport::configure_low_latency_udp_socket(
            &socket2::SockRef::from(&std_sock),
            is_v6,
            true,
        );
        let Some(runtime) = quinn::default_runtime() else {
            continue;
        };
        let Ok(server_cfg) = quinn_server_config_for_identity(host_identity, peer_sa.ip()) else {
            continue;
        };
        let Ok(ep) = Endpoint::new(EndpointConfig::default(), Some(server_cfg), std_sock, runtime)
        else {
            continue;
        };
        spawned_endpoints.push(ep.clone());
        accept_set.spawn(async move {
            let incoming = tokio::time::timeout(Duration::from_secs(4), ep.accept())
                .await
                .ok()??;
            let conn = tokio::time::timeout(Duration::from_secs(4), incoming)
                .await
                .ok()?
                .ok()?;
            Some((ep, conn))
        });
    }

    while let Some(joined) = accept_set.join_next().await {
        if let Ok(Some((win_ep, conn))) = joined {
            accept_set.abort_all();
            for other in spawned_endpoints {
                if other.local_addr().ok() != win_ep.local_addr().ok() {
                    other.close(0u32.into(), b"another punched path won");
                }
            }
            return Ok(conn);
        }
    }

    for other in spawned_endpoints {
        other.close(0u32.into(), b"coord punch accept timed out");
    }
    Err(OpenUUError::Wan("coord punched quic accept timed out".into()))
}

pub(crate) enum CoordPunchClientOutcome {
    Connected {
        transport: PendingClientTransport,
        stage: u8,
        local_nat: String,
        remote_nat: String,
    },
    Failed {
        local_nat: String,
        remote_nat: String,
        host_listening: bool,
        reason: String,
    },
}

/// Client-side standalone P2P hole-punching signaled exclusively through `coord` (zero relay media).
/// Runs Stage 1 (IPv6 + Cone IPv4 simultaneous open) and escalates to Stage 2 (96x384 Birthday Attack)
/// when one side is behind Symmetric NAT and the other behind Cone NAT.
#[allow(clippy::too_many_arguments)]
pub(crate) async fn punch_direct_quic_via_coord_client<F>(
    coord_url: &str,
    allow_insecure_tls: bool,
    client_identity: &DeviceIdentity,
    target_endpoint_id: &str,
    expected_cert_fingerprint: Option<String>,
    fallback_remote_nat: &str,
    mut on_stage: F,
) -> CoordPunchClientOutcome
where
    F: FnMut(&str, &str, &str),
{
    let target_ep = target_endpoint_id.trim().to_ascii_lowercase();
    if coord_url.trim().is_empty() || target_ep.len() != 64 {
        return CoordPunchClientOutcome::Failed {
            local_nat: "unknown".to_string(),
            remote_nat: fallback_remote_nat.to_string(),
            host_listening: false,
            reason: "coord_url or target_endpoint_id unavailable".to_string(),
        };
    }

    // Bind Stage 1 sockets and probe live STUN external IPv4 mapping on the exact socket.
    let sock_v6 = match detect_primary_outbound_ipv6() {
        Some(v6) => UdpSocket::bind(SocketAddr::new(IpAddr::V6(v6), 0)).await.ok(),
        None => None,
    };
    let sock_v4 = UdpSocket::bind("0.0.0.0:0").await.ok();
    let (v4_addrs_raw, client_nat) = if let Some(ref s4) = sock_v4 {
        probe_stun_on_existing_socket(s4).await
    } else {
        (Vec::new(), "udp_blocked".to_string())
    };

    let mut stage1_candidates: Vec<String> = Vec::new();
    if let Some(sa) = sock_v6.as_ref().and_then(|s| s.local_addr().ok()) {
        stage1_candidates.push(sa.to_string());
    }
    for sa in &v4_addrs_raw {
        let s = sa.to_string();
        if !stage1_candidates.contains(&s) {
            stage1_candidates.push(s);
        }
    }
    if stage1_candidates.is_empty() {
        return CoordPunchClientOutcome::Failed {
            local_nat: if client_nat == "unknown" {
                "udp_blocked".to_string()
            } else {
                client_nat
            },
            remote_nat: fallback_remote_nat.to_string(),
            host_listening: false,
            reason: "no local UDP/IPv6 punch candidates".to_string(),
        };
    }

    let nonce_u64 = (rand::random::<u64>() | 1).max(1);
    let nonce_hex = format!("{nonce_u64:016x}");
    let (session_key, session_nonce) =
        derive_coord_punch_key(&target_ep, &client_identity.endpoint_id_str(), &nonce_hex);

    on_stage(&client_nat, fallback_remote_nat, "stage1_offer");

    let offer_resp = match coord_punch_offer(
        coord_url,
        allow_insecure_tls,
        client_identity,
        &target_ep,
        1,
        &nonce_hex,
        &client_nat,
        &stage1_candidates,
    )
    .await
    {
        Ok(r) if r.ok && !r.offer_id.is_empty() => r,
        Ok(_) => {
            return CoordPunchClientOutcome::Failed {
                local_nat: client_nat,
                remote_nat: fallback_remote_nat.to_string(),
                host_listening: false,
                reason: "coord punch offer rejected".to_string(),
            };
        }
        Err(e) => {
            return CoordPunchClientOutcome::Failed {
                local_nat: client_nat,
                remote_nat: fallback_remote_nat.to_string(),
                host_listening: false,
                reason: format!("coord punch offer error: {e}"),
            };
        }
    };

    let wait_ms = if offer_resp.host_listening { 4_000 } else { 1_400 };
    let answer_1 = match coord_punch_wait_answer(
        coord_url,
        allow_insecure_tls,
        client_identity,
        &offer_resp.offer_id,
        wait_ms,
    )
    .await
    {
        Ok(Some(ans)) => ans,
        Ok(None) => {
            return CoordPunchClientOutcome::Failed {
                local_nat: client_nat,
                remote_nat: fallback_remote_nat.to_string(),
                host_listening: offer_resp.host_listening,
                reason: if offer_resp.host_listening {
                    "host did not answer punch offer in time".to_string()
                } else {
                    "host is not listening for coord punch".to_string()
                },
            };
        }
        Err(e) => {
            return CoordPunchClientOutcome::Failed {
                local_nat: client_nat,
                remote_nat: fallback_remote_nat.to_string(),
                host_listening: offer_resp.host_listening,
                reason: format!("coord punch answer error: {e}"),
            };
        }
    };

    let remote_nat = if answer_1.nat_type.is_empty() || answer_1.nat_type == "unknown" {
        fallback_remote_nat.to_string()
    } else {
        answer_1.nat_type.clone()
    };
    let pinned_fp = expected_cert_fingerprint
        .clone()
        .filter(|s| !s.is_empty())
        .or_else(|| Some(answer_1.cert_fingerprint.clone()).filter(|s| !s.is_empty()));

    let host_v6 = parse_socket_addrs(&answer_1.candidates, true);
    let host_v4 = parse_socket_addrs(&answer_1.candidates, false);
    let delay_ms = answer_1.start_delay_ms.min(120) as u64;
    on_stage(&client_nat, &remote_nat, "stage1_punch");
    if delay_ms > 0 {
        tokio::time::sleep(Duration::from_millis(delay_ms)).await;
    }

    let mut stage1_hit: Option<(UdpSocket, SocketAddr)> = None;
    let mut race = JoinSet::new();
    if let Some(s6) = sock_v6 {
        if !host_v6.is_empty() {
            race.spawn(async move {
                punch_single_socket_loop(
                    s6,
                    host_v6,
                    session_key,
                    session_nonce,
                    1,
                    Duration::from_millis(1500),
                    true,
                )
                .await
            });
        }
    }
    if let Some(s4) = sock_v4 {
        if !host_v4.is_empty() {
            race.spawn(async move {
                punch_single_socket_loop(
                    s4,
                    host_v4,
                    session_key,
                    session_nonce,
                    1,
                    Duration::from_millis(1500),
                    true,
                )
                .await
            });
        }
    }
    while let Some(joined) = race.join_next().await {
        if let Ok(Some(hit)) = joined {
            stage1_hit = Some(hit);
            race.abort_all();
            break;
        }
    }

    if let Some((win_sock, peer_sa)) = stage1_hit {
        tokio::time::sleep(Duration::from_millis(25)).await;
        if let Ok(transport) = connect_standalone_quinn_on_punched_socket(
            win_sock,
            peer_sa,
            pinned_fp.clone(),
            target_ep.clone(),
        )
        .await
        {
            info!("Client established standalone Coord Stage 1 Direct QUIC P2P ({peer_sa})");
            return CoordPunchClientOutcome::Connected {
                transport,
                stage: 1,
                local_nat: client_nat,
                remote_nat,
            };
        }
    }

    // Stage 2 Birthday Attack escalation: only when both sides have public IPv4 and NOT both symmetric.
    let v4_strs: Vec<String> = v4_addrs_raw.iter().map(ToString::to_string).collect();
    let host_has_v4 = answer_1
        .candidates
        .iter()
        .any(|s| s.parse::<SocketAddr>().is_ok_and(|sa| sa.is_ipv4()));
    if v4_strs.is_empty()
        || !host_has_v4
        || (client_nat == "symmetric" && remote_nat == "symmetric")
    {
        return CoordPunchClientOutcome::Failed {
            local_nat: client_nat,
            remote_nat,
            host_listening: true,
            reason: "stage1 direct punch failed".to_string(),
        };
    }

    let nonce2_u64 = (rand::random::<u64>() | 1).max(1);
    let nonce2_hex = format!("{nonce2_u64:016x}");
    let (key2, nonce2) =
        derive_coord_punch_key(&target_ep, &client_identity.endpoint_id_str(), &nonce2_hex);
    on_stage(&client_nat, &remote_nat, "stage2_birthday");

    let Ok(offer2) = coord_punch_offer(
        coord_url,
        allow_insecure_tls,
        client_identity,
        &target_ep,
        2,
        &nonce2_hex,
        &client_nat,
        &v4_strs,
    )
    .await
    else {
        return CoordPunchClientOutcome::Failed {
            local_nat: client_nat,
            remote_nat,
            host_listening: true,
            reason: "stage2 offer failed".to_string(),
        };
    };
    let Ok(Some(answer_2)) = coord_punch_wait_answer(
        coord_url,
        allow_insecure_tls,
        client_identity,
        &offer2.offer_id,
        3_500,
    )
    .await
    else {
        return CoordPunchClientOutcome::Failed {
            local_nat: client_nat,
            remote_nat,
            host_listening: true,
            reason: "stage2 answer timeout".to_string(),
        };
    };

    let host_v4_2 = parse_socket_addrs(&answer_2.candidates, false);
    if host_v4_2.is_empty() {
        return CoordPunchClientOutcome::Failed {
            local_nat: client_nat,
            remote_nat,
            host_listening: true,
            reason: "stage2 host had no ipv4 candidates".to_string(),
        };
    }
    let pinned_fp_2 = pinned_fp.or_else(|| {
        Some(answer_2.cert_fingerprint.clone()).filter(|s| !s.is_empty())
    });

    let host_is_multi = client_nat == "cone" && answer_2.nat_type == "symmetric";
    let stage2_hit = if !host_is_multi {
        run_stage2_multi_socket_punch(
            STAGE2_MULTI_SOCKETS,
            host_v4_2,
            key2,
            nonce2,
            Duration::from_millis(3200),
        )
        .await
    } else if let Ok(single_sock) = UdpSocket::bind("0.0.0.0:0").await {
        if let Some(host_pub_ip) = host_v4_2.iter().find_map(|sa| match sa.ip() {
            IpAddr::V4(v4) => Some(v4),
            IpAddr::V6(_) => None,
        }) {
            tokio::time::sleep(Duration::from_millis(95)).await;
            let seeds: Vec<u16> = host_v4_2.iter().map(|sa| sa.port()).collect();
            run_stage2_port_spray_punch(
                single_sock,
                host_pub_ip,
                seeds,
                STAGE2_SPRAY_PORTS,
                key2,
                nonce2,
                Duration::from_millis(3200),
            )
            .await
        } else {
            None
        }
    } else {
        None
    };

    if let Some((win_sock, peer_sa)) = stage2_hit {
        tokio::time::sleep(Duration::from_millis(25)).await;
        if let Ok(transport) = connect_standalone_quinn_on_punched_socket(
            win_sock,
            peer_sa,
            pinned_fp_2,
            target_ep,
        )
        .await
        {
            info!("Client established standalone Coord Stage 2 Birthday Direct QUIC P2P ({peer_sa})");
            return CoordPunchClientOutcome::Connected {
                transport,
                stage: 2,
                local_nat: client_nat,
                remote_nat,
            };
        }
    }

    CoordPunchClientOutcome::Failed {
        local_nat: client_nat,
        remote_nat,
        host_listening: true,
        reason: "stage1 and stage2 direct punch failed".to_string(),
    }
}

/// Host-side standalone P2P hole-punch handler invoked when `coord_punch_poll` receives an offer.
/// Returns the accepted Direct `quinn::Connection` ready for standard `accept_quinn_connection_handshake`.
pub(crate) async fn punch_direct_quic_via_coord_host(
    coord_url: &str,
    allow_insecure_tls: bool,
    host_identity: &DeviceIdentity,
    offer: CoordPunchOfferItem,
) -> Result<Connection> {
    let (session_key, session_nonce) = derive_coord_punch_key(
        &host_identity.endpoint_id_str(),
        &offer.client_endpoint_id,
        &offer.nonce,
    );

    if offer.stage == 1 {
        let peer_v6 = parse_socket_addrs(&offer.candidates, true);
        let peer_v4 = parse_socket_addrs(&offer.candidates, false);
        let sock_v6 = match detect_primary_outbound_ipv6() {
            Some(v6) => UdpSocket::bind(SocketAddr::new(IpAddr::V6(v6), 0)).await.ok(),
            None => None,
        };
        let sock_v4 = UdpSocket::bind("0.0.0.0:0").await.ok();
        let (v4_addrs_raw, host_nat) = if let Some(ref s4) = sock_v4 {
            probe_stun_on_existing_socket(s4).await
        } else {
            (Vec::new(), "unknown".to_string())
        };
        let mut host_candidates: Vec<String> = Vec::new();
        if let Some(sa) = sock_v6.as_ref().and_then(|s| s.local_addr().ok()) {
            host_candidates.push(sa.to_string());
        }
        for sa in &v4_addrs_raw {
            let s = sa.to_string();
            if !host_candidates.contains(&s) {
                host_candidates.push(s);
            }
        }
        if host_candidates.is_empty() {
            return Err(OpenUUError::Wan("host has no UDP/IPv6 candidates for punch".into()));
        }

        coord_punch_answer(
            coord_url,
            allow_insecure_tls,
            host_identity,
            &offer.offer_id,
            1,
            &host_nat,
            &host_identity.cert_fingerprint,
            &host_candidates,
            40,
        )
        .await?;

        tokio::time::sleep(Duration::from_millis(40)).await;

        let (hit_v6, hit_v4) = tokio::join!(
            async {
                match sock_v6 {
                    Some(s) if !peer_v6.is_empty() => {
                        punch_single_socket_loop(
                            s,
                            peer_v6,
                            session_key,
                            session_nonce,
                            1,
                            Duration::from_millis(1600),
                            true,
                        )
                        .await
                    }
                    _ => None,
                }
            },
            async {
                match sock_v4 {
                    Some(s) if !peer_v4.is_empty() => {
                        punch_single_socket_loop(
                            s,
                            peer_v4,
                            session_key,
                            session_nonce,
                            1,
                            Duration::from_millis(1600),
                            true,
                        )
                        .await
                    }
                    _ => None,
                }
            }
        );

        let mut winners = Vec::new();
        if let Some(w) = hit_v6 {
            winners.push(w);
        }
        if let Some(w) = hit_v4 {
            winners.push(w);
        }
        if winners.is_empty() {
            return Err(OpenUUError::Wan("host coord stage1 punch timed out".into()));
        }
        return accept_standalone_quinn_on_punched_sockets(host_identity, winners).await;
    }

    if offer.stage == 2 {
        let peer_v4 = parse_socket_addrs(&offer.candidates, false);
        if peer_v4.is_empty() {
            return Err(OpenUUError::Wan("stage2 offer missing ipv4 candidates".into()));
        }
        let single_sock = UdpSocket::bind("0.0.0.0:0")
            .await
            .map_err(|e| OpenUUError::Wan(format!("stage2 bind failed: {e}")))?;
        let (host_v4_addrs, host_nat) = probe_stun_on_existing_socket(&single_sock).await;
        let host_v4_strs: Vec<String> = host_v4_addrs.iter().map(ToString::to_string).collect();
        if host_v4_strs.is_empty() {
            return Err(OpenUUError::Wan("host stage2 stun returned no ipv4".into()));
        }

        let host_is_multi = offer.nat_type == "cone" && host_nat == "symmetric";
        coord_punch_answer(
            coord_url,
            allow_insecure_tls,
            host_identity,
            &offer.offer_id,
            2,
            &host_nat,
            &host_identity.cert_fingerprint,
            &host_v4_strs,
            85,
        )
        .await?;

        let hit = if host_is_multi {
            drop(single_sock);
            run_stage2_multi_socket_punch(
                STAGE2_MULTI_SOCKETS,
                peer_v4,
                session_key,
                session_nonce,
                Duration::from_millis(3200),
            )
            .await
        } else {
            tokio::time::sleep(Duration::from_millis(95)).await;
            let Some(peer_v4_ip) = peer_v4.iter().find_map(|sa| match sa.ip() {
                IpAddr::V4(v4) => Some(v4),
                IpAddr::V6(_) => None,
            }) else {
                return Err(OpenUUError::Wan("stage2 peer ipv4 missing".into()));
            };
            let seed_ports: Vec<u16> = peer_v4.iter().map(|sa| sa.port()).collect();
            run_stage2_port_spray_punch(
                single_sock,
                peer_v4_ip,
                seed_ports,
                STAGE2_SPRAY_PORTS,
                session_key,
                session_nonce,
                Duration::from_millis(3200),
            )
            .await
        };

        let Some((win_sock, peer_sa)) = hit else {
            return Err(OpenUUError::Wan("host coord stage2 punch timed out".into()));
        };
        return accept_standalone_quinn_on_punched_sockets(host_identity, vec![(win_sock, peer_sa)])
            .await;
    }

    Err(OpenUUError::Wan(format!("unsupported coord punch stage: {}", offer.stage)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use std::sync::RwLock;

    #[test]
    fn test_oup1_packet_hmac_roundtrip_and_tamper_rejection() {
        let key = [0x42u8; 32];
        let nonce = 0x1122_3344_5566_7788u64;
        let pkt = encode_oup1_packet(OUP1_FLAG_PROBE, 2, 7, nonce, &key);
        assert_eq!(verify_oup1_packet(&pkt, &key, nonce), Some((OUP1_FLAG_PROBE, 2, 7)));

        // Wrong key
        let wrong_key = [0x99u8; 32];
        assert_eq!(verify_oup1_packet(&pkt, &wrong_key, nonce), None);

        // Wrong nonce
        assert_eq!(verify_oup1_packet(&pkt, &key, nonce ^ 1), None);

        // Tampered stage byte
        let mut tampered_body = pkt;
        tampered_body[5] = 1;
        assert_eq!(verify_oup1_packet(&tampered_body, &key, nonce), None);

        // Tampered HMAC tag
        let mut tampered_tag = pkt;
        tampered_tag[31] ^= 0x01;
        assert_eq!(verify_oup1_packet(&tampered_tag, &key, nonce), None);

        // Wrong length
        assert_eq!(verify_oup1_packet(&pkt[..31], &key, nonce), None);
    }

    #[tokio::test]
    async fn test_stage1_simultaneous_udp_punch_and_quinn_handshake_loopback() {
        let host_id = DeviceIdentity::ephemeral("Host-Stage1").unwrap();
        let key = [0xABu8; 32];
        let nonce = 0xCAFE_BABE_1234_5678u64;

        let h_sock = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let c_sock = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let h_addr = h_sock.local_addr().unwrap();
        let c_addr = c_sock.local_addr().unwrap();

        let (h_res, c_res) = tokio::join!(
            punch_single_socket_loop(
                h_sock,
                vec![c_addr],
                key,
                nonce,
                1,
                Duration::from_millis(800),
                true,
            ),
            punch_single_socket_loop(
                c_sock,
                vec![h_addr],
                key,
                nonce,
                1,
                Duration::from_millis(800),
                true,
            ),
        );

        let (h_win, h_peer) = h_res.expect("host stage1 loopback punch should succeed");
        let (c_win, c_peer) = c_res.expect("client stage1 loopback punch should succeed");
        assert_eq!(h_peer, c_addr);
        assert_eq!(c_peer, h_addr);

        let (h_ctrl_tx, _h_ctrl_rx) = mpsc::channel(16);
        let (h_vid_tx, _h_vid_rx) = mpsc::channel(16);
        let (h_aud_tx, _h_aud_rx) = mpsc::channel(16);
        let (h_cin_tx, _h_cin_rx) = mpsc::channel(16);
        let h_diag = Arc::new(RwLock::new(HostDiagSnapshot::default()));
        let h_waiters: DiagWaiterMap = Arc::new(std::sync::Mutex::new(HashMap::new()));

        let (c_ctrl_tx, mut c_ctrl_rx) = mpsc::channel(16);
        let (c_vid_tx, _c_vid_rx) = mpsc::channel(16);
        let (c_aud_tx, _c_aud_rx) = mpsc::channel(16);
        let (c_cin_tx, _c_cin_rx) = mpsc::channel(16);
        let c_diag = Arc::new(RwLock::new(HostDiagSnapshot::default()));
        let c_waiters: DiagWaiterMap = Arc::new(std::sync::Mutex::new(HashMap::new()));

        let expected_fp = host_id.cert_fingerprint.clone();
        let (host_accept, client_connect) = tokio::join!(
            accept_direct_quic_on_punched_sockets(
                &host_id,
                vec![(h_win, h_peer, 1)],
                h_ctrl_tx,
                h_vid_tx,
                h_aud_tx,
                h_cin_tx,
                h_diag,
                h_waiters,
            ),
            async move {
                tokio::time::sleep(Duration::from_millis(20)).await;
                connect_direct_quic_on_punched_socket(
                    c_win,
                    c_peer,
                    Some(expected_fp),
                    1,
                    c_ctrl_tx,
                    c_vid_tx,
                    c_aud_tx,
                    c_cin_tx,
                    c_diag,
                    c_waiters,
                )
                .await
            }
        );

        let h_handle = host_accept.expect("host direct quinn accept should succeed");
        let c_handle = client_connect.expect("client direct quinn connect should succeed");
        assert!(h_handle.is_alive());
        assert!(c_handle.is_alive());
        assert_eq!(c_handle.link_telemetry().unwrap().mode, LinkMode::Lan);

        // Send a control envelope Host -> Client over the hot-swapped direct QUIC control stream!
        let ping_env = pb::ControlEnvelope {
            seq: 99,
            payload: Some(pb::control_envelope::Payload::Ping(pb::Ping {
                timestamp_us: 123456,
            })),
        };
        let framed = Bytes::from(encode_control(&ping_env).unwrap());
        assert!(h_handle.try_send_control(framed));
        let received = tokio::time::timeout(Duration::from_secs(2), c_ctrl_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(received.seq, 99);

        c_handle.shutdown();
        h_handle.shutdown();
    }

    #[tokio::test]
    async fn test_stage2_birthday_multisocket_punch_loopback() {
        let key = [0xCDu8; 32];
        let nonce = 0x55AA_55AA_9988_7766u64;

        let cone_sock = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let cone_addr = cone_sock.local_addr().unwrap();

        // Simulate multi-socket Symmetric peer & Cone sprayer where we extract one bound port
        // to make loopback CI deterministic while still exercising full multi-socket racing & spray.
        let mut sym_sockets: Vec<Arc<UdpSocket>> = Vec::with_capacity(16);
        let mut sym_ports: Vec<u16> = Vec::with_capacity(16);
        for _ in 0..16 {
            let s = UdpSocket::bind("127.0.0.1:0").await.unwrap();
            sym_ports.push(s.local_addr().unwrap().port());
            sym_sockets.push(Arc::new(s));
        }

        // Verify Multi-Socket helper directly with Cone peer hitting a known bound port
        let multi_target = cone_addr;
        let sym_hit_port = sym_ports[11];
        drop(sym_sockets); // Let run_stage2_multi_socket_punch bind its own sockets cleanly

        let sprayer_seed_ports = vec![sym_hit_port];
        // Direct functional test of run_stage2_multi_socket_punch + run_stage2_port_spray_punch
        // via a simple relay-free loopback handshake: bind M=16 and discover first hit when Cone replies to the observed port!
        let echo_sock = cone_sock;
        let (sym_res, cone_res) = tokio::join!(
            run_stage2_multi_socket_punch(
                16,
                vec![multi_target],
                key,
                nonce,
                Duration::from_millis(1200),
            ),
            async move {
                // Wait for any multi-socket PROBE from Sym, then trigger spray including its port!
                let mut buf = [0u8; 256];
                let (n, observed_sym_addr) =
                    tokio::time::timeout(Duration::from_millis(800), echo_sock.recv_from(&mut buf))
                        .await
                        .unwrap()
                        .unwrap();
                assert!(verify_oup1_packet(&buf[..n], &key, nonce).is_some());
                let mut seeds = sprayer_seed_ports;
                seeds.push(observed_sym_addr.port());
                run_stage2_port_spray_punch(
                    echo_sock,
                    Ipv4Addr::LOCALHOST,
                    seeds,
                    64,
                    key,
                    nonce,
                    Duration::from_millis(1200),
                )
                .await
            }
        );

        let (_sym_win, sym_peer) = sym_res.expect("stage2 multi-socket peer should win");
        let (_cone_win, cone_peer) = cone_res.expect("stage2 sprayer peer should receive ACK");
        assert_eq!(sym_peer, cone_addr);
        assert_eq!(cone_peer.ip(), IpAddr::V4(Ipv4Addr::LOCALHOST));
    }

    #[tokio::test]
    async fn test_standalone_coord_punched_quinn_full_hello_handshake_loopback() {
        let host_id = DeviceIdentity::ephemeral("Host-CoordPunch").unwrap();
        let client_id = DeviceIdentity::ephemeral("Client-CoordPunch").unwrap();
        let (key, nonce) = derive_coord_punch_key(
            &host_id.endpoint_id_str(),
            &client_id.endpoint_id_str(),
            "0123456789abcdef",
        );

        let h_sock = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let c_sock = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let h_addr = h_sock.local_addr().unwrap();
        let c_addr = c_sock.local_addr().unwrap();

        let (h_hit, c_hit) = tokio::join!(
            punch_single_socket_loop(h_sock, vec![c_addr], key, nonce, 1, Duration::from_millis(800), true),
            punch_single_socket_loop(c_sock, vec![h_addr], key, nonce, 1, Duration::from_millis(800), true),
        );
        let (h_win, h_peer) = h_hit.expect("host loopback punch hit");
        let (c_win, c_peer) = c_hit.expect("client loopback punch hit");

        let limiter = crate::wan::PinRateLimiter::default();
        let expected_fp = host_id.cert_fingerprint.clone();
        let host_ep = host_id.endpoint_id_str();

        let (host_res, client_res) = tokio::join!(
            async {
                let conn = accept_standalone_quinn_on_punched_sockets(&host_id, vec![(h_win, h_peer)])
                    .await
                    .expect("host accept punched quinn");
                crate::transport::accept_quinn_connection_handshake(conn, &host_id, Some("654321"), &limiter)
                    .await
                    .expect("host hello handshake")
            },
            async {
                tokio::time::sleep(Duration::from_millis(20)).await;
                let pending = connect_standalone_quinn_on_punched_socket(
                    c_win,
                    c_peer,
                    Some(expected_fp),
                    host_ep,
                )
                .await
                .expect("client punched quinn connect");
                pending
                    .handshake_with_options(&client_id, "654321", false)
                    .await
                    .expect("client hello handshake")
            }
        );

        let (h_sess, _h_ch, hello, _) = host_res;
        let (c_sess, _c_ch, ack, _, _) = client_res;
        assert_eq!(hello.device_name, "Client-CoordPunch");
        assert_eq!(ack.device_name, "Host-CoordPunch");
        assert_eq!(c_sess.link_telemetry().mode, LinkMode::Lan);
        c_sess.close();
        h_sess.close();
    }

    #[tokio::test]
    async fn direct_quic_control_writer_marks_dead_on_closed_peer() {
        let host_id = DeviceIdentity::ephemeral("Host-DirectDead").unwrap();
        let key = [0x99u8; 32];
        let nonce = 0x1122_3344_5566_7788u64;

        let h_sock = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let c_sock = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let h_addr = h_sock.local_addr().unwrap();
        let c_addr = c_sock.local_addr().unwrap();

        let (h_res, c_res) = tokio::join!(
            punch_single_socket_loop(
                h_sock,
                vec![c_addr],
                key,
                nonce,
                1,
                Duration::from_millis(800),
                true,
            ),
            punch_single_socket_loop(
                c_sock,
                vec![h_addr],
                key,
                nonce,
                1,
                Duration::from_millis(800),
                true,
            ),
        );
        let (h_win, h_peer) = h_res.expect("host punch");
        let (c_win, c_peer) = c_res.expect("client punch");

        let (h_ctrl_tx, _h_ctrl_rx) = mpsc::channel(8);
        let (h_vid_tx, _h_vid_rx) = mpsc::channel(8);
        let (h_aud_tx, _h_aud_rx) = mpsc::channel(8);
        let (h_in_tx, _h_in_rx) = mpsc::channel(8);
        let h_diag = Arc::new(RwLock::new(HostDiagSnapshot::default()));
        let h_waiters: DiagWaiterMap = Arc::new(std::sync::Mutex::new(HashMap::new()));

        let (c_ctrl_tx, _c_ctrl_rx) = mpsc::channel(8);
        let (c_vid_tx, _c_vid_rx) = mpsc::channel(8);
        let (c_aud_tx, _c_aud_rx) = mpsc::channel(8);
        let (c_in_tx, _c_in_rx) = mpsc::channel(8);
        let c_diag = Arc::new(RwLock::new(HostDiagSnapshot::default()));
        let c_waiters: DiagWaiterMap = Arc::new(std::sync::Mutex::new(HashMap::new()));

        let expected_fp = host_id.cert_fingerprint.clone();
        let (host_accept, client_connect) = tokio::join!(
            accept_direct_quic_on_punched_sockets(
                &host_id,
                vec![(h_win, h_peer, 1)],
                h_ctrl_tx,
                h_vid_tx,
                h_aud_tx,
                h_in_tx,
                h_diag,
                h_waiters,
            ),
            async move {
                tokio::time::sleep(Duration::from_millis(20)).await;
                connect_direct_quic_on_punched_socket(
                    c_win,
                    c_peer,
                    Some(expected_fp),
                    1,
                    c_ctrl_tx,
                    c_vid_tx,
                    c_aud_tx,
                    c_in_tx,
                    c_diag,
                    c_waiters,
                )
                .await
            }
        );

        let h_handle = host_accept.expect("host direct accept");
        let c_handle = client_connect.expect("client direct connect");
        assert!(h_handle.is_alive());
        c_handle.shutdown();

        let ping_env = pb::ControlEnvelope {
            seq: 1,
            payload: Some(pb::control_envelope::Payload::Ping(pb::Ping { timestamp_us: 1 })),
        };
        let framed = Bytes::from(encode_control(&ping_env).unwrap());
        let deadline = tokio::time::Instant::now() + Duration::from_secs(2);
        while tokio::time::Instant::now() < deadline && h_handle.is_alive() {
            let _ = h_handle.try_send_control(framed.clone());
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
        assert!(!h_handle.is_alive(), "direct handle must mark dead when peer closes");
        assert!(!h_handle.try_send_control(framed));
    }
}
