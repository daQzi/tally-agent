//! Stage 3 Single-Port UDP Relay (`TUR1`) client & host `quinn::AsyncUdpSocket` adapter.
//!
//! When P2P hole-punching (Stages 1 & 2) fails (e.g. symmetric-to-symmetric NAT), both Host
//! and Client bind an authenticated `TUR1` UDP relay session on the existing relay server's
//! UDP port (default `7842/udp`, multiplexed alongside `iroh` QAD) and run native single-layer
//! QUIC (`quinn`) directly over UDP — eliminating QUIC-in-TCP double congestion control and
//! head-of-line blocking while keeping the base `iroh-relay` HTTPS/443 tunnel alive as a
//! zero-drop fallback whenever UDP is blocked or disabled by ops (`hosted_udp_relay_enabled`).

use std::fmt;
use std::io::{self, IoSliceMut};
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::task::{Context, Poll, Waker};
use std::time::{Duration, Instant};

use quinn::udp::{RecvMeta, Transmit};
use quinn::{AsyncUdpSocket, TransportConfig, UdpPoller, VarInt};
use tokio::io::ReadBuf;
use tokio::net::UdpSocket;
use tokio::sync::Notify;
use tracing::{debug, info};

use crate::identity::WanConfig;
use crate::transport::configure_low_latency_udp_socket;
use crate::wan::parse_custom_relay_urls;

/// 4-byte wire magic with top two bits `00` (`0x08`) so it never collides with QUIC (`>= 0x40`)
/// or STUN (`0x00..=0x03`) sharing port `7842/udp`.
pub const TUR1_MAGIC: [u8; 4] = [0x08, b'T', b'U', b'R'];
pub const TUR1_BIND: u8 = 0x01;
pub const TUR1_BIND_ACK: u8 = 0x02;
pub const TUR1_BIND_DENIED: u8 = 0x03;
pub const TUR1_DATA: u8 = 0x04;
pub const TUR1_UNBIND: u8 = 0x05;

pub const TUR1_DENY_UDP_DISABLED: u8 = 1;
pub const TUR1_DENY_UNAUTHORIZED: u8 = 2;

pub const TUR1_ROLE_HOST: u8 = 0;
pub const TUR1_ROLE_CLIENT: u8 = 1;

pub const TUR1_DATA_HEADER_LEN: usize = 22;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UdpRelayBindError {
    DisabledLocally,
    DisabledByServer,
    Unauthorized,
    MissingCredentials,
    Timeout,
    Network(String),
}

impl fmt::Display for UdpRelayBindError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::DisabledLocally => write!(f, "udp relay disabled locally"),
            Self::DisabledByServer => write!(f, "udp relay disabled by server ops switch"),
            Self::Unauthorized => write!(f, "udp relay bind unauthorized"),
            Self::MissingCredentials => write!(f, "udp relay missing relay auth token"),
            Self::Timeout => write!(f, "udp relay bind timed out (UDP blocked or unsupported)"),
            Self::Network(msg) => write!(f, "udp relay network error: {msg}"),
        }
    }
}

/// Extracts the primary relay hostname/IP from a configured (possibly comma-separated) `relay_url`.
pub fn extract_relay_host(relay_url: &str) -> Option<String> {
    extract_all_relay_hosts(relay_url).into_iter().next()
}

/// Extracts all authorized relay hostnames/IPs from a configured (possibly comma-separated) `relay_url`.
pub fn extract_all_relay_hosts(relay_url: &str) -> Vec<String> {
    let mut hosts = Vec::new();
    for url in parse_custom_relay_urls(relay_url) {
        if let Ok(parsed) = reqwest::Url::parse(url.as_str()) {
            if let Some(h) = parsed.host_str() {
                let cleaned = h.trim_matches(['[', ']']).to_string();
                if !cleaned.is_empty() && !hosts.iter().any(|e: &String| e.eq_ignore_ascii_case(&cleaned)) {
                    hosts.push(cleaned);
                }
            }
        }
    }
    hosts
}

/// Resolves `(host, port)` to a UDP `SocketAddr`, strongly preferring IPv4 to match `tally-relay`.
pub async fn resolve_udp_relay_addr(host: &str, port: u16) -> Option<SocketAddr> {
    if host.trim().is_empty() || port == 0 {
        return None;
    }
    if let Ok(ip) = host.trim().parse::<IpAddr>() {
        return Some(SocketAddr::new(ip, port));
    }
    let resolved = tokio::time::timeout(
        Duration::from_secs(2),
        tokio::net::lookup_host((host.trim(), port)),
    )
    .await
    .ok()?
    .ok()?;
    let mut fallback_v6 = None;
    for sa in resolved {
        if sa.is_ipv4() {
            return Some(sa);
        }
        if fallback_v6.is_none() {
            fallback_v6 = Some(sa);
        }
    }
    fallback_v6
}

/// Single-layer QUIC-over-UDP relay transport profile:
/// - Fixed 1180-byte MTU (`1180 + 22B TUR1 = 1202B`) with PMTUD disabled to guarantee zero fragmentation.
/// - Bounded 512 KiB send window & 768 KiB stream window to prevent relay bufferbloat.
/// - 4s keepalive & 15s idle timeout for crisp NAT mapping retention and fast fallback on outage.
pub fn udp_relay_transport_config() -> Arc<TransportConfig> {
    let mut cfg = TransportConfig::default();
    cfg.keep_alive_interval(Some(Duration::from_secs(4)));
    cfg.max_idle_timeout(Some(Duration::from_secs(15).try_into().unwrap()));
    cfg.stream_receive_window(VarInt::from_u32(768 * 1024));
    cfg.receive_window(VarInt::from_u32(1536 * 1024));
    cfg.send_window(512 * 1024);
    cfg.initial_rtt(Duration::from_millis(35));
    cfg.initial_mtu(1180);
    cfg.min_mtu(1180);
    cfg.mtu_discovery_config(None);
    cfg.congestion_controller_factory(Arc::new(quinn::congestion::CubicConfig::default()));
    Arc::new(cfg)
}

pub fn encode_bind_packet(
    session_id: &[u8; 16],
    role: u8,
    endpoint_id_bytes: &[u8; 32],
    ticket: &str,
) -> Option<Vec<u8>> {
    let ticket_bytes = ticket.trim().as_bytes();
    if ticket_bytes.is_empty() || ticket_bytes.len() > 255 {
        return None;
    }
    let mut out = Vec::with_capacity(55 + ticket_bytes.len());
    out.extend_from_slice(&TUR1_MAGIC);
    out.push(TUR1_BIND);
    out.extend_from_slice(session_id);
    out.push(role);
    out.extend_from_slice(endpoint_id_bytes);
    out.push(ticket_bytes.len() as u8);
    out.extend_from_slice(ticket_bytes);
    Some(out)
}

pub fn encode_unbind_packet(session_id: &[u8; 16], role: u8) -> [u8; TUR1_DATA_HEADER_LEN] {
    let mut out = [0u8; TUR1_DATA_HEADER_LEN];
    out[0..4].copy_from_slice(&TUR1_MAGIC);
    out[4] = TUR1_UNBIND;
    out[5..21].copy_from_slice(session_id);
    out[21] = role;
    out
}

fn bind_client_udp_socket(relay_addr: SocketAddr) -> io::Result<UdpSocket> {
    let bind_addr = if relay_addr.is_ipv6() {
        SocketAddr::new(IpAddr::V6(Ipv6Addr::UNSPECIFIED), 0)
    } else {
        SocketAddr::new(IpAddr::V4(Ipv4Addr::UNSPECIFIED), 0)
    };
    let sock = socket2::Socket::new(
        socket2::Domain::for_address(bind_addr),
        socket2::Type::DGRAM,
        Some(socket2::Protocol::UDP),
    )?;
    sock.set_nonblocking(true)?;
    configure_low_latency_udp_socket(&socket2::SockRef::from(&sock), bind_addr.is_ipv6(), true);
    sock.bind(&bind_addr.into())?;
    let std_sock: std::net::UdpSocket = sock.into();
    UdpSocket::from_std(std_sock)
}

struct RelayUdpPoller {
    socket: Arc<UdpSocket>,
}

impl fmt::Debug for RelayUdpPoller {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("RelayUdpPoller")
    }
}

impl UdpPoller for RelayUdpPoller {
    fn poll_writable(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        self.socket.poll_send_ready(cx)
    }
}

/// `quinn::AsyncUdpSocket` implementation encapsulating QUIC packets inside `TUR1 DATA` frames
/// toward `tally-relay` and refreshing short-lived cloud tickets transparently in the background.
pub struct UdpRelaySocket {
    socket: Arc<UdpSocket>,
    local_addr: SocketAddr,
    relay_addr: SocketAddr,
    session_id: [u8; 16],
    role: u8,
    revoked: Arc<AtomicBool>,
    disabled_by_server: Arc<AtomicBool>,
    stop_keepalive: Arc<AtomicBool>,
    revoked_notify: Arc<Notify>,
    recv_waker: Arc<Mutex<Option<Waker>>>,
}

impl fmt::Debug for UdpRelaySocket {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("UdpRelaySocket")
            .field("local_addr", &self.local_addr)
            .field("relay_addr", &self.relay_addr)
            .field("role", &self.role)
            .finish()
    }
}

impl UdpRelaySocket {
    /// Performs the initial `TUR1 BIND` handshake against `relay_addr`, verifies `BIND_ACK`,
    /// and starts the periodic ticket refresh & ops-switch monitor task.
    pub async fn bind_and_connect(
        relay_addr: SocketAddr,
        session_id: [u8; 16],
        role: u8,
        endpoint_id_bytes: [u8; 32],
        live_wan: Arc<RwLock<WanConfig>>,
    ) -> std::result::Result<Arc<Self>, UdpRelayBindError> {
        let initial_wan = live_wan
            .read()
            .map(|g| g.clone())
            .map_err(|_| UdpRelayBindError::DisabledLocally)?;
        if !initial_wan.udp_relay_enabled
            || initial_wan.udp_relay_port == 0
            || initial_wan.direct_only_no_relay
        {
            return Err(UdpRelayBindError::DisabledLocally);
        }
        let bind_pkt = encode_bind_packet(
            &session_id,
            role,
            &endpoint_id_bytes,
            &initial_wan.relay_auth_token,
        )
        .ok_or(UdpRelayBindError::MissingCredentials)?;

        let sock = bind_client_udp_socket(relay_addr)
            .map_err(|e| UdpRelayBindError::Network(e.to_string()))?;
        let local_addr = sock
            .local_addr()
            .map_err(|e| UdpRelayBindError::Network(e.to_string()))?;

        // Retry BIND every 300ms up to 2.4s (8 probes), exiting immediately on BIND_ACK or BIND_DENIED.
        let mut buf = [0u8; 256];
        let mut acked = false;
        let mut ack_ttl_secs = 15u16;
        for attempt in 0..8 {
            if let Err(e) = sock.send_to(&bind_pkt, relay_addr).await {
                if attempt == 0 {
                    return Err(UdpRelayBindError::Network(e.to_string()));
                }
            }
            let step_deadline = Instant::now() + Duration::from_millis(300);
            while Instant::now() < step_deadline {
                let rem = step_deadline.saturating_duration_since(Instant::now());
                match tokio::time::timeout(rem, sock.recv_from(&mut buf)).await {
                    Ok(Ok((n, src))) => {
                        if src != relay_addr || n < TUR1_DATA_HEADER_LEN || buf[..4] != TUR1_MAGIC {
                            continue;
                        }
                        if buf[5..21] != session_id {
                            continue;
                        }
                        match buf[4] {
                            TUR1_BIND_ACK if n >= 24 && buf[21] == role => {
                                ack_ttl_secs = u16::from_be_bytes([buf[22], buf[23]]);
                                acked = true;
                                break;
                            }
                            TUR1_BIND_DENIED => {
                                let reason = buf[21];
                                return Err(if reason == TUR1_DENY_UDP_DISABLED {
                                    UdpRelayBindError::DisabledByServer
                                } else {
                                    UdpRelayBindError::Unauthorized
                                });
                            }
                            _ => {}
                        }
                    }
                    Ok(Err(_)) | Err(_) => break,
                }
            }
            if acked {
                break;
            }
        }

        if !acked {
            return Err(UdpRelayBindError::Timeout);
        }

        debug!(
            %relay_addr,
            role,
            ack_ttl_secs,
            "TUR1 UDP relay BIND acknowledged"
        );

        let socket = Arc::new(sock);
        let revoked = Arc::new(AtomicBool::new(false));
        let disabled_by_server = Arc::new(AtomicBool::new(false));
        let stop_keepalive = Arc::new(AtomicBool::new(false));
        let revoked_notify = Arc::new(Notify::new());
        let recv_waker = Arc::new(Mutex::new(None));

        let handle = Arc::new(Self {
            socket: Arc::clone(&socket),
            local_addr,
            relay_addr,
            session_id,
            role,
            revoked: Arc::clone(&revoked),
            disabled_by_server: Arc::clone(&disabled_by_server),
            stop_keepalive: Arc::clone(&stop_keepalive),
            revoked_notify: Arc::clone(&revoked_notify),
            recv_waker: Arc::clone(&recv_waker),
        });

        // Keepalive task: refreshes BIND with latest cloud ticket every 8s and reacts within 2s
        // if local lease disables UDP relay.
        let keep_sock = Arc::clone(&socket);
        let keep_revoked = Arc::clone(&revoked);
        let keep_disabled = Arc::clone(&disabled_by_server);
        let keep_stop = Arc::clone(&stop_keepalive);
        let keep_notify = Arc::clone(&revoked_notify);
        let keep_waker = Arc::clone(&recv_waker);
        let refresh_interval = Duration::from_secs(((ack_ttl_secs as u64) / 2).clamp(4, 8));
        tokio::spawn(async move {
            let mut last_bind = Instant::now();
            let mut tick = tokio::time::interval(Duration::from_secs(2));
            tick.tick().await;
            loop {
                tick.tick().await;
                if keep_stop.load(Ordering::Acquire) || keep_revoked.load(Ordering::Acquire) {
                    break;
                }
                let wan = match live_wan.read() {
                    Ok(g) => g.clone(),
                    Err(_) => break,
                };
                if !wan.udp_relay_enabled || wan.udp_relay_port == 0 || wan.direct_only_no_relay {
                    info!(%relay_addr, role, "Local relay lease disabled UDP relay; releasing TUR1 binding");
                    let unbind = encode_unbind_packet(&session_id, role);
                    let _ = keep_sock.send_to(&unbind, relay_addr).await;
                    keep_disabled.store(true, Ordering::Release);
                    keep_revoked.store(true, Ordering::Release);
                    keep_notify.notify_waiters();
                    if let Ok(mut w) = keep_waker.lock() {
                        if let Some(waker) = w.take() {
                            waker.wake();
                        }
                    }
                    break;
                }
                if last_bind.elapsed() >= refresh_interval {
                    if let Some(pkt) = encode_bind_packet(
                        &session_id,
                        role,
                        &endpoint_id_bytes,
                        &wan.relay_auth_token,
                    ) {
                        let _ = keep_sock.send_to(&pkt, relay_addr).await;
                        last_bind = Instant::now();
                    }
                }
            }
        });

        Ok(handle)
    }

    pub fn relay_addr(&self) -> SocketAddr {
        self.relay_addr
    }

    pub fn is_revoked(&self) -> bool {
        self.revoked.load(Ordering::Acquire)
    }

    pub fn was_disabled_by_server(&self) -> bool {
        self.disabled_by_server.load(Ordering::Acquire)
    }

    pub async fn wait_revoked(&self) {
        if self.is_revoked() {
            return;
        }
        self.revoked_notify.notified().await;
    }

    pub fn shutdown(&self) {
        if !self.stop_keepalive.swap(true, Ordering::AcqRel) {
            let unbind = encode_unbind_packet(&self.session_id, self.role);
            let _ = self.socket.try_send_to(&unbind, self.relay_addr);
        }
        self.revoked_notify.notify_waiters();
        if let Ok(mut w) = self.recv_waker.lock() {
            if let Some(waker) = w.take() {
                waker.wake();
            }
        }
    }
}

impl Drop for UdpRelaySocket {
    fn drop(&mut self) {
        if !self.stop_keepalive.swap(true, Ordering::AcqRel) {
            let unbind = encode_unbind_packet(&self.session_id, self.role);
            let _ = self.socket.try_send_to(&unbind, self.relay_addr);
        }
    }
}

impl AsyncUdpSocket for UdpRelaySocket {
    fn create_io_poller(self: Arc<Self>) -> Pin<Box<dyn UdpPoller>> {
        Box::pin(RelayUdpPoller {
            socket: Arc::clone(&self.socket),
        })
    }

    fn try_send(&self, transmit: &Transmit) -> io::Result<()> {
        if self.revoked.load(Ordering::Acquire) {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "udp relay revoked",
            ));
        }
        let payload = transmit.contents;
        let total = TUR1_DATA_HEADER_LEN + payload.len();
        let mut stack_buf = [0u8; 2048];
        if total <= stack_buf.len() {
            stack_buf[0..4].copy_from_slice(&TUR1_MAGIC);
            stack_buf[4] = TUR1_DATA;
            stack_buf[5..21].copy_from_slice(&self.session_id);
            stack_buf[21] = self.role;
            stack_buf[22..total].copy_from_slice(payload);
            self.socket.try_send_to(&stack_buf[..total], self.relay_addr)?;
            Ok(())
        } else {
            let mut heap_buf = Vec::with_capacity(total);
            heap_buf.extend_from_slice(&TUR1_MAGIC);
            heap_buf.push(TUR1_DATA);
            heap_buf.extend_from_slice(&self.session_id);
            heap_buf.push(self.role);
            heap_buf.extend_from_slice(payload);
            self.socket.try_send_to(&heap_buf, self.relay_addr)?;
            Ok(())
        }
    }

    fn poll_recv(
        &self,
        cx: &mut Context<'_>,
        bufs: &mut [IoSliceMut<'_>],
        meta: &mut [RecvMeta],
    ) -> Poll<io::Result<usize>> {
        if bufs.is_empty() || meta.is_empty() {
            return Poll::Ready(Ok(0));
        }
        if self.revoked.load(Ordering::Acquire) {
            return Poll::Ready(Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                "udp relay revoked",
            )));
        }
        if let Ok(mut w) = self.recv_waker.lock() {
            *w = Some(cx.waker().clone());
        }

        let mut raw = [0u8; 2048];
        loop {
            let mut read_buf = ReadBuf::new(&mut raw);
            match self.socket.poll_recv_from(cx, &mut read_buf) {
                Poll::Pending => return Poll::Pending,
                Poll::Ready(Err(e)) => return Poll::Ready(Err(e)),
                Poll::Ready(Ok(src)) => {
                    let pkt = read_buf.filled();
                    if src != self.relay_addr
                        || pkt.len() < TUR1_DATA_HEADER_LEN
                        || pkt[..4] != TUR1_MAGIC
                        || pkt[5..21] != self.session_id
                    {
                        continue;
                    }
                    match pkt[4] {
                        TUR1_DATA => {
                            let sender_role = pkt[21];
                            let payload = &pkt[TUR1_DATA_HEADER_LEN..];
                            if sender_role == self.role || payload.is_empty() {
                                continue;
                            }
                            let n = payload.len().min(bufs[0].len());
                            bufs[0][..n].copy_from_slice(&payload[..n]);
                            meta[0].addr = self.relay_addr;
                            meta[0].len = n;
                            meta[0].stride = n;
                            meta[0].ecn = None;
                            meta[0].dst_ip = None;
                            return Poll::Ready(Ok(1));
                        }
                        TUR1_BIND_DENIED => {
                            let reason = pkt[21];
                            if reason == TUR1_DENY_UDP_DISABLED {
                                self.disabled_by_server.store(true, Ordering::Release);
                            }
                            self.revoked.store(true, Ordering::Release);
                            self.revoked_notify.notify_waiters();
                            info!(
                                relay_addr = %self.relay_addr,
                                role = self.role,
                                reason,
                                "TUR1 UDP relay revoked mid-session by server; falling back to TCP relay"
                            );
                            return Poll::Ready(Err(io::Error::new(
                                io::ErrorKind::PermissionDenied,
                                format!("udp relay revoked: reason={reason}"),
                            )));
                        }
                        TUR1_BIND_ACK | _ => continue,
                    }
                }
            }
        }
    }

    fn local_addr(&self) -> io::Result<SocketAddr> {
        Ok(self.local_addr)
    }

    fn max_transmit_segments(&self) -> usize {
        1
    }

    fn max_receive_segments(&self) -> usize {
        1
    }

    fn may_fragment(&self) -> bool {
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::identity::DeviceIdentity;
    use crate::transport::{init_crypto, PinnedOrTofuVerifier};
    use crate::wan::ALPN_OPENUU;
    use quinn::crypto::rustls::{QuicClientConfig, QuicServerConfig};
    use std::collections::HashMap;
    use tokio::sync::oneshot;

    #[test]
    fn tur1_bind_and_unbind_wire_layout_matches_relay_server() {
        let sid = [0x5Au8; 16];
        let ep = [0x33u8; 32];
        let ticket = "a".repeat(43);
        let pkt = encode_bind_packet(&sid, TUR1_ROLE_CLIENT, &ep, &ticket).unwrap();
        assert_eq!(pkt.len(), 98);
        assert_eq!(&pkt[0..4], &TUR1_MAGIC);
        assert_eq!(pkt[4], TUR1_BIND);
        assert_eq!(&pkt[5..21], &sid);
        assert_eq!(pkt[21], TUR1_ROLE_CLIENT);
        assert_eq!(&pkt[22..54], &ep);
        assert_eq!(pkt[54], 43);
        assert_eq!(&pkt[55..98], ticket.as_bytes());

        let unbind = encode_unbind_packet(&sid, TUR1_ROLE_HOST);
        assert_eq!(&unbind[0..4], &TUR1_MAGIC);
        assert_eq!(unbind[4], TUR1_UNBIND);
        assert_eq!(&unbind[5..21], &sid);
        assert_eq!(unbind[21], TUR1_ROLE_HOST);
    }

    #[tokio::test]
    async fn bind_denied_fails_fast_without_waiting_full_timeout() {
        let relay = UdpSocket::bind("127.0.0.1:0").await.unwrap();
        let relay_addr = relay.local_addr().unwrap();
        let sid = [0x11u8; 16];
        let ep = [0x22u8; 32];

        let server_task = tokio::spawn(async move {
            let mut buf = [0u8; 256];
            let (n, src) = relay.recv_from(&mut buf).await.unwrap();
            assert_eq!(&buf[0..4], &TUR1_MAGIC);
            assert_eq!(buf[4], TUR1_BIND);
            assert_eq!(n, 98);
            let mut deny = [0u8; 22];
            deny[0..4].copy_from_slice(&TUR1_MAGIC);
            deny[4] = TUR1_BIND_DENIED;
            deny[5..21].copy_from_slice(&buf[5..21]);
            deny[21] = TUR1_DENY_UDP_DISABLED;
            relay.send_to(&deny, src).await.unwrap();
        });

        let mut wan = WanConfig::default();
        wan.relay_auth_token = "t".repeat(43);
        wan.udp_relay_enabled = true;
        wan.udp_relay_port = relay_addr.port();
        let started = Instant::now();
        let res = UdpRelaySocket::bind_and_connect(
            relay_addr,
            sid,
            TUR1_ROLE_CLIENT,
            ep,
            Arc::new(RwLock::new(wan)),
        )
        .await;
        assert_eq!(res.unwrap_err(), UdpRelayBindError::DisabledByServer);
        assert!(started.elapsed() < Duration::from_millis(250));
        server_task.await.unwrap();
    }

    #[tokio::test]
    async fn udp_relay_quinn_roundtrip_and_mid_session_disable_eviction() {
        init_crypto();
        let relay = Arc::new(UdpSocket::bind("127.0.0.1:0").await.unwrap());
        let relay_addr = relay.local_addr().unwrap();
        let (revoke_tx, mut revoke_rx) = oneshot::channel::<()>();

        // Loopback TUR1 UDP relay mock supporting BIND, DATA forwarding, and mid-session revocation.
        let relay_srv = Arc::clone(&relay);
        let relay_task = tokio::spawn(async move {
            let mut peers: HashMap<([u8; 16], u8), SocketAddr> = HashMap::new();
            let mut buf = [0u8; 2048];
            loop {
                tokio::select! {
                    _ = &mut revoke_rx => {
                        for ((sid, _role), addr) in peers.drain() {
                            let mut deny = [0u8; 22];
                            deny[0..4].copy_from_slice(&TUR1_MAGIC);
                            deny[4] = TUR1_BIND_DENIED;
                            deny[5..21].copy_from_slice(&sid);
                            deny[21] = TUR1_DENY_UDP_DISABLED;
                            let _ = relay_srv.send_to(&deny, addr).await;
                        }
                        break;
                    }
                    res = relay_srv.recv_from(&mut buf) => {
                        let Ok((n, src)) = res else { break };
                        if n < TUR1_DATA_HEADER_LEN || buf[..4] != TUR1_MAGIC {
                            continue;
                        }
                        let sid: [u8; 16] = buf[5..21].try_into().unwrap();
                        match buf[4] {
                            TUR1_BIND => {
                                let role = buf[21];
                                peers.insert((sid, role), src);
                                let mut ack = [0u8; 24];
                                ack[0..4].copy_from_slice(&TUR1_MAGIC);
                                ack[4] = TUR1_BIND_ACK;
                                ack[5..21].copy_from_slice(&sid);
                                ack[21] = role;
                                ack[22..24].copy_from_slice(&15u16.to_be_bytes());
                                let _ = relay_srv.send_to(&ack, src).await;
                            }
                            TUR1_DATA => {
                                let sender_role = buf[21];
                                let other_role = 1 - sender_role;
                                if let Some(&dst) = peers.get(&(sid, other_role)) {
                                    let _ = relay_srv.send_to(&buf[..n], dst).await;
                                }
                            }
                            _ => {}
                        }
                    }
                }
            }
        });

        let host_id = DeviceIdentity::ephemeral("Host-UdpRelay").unwrap();
        let client_id = DeviceIdentity::ephemeral("Client-UdpRelay").unwrap();
        let mut wan = WanConfig::default();
        wan.relay_auth_token = "x".repeat(43);
        wan.udp_relay_enabled = true;
        wan.udp_relay_port = relay_addr.port();
        let host_wan = Arc::new(RwLock::new(wan.clone()));
        let client_wan = Arc::new(RwLock::new(wan));
        let sid = [0x77u8; 16];

        let host_sock = UdpRelaySocket::bind_and_connect(
            relay_addr,
            sid,
            TUR1_ROLE_HOST,
            *host_id.iroh_secret.public().as_bytes(),
            host_wan,
        )
        .await
        .unwrap();
        let client_sock = UdpRelaySocket::bind_and_connect(
            relay_addr,
            sid,
            TUR1_ROLE_CLIENT,
            *client_id.iroh_secret.public().as_bytes(),
            client_wan,
        )
        .await
        .unwrap();

        let (certs, key) = host_id.rustls_cert_and_key();
        let mut srv_crypto = rustls::ServerConfig::builder()
            .with_no_client_auth()
            .with_single_cert(certs, key)
            .unwrap();
        srv_crypto.alpn_protocols = vec![ALPN_OPENUU.to_vec()];
        let mut srv_cfg =
            quinn::ServerConfig::with_crypto(Arc::new(QuicServerConfig::try_from(srv_crypto).unwrap()));
        srv_cfg.transport_config(udp_relay_transport_config());

        let mut cli_crypto = rustls::ClientConfig::builder()
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(PinnedOrTofuVerifier {
                expected_fingerprint: Some(host_id.cert_fingerprint.clone()),
            }))
            .with_no_client_auth();
        cli_crypto.alpn_protocols = vec![ALPN_OPENUU.to_vec()];
        let mut cli_cfg =
            quinn::ClientConfig::new(Arc::new(QuicClientConfig::try_from(cli_crypto).unwrap()));
        cli_cfg.transport_config(udp_relay_transport_config());

        let runtime = quinn::default_runtime().unwrap();
        let host_ep = quinn::Endpoint::new_with_abstract_socket(
            quinn::EndpointConfig::default(),
            Some(srv_cfg),
            host_sock.clone(),
            runtime.clone(),
        )
        .unwrap();
        let mut client_ep = quinn::Endpoint::new_with_abstract_socket(
            quinn::EndpointConfig::default(),
            None,
            client_sock.clone(),
            runtime,
        )
        .unwrap();
        client_ep.set_default_client_config(cli_cfg);

        let (h_conn, c_conn) = tokio::join!(
            async { host_ep.accept().await.unwrap().await.unwrap() },
            async { client_ep.connect(relay_addr, "openuu.local").unwrap().await.unwrap() }
        );

        let (mut tx, _rx) = c_conn.open_bi().await.unwrap();
        tx.write_all(b"hello-tur1").await.unwrap();
        let (_htx, mut hrx) = h_conn.accept_bi().await.unwrap();
        let mut got = [0u8; 10];
        hrx.read_exact(&mut got).await.unwrap();
        assert_eq!(&got, b"hello-tur1");

        // Ops disables UDP -> mock relay sends BIND_DENIED(1) -> client socket marks disabled & wakes promptly.
        revoke_tx.send(()).unwrap();
        tokio::time::timeout(Duration::from_secs(2), client_sock.wait_revoked())
            .await
            .expect("client socket should observe mid-session BIND_DENIED revocation");
        assert!(client_sock.was_disabled_by_server());
        assert!(client_sock.is_revoked());

        client_sock.shutdown();
        host_sock.shutdown();
        client_ep.close(0u32.into(), b"done");
        host_ep.close(0u32.into(), b"done");
        relay_task.await.unwrap();
    }
}
