use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::net::SocketAddr;
use std::os::raw::{c_char, c_void};
use std::path::PathBuf;
use std::slice;
use std::str::FromStr;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use base64::engine::general_purpose::STANDARD as BASE64_STD;
use base64::Engine;
use bytes::Bytes;
use iroh::{EndpointAddr, PublicKey, TransportAddr, Watcher};
use serde::{Deserialize, Serialize};
use tokio::runtime::Runtime;
use tokio::sync::watch;

use crate::discovery::{DiscoveredPeer, DiscoveryService};
use crate::holepunch::{
    punch_direct_quic_via_coord_client, punch_direct_quic_via_coord_host, CoordPunchClientOutcome,
};
use crate::identity::{
    generate_pairing_pin, generate_strong_access_code, normalize_device_code, now_epoch_ms,
    DeviceIdentity, NetworkOverride, RuntimeRelayAuth, TrustedPeer, WanConfig,
};
use crate::protocol::{pb, AudioCodec, AudioFrame, VideoCodec, VideoFrame, MAX_AUDIO_FRAME_LEN};
use crate::transport::{
    accept_iroh_incoming_handshake, accept_quinn_connection_handshake,
    accept_quinn_incoming_handshake, bind_host_endpoint, connect_to_host_pinned,
    connect_to_host_pinned_with_options, connect_via_iroh_with_progress, dial_host_pinned,
    dial_iroh_with_progress, format_iroh_tunnel_ready_step, probe_lan_host_reachable,
    resolve_host_socket_addr, HostDiagSnapshot, IncomingChannels, LinkDiagReport, PeerSession,
    PendingClientTransport,
};

const HOST_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(12);
const MAX_CONCURRENT_HOST_HANDSHAKES: usize = 32;
const CLIENT_HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(12);
use crate::wan::{
    bind_iroh_endpoint_with_port, build_coord_longpoll_client, compute_pin_proof_hex,
    coord_punch_poll_with_client, coord_register_heartbeat, coord_resolve_batch,
    coord_resolve_code, coord_resolve_endpoint, coord_unregister, is_lan_or_private_ip,
    is_tailscale_ip, local_private_ipv4s, local_tailscale_ips, parse_custom_relay_urls, probe_ephemeral_stun,
    shares_ipv4_lan_subnet, BatchProbeQueryItem, LinkMode, LocalNetEnvSnapshot, OpenUUTicket,
    PinRateLimiter, StunProbeOutcome, DEFAULT_IROH_HOST_PORT, RATE_LIMIT_ERR, TICKET_PREFIX,
    UNIFIED_AUTH_OR_CODE_ERR,
};

pub type OpenUUControlCallback = extern "C" fn(*mut c_void, *const c_char);
pub type OpenUUVideoCallback = extern "C" fn(
    *mut c_void,
    u8,
    u8,
    u32,
    u64,
    u16,
    u16,
    *const u8,
    usize,
);
pub type OpenUUStatusCallback = extern "C" fn(*mut c_void, *const c_char);
pub type OpenUUAudioCallback = extern "C" fn(
    *mut c_void,
    u8,
    u8,
    u8,
    u32,
    u64,
    *const u8,
    usize,
);

type AudioCbSlot = Arc<Mutex<Option<(OpenUUAudioCallback, SendPtr)>>>;

#[derive(Clone, Copy)]
struct SendPtr(usize);

impl SendPtr {
    fn new(ptr: *mut c_void) -> Self {
        Self(ptr as usize)
    }
    fn as_ptr(self) -> *mut c_void {
        self.0 as *mut c_void
    }
}

static SHARED_TOKIO_RT: OnceLock<Runtime> = OnceLock::new();
static SHARED_IDENTITIES: OnceLock<Mutex<HashMap<PathBuf, Arc<Mutex<DeviceIdentity>>>>> =
    OnceLock::new();
static SHARED_DISCOVERIES: OnceLock<Mutex<HashMap<PathBuf, Arc<Mutex<Option<DiscoveryService>>>>>> =
    OnceLock::new();
static SHARED_IROH_STATES: OnceLock<Mutex<HashMap<PathBuf, Arc<SharedIrohState>>>> =
    OnceLock::new();

#[derive(Debug, Clone, PartialEq, Eq)]
struct RelayBindKey {
    relay_url: String,
    relay_auth_token: String,
    enable_public_fallback: bool,
    allow_insecure_tls: bool,
    direct_only_no_relay: bool,
}

impl RelayBindKey {
    fn from_wan(cfg: &WanConfig) -> Self {
        Self {
            relay_url: cfg.relay_url.trim().to_string(),
            relay_auth_token: cfg.relay_auth_token.trim().to_string(),
            enable_public_fallback: cfg.enable_public_fallback,
            allow_insecure_tls: cfg.allow_insecure_tls,
            direct_only_no_relay: cfg.direct_only_no_relay,
        }
    }
}

fn strip_relays_from_endpoint_addr(addr: EndpointAddr) -> EndpointAddr {
    let ips: Vec<TransportAddr> = addr
        .ip_addrs()
        .copied()
        .map(TransportAddr::Ip)
        .collect();
    EndpointAddr::from_parts(addr.id, ips)
}

#[derive(Clone, Copy, Default, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
enum ConnectionMode {
    #[default]
    Automatic,
    Dingpin,
    Tailscale,
}

impl ConnectionMode {
    fn allows_ip(self, ip: std::net::IpAddr) -> bool {
        match self {
            Self::Automatic => true,
            Self::Dingpin => !is_tailscale_ip(ip),
            Self::Tailscale => is_tailscale_ip(ip),
        }
    }

    fn filter_endpoint(self, addr: EndpointAddr) -> EndpointAddr {
        if self == Self::Automatic {
            return addr;
        }
        EndpointAddr::from_parts(
            addr.id,
            addr.addrs.into_iter().filter(|addr| match addr {
                TransportAddr::Ip(sa) => self.allows_ip(sa.ip()),
                _ => self == Self::Dingpin,
            }),
        )
    }
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct ConnectionOptions {
    mode: ConnectionMode,
    peer_hint: String,
    device_code: String,
    lan_address: String,
    lan_port: u16,
    lan_discovered: bool,
    cert_fingerprint: String,
}

impl ConnectionOptions {
    unsafe fn from_ffi(json: *const c_char) -> Option<Self> {
        if json.is_null() {
            return None;
        }
        let options: Self = serde_json::from_slice(CStr::from_ptr(json).to_bytes()).ok()?;
        (options.mode != ConnectionMode::Automatic).then_some(options)
    }

    fn fingerprint(&self, identity: &DeviceIdentity, addr: SocketAddr) -> Option<String> {
        trusted_direct_fingerprint(identity, &self.peer_hint, addr)
            .or_else(|| self.qr_fingerprint())
    }

    fn qr_fingerprint(&self) -> Option<String> {
        let fp = self.cert_fingerprint.trim();
        (fp.len() == 64 && fp.bytes().all(|byte| byte.is_ascii_hexdigit()))
            .then(|| fp.to_ascii_lowercase())
    }

    fn lan_hint(
        &self,
        port: u16,
        identity: &DeviceIdentity,
    ) -> Option<(SocketAddr, Option<String>, String)> {
        if self.mode != ConnectionMode::Dingpin {
            return None;
        }
        let ip: std::net::IpAddr = self.lan_address.parse().ok()?;
        if !self.mode.allows_ip(ip) {
            return None;
        }
        let addr = SocketAddr::new(
            ip,
            if self.lan_port == 0 {
                port
            } else {
                self.lan_port
            },
        );
        let fingerprint = self.fingerprint(identity, addr);
        if self.lan_discovered {
            // Android NSD may see a locally advertised device before the Rust mDNS cache does.
            return Some((addr, fingerprint, ip.to_string()));
        }
        // A saved QR address may have become stale. Use it only on the same subnet and with a TLS pin.
        let std::net::IpAddr::V4(ipv4) = ip else {
            return None;
        };
        let fingerprint = fingerprint?;
        local_private_ipv4s()
            .iter()
            .any(|&local| shares_ipv4_lan_subnet(local, ipv4))
            .then(|| (addr, Some(fingerprint), ip.to_string()))
    }
}

#[derive(Clone, Copy)]
struct HostConnectionModes {
    dingpin: bool,
    tailscale: bool,
}

impl HostConnectionModes {
    fn allows_direct(
        self,
        local_ip: Option<std::net::IpAddr>,
        remote_ip: std::net::IpAddr,
    ) -> bool {
        let on_tailnet = local_ip
            .map(|ip| ip.to_canonical())
            .is_some_and(|ip| is_tailscale_ip(ip) && local_tailscale_ips().contains(&ip));
        if on_tailnet {
            self.tailscale && is_tailscale_ip(remote_ip)
        } else if local_ip.is_none() && is_tailscale_ip(remote_ip) {
            // An unknown destination must not be used to bypass either host switch.
            self.dingpin && self.tailscale
        } else {
            self.dingpin
        }
    }
}

fn tailscale_socket(target: &str, default_port: u16) -> crate::error::Result<SocketAddr> {
    let target = target.trim();
    // A bare IPv6 literal uses the default port. IPv6 with an explicit port uses brackets.
    let addr = target
        .parse::<std::net::IpAddr>()
        .ok()
        .map(|ip| SocketAddr::new(ip, default_port))
        .or_else(|| target.parse::<SocketAddr>().ok())
        .filter(|addr| addr.port() != 0 && is_tailscale_ip(addr.ip()))
        .ok_or_else(|| crate::error::OpenUUError::Wan("invalid tailscale address".into()))?;
    let addr = SocketAddr::new(addr.ip().to_canonical(), addr.port());
    let addresses = local_tailscale_ips();
    let bind_addr = if addr.is_ipv4() {
        "0.0.0.0:0"
    } else {
        "[::]:0"
    };
    let uses_tunnel = !addresses.is_empty()
        && std::net::UdpSocket::bind(bind_addr)
            .and_then(|socket| {
                socket.connect(addr)?;
                socket.local_addr()
            })
            .is_ok_and(|source| addresses.contains(&source.ip().to_canonical()));
    if !uses_tunnel {
        return Err(crate::error::OpenUUError::Wan(
            "tailscale unavailable".into(),
        ));
    }
    Ok(addr)
}

fn trusted_direct_fingerprint(
    identity: &DeviceIdentity,
    hint: &str,
    addr: SocketAddr,
) -> Option<String> {
    let host = addr.ip().to_string();
    identity
        .find_trusted_by_code_or_id(hint)
        .or_else(|| {
            identity
                .trusted_peers
                .values()
                .find(|peer| !peer.last_tailscale_ip.is_empty() && peer.last_tailscale_ip == host)
        })
        .map(|peer| peer.cert_fingerprint.clone())
        .filter(|fp| !fp.is_empty())
}

fn extract_ticket_lan_and_tailscale(ticket: Option<&OpenUUTicket>) -> (String, String) {
    let Some(t) = ticket else {
        return (String::new(), String::new());
    };
    let ts_ip = t
        .direct_addrs
        .iter()
        .find(|sa| is_tailscale_ip(sa.ip()))
        .map(|sa| sa.ip().to_string())
        .unwrap_or_default();
    let lan_ip = t
        .direct_addrs
        .iter()
        .find(|sa| !is_tailscale_ip(sa.ip()) && is_lan_or_private_ip(sa.ip()))
        .map(|sa| sa.ip().to_string())
        .unwrap_or_default();
    (lan_ip, ts_ip)
}

const STUN_REFRESH_INTERVAL: Duration = Duration::from_secs(180);
const IDLE_CLIENT_STUN_MAX_AGE: Duration = Duration::from_secs(60);

struct SharedIrohEntry {
    endpoint: iroh::Endpoint,
    stun: StunProbeOutcome,
    probe_started: Instant,
    // A fixed-port forwarding candidate is not an observed NAT mapping.
    forwarding_hint: Option<SocketAddr>,
    relay_key: RelayBindKey,
    preferred_port: u16,
}

impl SharedIrohEntry {
    fn can_reuse_idle(&self, shared: &SharedIrohState) -> bool {
        if shared.network_changed_since(self.probe_started) || self.forwarding_hint.is_some() {
            return false;
        }
        // A warm relay can outlive its idle UDP mapping even on the same network.
        // Only refresh on demand, and never rotate a fixed host or a leased endpoint.
        let max_age = if self.stun.external_addrs.is_empty() {
            STUN_REFRESH_INTERVAL
        } else if self.preferred_port != 0 || shared.is_in_use() {
            return true;
        } else {
            IDLE_CLIENT_STUN_MAX_AGE
        };
        // QAD or port mapping can provide an independent candidate. Our own
        // injected addresses also appear in endpoint.addr() and cannot prove freshness.
        self.probe_started.elapsed() < max_age
            || self.endpoint.addr().ip_addrs().any(|a| {
                a.is_ipv4()
                    && !is_lan_or_private_ip(a.ip())
                    && !crate::wan::is_unusable_direct_ip(a.ip())
                    && !self.stun.external_addrs.contains(a)
            })
    }

    fn measured_stun(&self, shared: &SharedIrohState) -> StunProbeOutcome {
        if shared.network_changed_since(self.probe_started) {
            StunProbeOutcome::default()
        } else {
            self.stun.clone()
        }
    }

    // Only an actual rebind can measure the endpoint's port with our STUN
    // pre-probe. A separate socket tells us the current public IP only.
    fn update_public_ip(
        &mut self,
        ip: std::net::Ipv4Addr,
    ) -> Option<(Vec<SocketAddr>, Option<SocketAddr>)> {
        let ip = std::net::IpAddr::V4(ip);
        if self.stun.external_addrs.iter().any(|a| a.ip() == ip)
            || self.forwarding_hint.is_some_and(|a| a.ip() == ip)
        {
            return None;
        }
        let fixed = self.preferred_port != 0
            && self
                .endpoint
                .bound_sockets()
                .iter()
                .any(|sa| sa.is_ipv4() && sa.port() == self.preferred_port);
        if !fixed && self.stun.external_addrs.is_empty() && self.forwarding_hint.is_none() {
            return None;
        }
        let mut stale = std::mem::take(&mut self.stun).external_addrs;
        stale.extend(self.forwarding_hint.take());
        self.forwarding_hint = fixed.then(|| SocketAddr::new(ip, self.preferred_port));
        Some((stale, self.forwarding_hint))
    }

    // Multi-WAN / CGNAT IP pools can answer from multiple exit IPs; retain STUN state if
    // any previously measured public IPv4 is still observed in the active exit pool.
    fn update_public_ips(
        &mut self,
        ips: &[std::net::Ipv4Addr],
    ) -> Option<(Vec<SocketAddr>, Option<SocketAddr>)> {
        let first = *ips.first()?;
        if ips.iter().any(|ip| {
            let addr = std::net::IpAddr::V4(*ip);
            self.stun.external_addrs.iter().any(|a| a.ip() == addr)
                || self.forwarding_hint.is_some_and(|a| a.ip() == addr)
        }) {
            return None;
        }
        self.update_public_ip(first)
    }
}

fn apply_local_net_env(snap: &mut HostDiagSnapshot, env: &LocalNetEnvSnapshot) -> bool {
    let mut changed = false;
    if snap.host_has_ipv6 != env.has_global_ipv6 {
        snap.host_has_ipv6 = env.has_global_ipv6;
        changed = true;
    }
    if snap.host_tun_detected != env.tun_detected {
        snap.host_tun_detected = env.tun_detected;
        changed = true;
    }
    if snap.host_tun_interface != env.tun_interface {
        snap.host_tun_interface = env.tun_interface.clone();
        changed = true;
    }
    if snap.host_proxy_detected != env.proxy_detected {
        snap.host_proxy_detected = env.proxy_detected;
        changed = true;
    }
    if snap.host_proxy_detail != env.proxy_detail {
        snap.host_proxy_detail = env.proxy_detail.clone();
        changed = true;
    }
    changed
}

/// Process-wide shared `iroh::Endpoint` coordinator keyed by `identity.config_path`.
///
/// `iroh-relay` only keeps ONE active connection per `EndpointId`: whenever a second `iroh::Endpoint`
/// connects using the same `identity.iroh_secret`, the relay deactivates the older connection
/// (`SameEndpointIdConnected`) and routes all incoming relay traffic exclusively to the newest one.
/// Sharing a single bidirectional `iroh::Endpoint` across Host accept, multi-host client sessions,
/// and prewarm guarantees the Host can never be evicted from the relay by its own process.
struct SharedIrohState {
    entry: Mutex<Option<SharedIrohEntry>>,
    init_lock: tokio::sync::Mutex<()>,
    host_leases: AtomicUsize,
    client_leases: AtomicUsize,
    runtime_refs: AtomicUsize,
    network_change: watch::Sender<Option<Instant>>,
    network_change_notify: Arc<tokio::sync::Notify>,
    relay_rotation: watch::Sender<u64>,
}

impl SharedIrohState {
    fn new() -> Self {
        Self {
            entry: Mutex::new(None),
            init_lock: tokio::sync::Mutex::new(()),
            host_leases: AtomicUsize::new(0),
            client_leases: AtomicUsize::new(0),
            runtime_refs: AtomicUsize::new(0),
            network_change: watch::channel(None).0,
            network_change_notify: Arc::new(tokio::sync::Notify::new()),
            relay_rotation: watch::channel(0).0,
        }
    }

    fn current_relay_key(&self) -> Option<RelayBindKey> {
        self.entry
            .lock()
            .ok()
            .and_then(|g| g.as_ref().filter(|e| !e.endpoint.is_closed()).map(|e| e.relay_key.clone()))
    }

    fn network_changed_since(&self, start: Instant) -> bool {
        self.network_change.borrow().is_some_and(|t| t >= start)
    }

    fn is_in_use(&self) -> bool {
        self.host_leases.load(Ordering::SeqCst) > 0 || self.client_leases.load(Ordering::SeqCst) > 0
    }

    fn has_live_endpoint(&self) -> bool {
        self.entry
            .lock()
            .ok()
            .and_then(|g| g.as_ref().map(|e| !e.endpoint.is_closed()))
            .unwrap_or(false)
    }

    fn current_live_endpoint(&self) -> Option<iroh::Endpoint> {
        self.entry
            .lock()
            .ok()
            .and_then(|g| g.as_ref().filter(|e| !e.endpoint.is_closed()).map(|e| e.endpoint.clone()))
    }

    fn cached_stun_outcome(&self) -> Option<StunProbeOutcome> {
        self.entry
            .lock()
            .ok()
            .and_then(|g| {
                g.as_ref()
                    .filter(|e| !e.endpoint.is_closed())
                    .map(|e| e.measured_stun(self))
            })
    }

    async fn refresh_external_ips(&self, ep: &iroh::Endpoint, ips: &[std::net::Ipv4Addr]) {
        let _guard = self.init_lock.lock().await;
        if ep.is_closed() {
            return;
        }
        let update = self
            .entry
            .lock()
            .ok()
            .and_then(|mut entry| entry.as_mut()?.update_public_ips(ips));
        if let Some((stale, hint)) = update {
            // Only edit our injected candidates. Iroh manages QAD and UPnP.
            if let Some(hint) = hint {
                ep.add_external_addr(hint).await;
            }
            for old in stale {
                ep.remove_external_addr(&old).await;
            }
        }
    }

    #[cfg(test)]
    async fn refresh_external_ip(&self, ep: &iroh::Endpoint, ip: std::net::Ipv4Addr) {
        self.refresh_external_ips(ep, &[ip]).await;
    }
}

struct SharedIrohHostLease(Arc<SharedIrohState>);

impl SharedIrohHostLease {
    fn new(shared: Arc<SharedIrohState>) -> Self {
        shared.host_leases.fetch_add(1, Ordering::SeqCst);
        Self(shared)
    }
}

impl Drop for SharedIrohHostLease {
    fn drop(&mut self) {
        self.0.host_leases.fetch_sub(1, Ordering::SeqCst);
    }
}

struct SharedIrohClientLease(Arc<SharedIrohState>);

impl SharedIrohClientLease {
    fn new(shared: Arc<SharedIrohState>) -> Self {
        shared.client_leases.fetch_add(1, Ordering::SeqCst);
        Self(shared)
    }
}

impl Drop for SharedIrohClientLease {
    fn drop(&mut self) {
        self.0.client_leases.fetch_sub(1, Ordering::SeqCst);
    }
}

fn shared_tokio_runtime() -> Option<&'static Runtime> {
    if let Some(rt) = SHARED_TOKIO_RT.get() {
        return Some(rt);
    }
    let created = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .max_blocking_threads(8)
        .enable_all()
        .thread_name("openuu-tokio")
        .build()
        .ok()?;
    let _ = SHARED_TOKIO_RT.set(created);
    SHARED_TOKIO_RT.get()
}

fn run_on_shared_runtime<F, T>(fut: F) -> Result<T, &'static str>
where
    F: std::future::Future<Output = T> + Send + 'static,
    T: Send + 'static,
{
    let rt = shared_tokio_runtime().ok_or("tokio runtime unavailable")?;
    if tokio::runtime::Handle::try_current().is_ok() {
        std::thread::spawn(move || rt.block_on(fut))
            .join()
            .map_err(|_| "runtime join failed")
    } else {
        Ok(rt.block_on(fut))
    }
}

fn shared_identity_and_discovery(
    config_dir: Option<&std::path::Path>,
    device_name: Option<String>,
) -> Option<(
    Arc<Mutex<DeviceIdentity>>,
    Arc<Mutex<Option<DiscoveryService>>>,
    Arc<SharedIrohState>,
)> {
    let loaded = DeviceIdentity::load_or_create(config_dir, device_name).ok()?;
    let key_path = loaded.config_path.clone();

    let id_map = SHARED_IDENTITIES.get_or_init(|| Mutex::new(HashMap::new()));
    let id_arc = {
        let mut guard = id_map.lock().ok()?;
        guard
            .entry(key_path.clone())
            .or_insert_with(|| Arc::new(Mutex::new(loaded)))
            .clone()
    };

    let disc_map = SHARED_DISCOVERIES.get_or_init(|| Mutex::new(HashMap::new()));
    let disc_arc = {
        let mut guard = disc_map.lock().ok()?;
        guard
            .entry(key_path.clone())
            .or_insert_with(|| Arc::new(Mutex::new(None)))
            .clone()
    };

    let iroh_map = SHARED_IROH_STATES.get_or_init(|| Mutex::new(HashMap::new()));
    let iroh_arc = {
        let mut guard = iroh_map.lock().ok()?;
        guard
            .entry(key_path)
            .or_insert_with(|| Arc::new(SharedIrohState::new()))
            .clone()
    };
    iroh_arc.runtime_refs.fetch_add(1, Ordering::SeqCst);

    Some((id_arc, disc_arc, iroh_arc))
}

// A force-stopped controller can reopen before its previous relay route
// times out. Reserve part of the normal dial budget for one fresh binding.
fn recent_relay_peer(peer: &TrustedPeer, endpoint_id: &str, now_ms: u64) -> bool {
    !endpoint_id.is_empty()
        && peer.endpoint_id == endpoint_id
        && !peer.last_relay_url.is_empty()
        && now_ms.checked_sub(peer.last_connected_ms).is_some_and(|age| age < 300_000)
}

/// Serialize replacement and passive disconnect notifications per runtime.
/// Callback code can send via the slot without acquiring the lifecycle lock.
#[derive(Default)]
struct SessionSlot {
    current: Mutex<Option<Arc<PeerSession>>>,
    lifecycle: Mutex<()>,
    ended_notify: Arc<tokio::sync::Notify>,
    remote_tools_policy: std::sync::RwLock<crate::fs_service::RemoteToolsPolicy>,
    active_pty_mgr: Mutex<Option<Arc<crate::pty_service::SessionPtyManager>>>,
}

impl SessionSlot {
    fn has_active(&self) -> bool {
        self.current
            .lock()
            .ok()
            .is_some_and(|g| g.is_some())
    }
}

pub struct OpenUURuntime {
    tokio_rt: &'static Runtime,
    identity: Arc<Mutex<DeviceIdentity>>,
    discovery: Arc<Mutex<Option<DiscoveryService>>>,
    host_endpoint: Mutex<Option<quinn::Endpoint>>,
    shared_iroh: Arc<SharedIrohState>,
    host_iroh_lease: Mutex<Option<SharedIrohHostLease>>,
    host_stop_tx: Mutex<Option<watch::Sender<bool>>>,
    active_session: Arc<SessionSlot>,
    last_connected_peer: Arc<Mutex<String>>,
    connect_attempt_seq: Arc<AtomicU64>,
    pending_connect_abort: Mutex<Option<tokio::task::AbortHandle>>,
    diag_attempt_seq: Arc<AtomicU64>,
    pending_diag_abort: Mutex<Option<tokio::task::AbortHandle>>,
    host_diag_state: Arc<std::sync::RwLock<HostDiagSnapshot>>,
    audio_cb: AudioCbSlot,
    host_ticket: Arc<Mutex<String>>,
    coord_status: Arc<Mutex<String>>,
    host_running: Arc<AtomicBool>,
    pin_limiter: PinRateLimiter,
    seq: AtomicU64,
}

async fn acquire_shared_iroh_for_host(
    shared: &Arc<SharedIrohState>,
    identity_arc: &Arc<Mutex<DeviceIdentity>>,
    preferred_port: u16,
) -> crate::error::Result<(iroh::Endpoint, StunProbeOutcome)> {
    let _guard = shared.init_lock.lock().await;
    let cur_id = identity_arc.lock().unwrap().clone();
    let want_key = RelayBindKey::from_wan(&cur_id.wan_config);

    let mut old_to_close: Option<iroh::Endpoint> = None;
    if let Ok(mut entry_guard) = shared.entry.lock() {
        if let Some(existing) = entry_guard.as_ref() {
            if !existing.endpoint.is_closed() {
                let key_matches = existing.relay_key == want_key;
                let port_matches = preferred_port == 0 || existing.preferred_port == preferred_port;
                let client_in_use = shared.client_leases.load(Ordering::SeqCst) > 0;
                let other_host_in_use = shared.host_leases.load(Ordering::SeqCst) > 1;
                if client_in_use
                    || other_host_in_use
                    || (key_matches && port_matches && existing.can_reuse_idle(shared))
                {
                    return Ok((existing.endpoint.clone(), existing.measured_stun(shared)));
                }
                if let Some(taken) = entry_guard.take() {
                    old_to_close = Some(taken.endpoint);
                }
            } else {
                entry_guard.take();
            }
        }
    }
    if let Some(old_ep) = old_to_close {
        old_ep.close().await;
    }

    let probe_started = Instant::now();
    let (ep, stun) = bind_iroh_endpoint_with_port(&cur_id, false, true, preferred_port).await?;
    if let Ok(mut entry_guard) = shared.entry.lock() {
        *entry_guard = Some(SharedIrohEntry {
            endpoint: ep.clone(),
            stun: stun.clone(),
            probe_started,
            forwarding_hint: None,
            relay_key: want_key,
            preferred_port,
        });
    }
    Ok((ep, stun))
}

/// Rotate the host's shared `iroh::Endpoint` in-place when relay credentials change,
/// without unregistering from coord or tearing down the LAN Quinn listener.
/// Returns `Ok((ep, stun, true))` if rotation had to be deferred because another lease is active.
async fn rotate_shared_iroh_for_host(
    shared: &Arc<SharedIrohState>,
    identity_arc: &Arc<Mutex<DeviceIdentity>>,
    preferred_port: u16,
) -> crate::error::Result<(iroh::Endpoint, StunProbeOutcome, bool)> {
    let _guard = shared.init_lock.lock().await;
    let cur_id = identity_arc.lock().unwrap().clone();
    let want_key = RelayBindKey::from_wan(&cur_id.wan_config);
    let client_in_use = shared.client_leases.load(Ordering::SeqCst) > 0;
    let other_host_in_use = shared.host_leases.load(Ordering::SeqCst) > 1;

    let old_to_close = if let Ok(mut entry_guard) = shared.entry.lock() {
        if let Some(existing) = entry_guard.as_ref() {
            if !existing.endpoint.is_closed() {
                if existing.relay_key == want_key {
                    return Ok((existing.endpoint.clone(), existing.measured_stun(shared), false));
                }
                if client_in_use || other_host_in_use {
                    return Ok((existing.endpoint.clone(), existing.measured_stun(shared), true));
                }
                entry_guard.take().map(|e| e.endpoint)
            } else {
                entry_guard.take();
                None
            }
        } else {
            None
        }
    } else {
        None
    };

    if let Some(old_ep) = old_to_close {
        old_ep.close().await;
    }

    let probe_started = Instant::now();
    let (ep, stun) = match bind_iroh_endpoint_with_port(&cur_id, false, true, preferred_port).await {
        Ok(res) => res,
        Err(first_err) => {
            // Give the OS socket table a brief window to release the preferred UDP port.
            tokio::time::sleep(Duration::from_millis(80)).await;
            bind_iroh_endpoint_with_port(&cur_id, false, true, preferred_port)
                .await
                .map_err(|_| first_err)?
        }
    };
    if let Ok(mut entry_guard) = shared.entry.lock() {
        *entry_guard = Some(SharedIrohEntry {
            endpoint: ep.clone(),
            stun: stun.clone(),
            probe_started,
            forwarding_hint: None,
            relay_key: want_key,
            preferred_port,
        });
    }
    Ok((ep, stun, false))
}

async fn acquire_shared_iroh_for_client(
    shared: &Arc<SharedIrohState>,
    identity_arc: &Arc<Mutex<DeviceIdentity>>,
) -> crate::error::Result<(iroh::Endpoint, SharedIrohClientLease)> {
    let cur_id = identity_arc.lock().unwrap().clone();
    let want_key = RelayBindKey::from_wan(&cur_id.wan_config);

    // Fast path: acquire lease atomically while holding `entry` lock so no concurrent
    // idle-closer can close the endpoint after we borrow it.
    if let Ok(entry_guard) = shared.entry.lock() {
        if let Some(existing) = entry_guard.as_ref() {
            if !existing.endpoint.is_closed()
                && (shared.is_in_use()
                    || (existing.relay_key == want_key && existing.can_reuse_idle(shared)))
            {
                let lease = SharedIrohClientLease::new(Arc::clone(shared));
                return Ok((existing.endpoint.clone(), lease));
            }
        }
    }

    let _guard = shared.init_lock.lock().await;
    let cur_id = identity_arc.lock().unwrap().clone();
    let want_key = RelayBindKey::from_wan(&cur_id.wan_config);

    let mut old_to_close: Option<iroh::Endpoint> = None;
    if let Ok(mut entry_guard) = shared.entry.lock() {
        if let Some(existing) = entry_guard.as_ref() {
            if !existing.endpoint.is_closed() {
                if shared.is_in_use()
                    || (existing.relay_key == want_key && existing.can_reuse_idle(shared))
                {
                    let lease = SharedIrohClientLease::new(Arc::clone(shared));
                    return Ok((existing.endpoint.clone(), lease));
                }
                if let Some(taken) = entry_guard.take() {
                    old_to_close = Some(taken.endpoint);
                }
            } else {
                entry_guard.take();
            }
        }
    }
    if let Some(old_ep) = old_to_close {
        old_ep.close().await;
    }

    let probe_started = Instant::now();
    let (ep, stun) = bind_iroh_endpoint_with_port(&cur_id, false, false, 0).await?;
    let lease = SharedIrohClientLease::new(Arc::clone(shared));
    if let Ok(mut entry_guard) = shared.entry.lock() {
        *entry_guard = Some(SharedIrohEntry {
            endpoint: ep.clone(),
            stun,
            probe_started,
            forwarding_hint: None,
            relay_key: want_key,
            preferred_port: 0,
        });
    }
    Ok((ep, lease))
}

async fn prewarm_shared_iroh_endpoint(
    shared: &Arc<SharedIrohState>,
    identity_arc: &Arc<Mutex<DeviceIdentity>>,
) -> crate::error::Result<iroh::Endpoint> {
    if let Some(ep) = shared.current_live_endpoint() {
        return Ok(ep);
    }
    let _guard = shared.init_lock.lock().await;
    if let Some(ep) = shared.current_live_endpoint() {
        return Ok(ep);
    }
    // If host is starting/running, let host bind its deterministic port instead of racing it.
    if shared.host_leases.load(Ordering::SeqCst) > 0 {
        return Err(crate::error::OpenUUError::Wan(
            "host iroh endpoint bind in progress".into(),
        ));
    }
    let cur_id = identity_arc.lock().unwrap().clone();
    let want_key = RelayBindKey::from_wan(&cur_id.wan_config);
    let probe_started = Instant::now();
    let (ep, stun) = bind_iroh_endpoint_with_port(&cur_id, false, false, 0).await?;
    if let Ok(mut entry_guard) = shared.entry.lock() {
        *entry_guard = Some(SharedIrohEntry {
            endpoint: ep.clone(),
            stun,
            probe_started,
            forwarding_hint: None,
            relay_key: want_key,
            preferred_port: 0,
        });
    }
    Ok(ep)
}

async fn close_shared_iroh_if_idle(shared: &Arc<SharedIrohState>) {
    let _guard = shared.init_lock.lock().await;
    let old = shared.entry.lock().ok().and_then(|mut entry_guard| {
        if shared.is_in_use() {
            return None;
        }
        entry_guard.take().map(|e| e.endpoint)
    });
    if let Some(ep) = old {
        ep.close().await;
    }
}

async fn refresh_or_reset_shared_iroh_after_error(shared: &Arc<SharedIrohState>) {
    refresh_or_reset_shared_iroh(shared, None).await;
}

async fn refresh_or_reset_shared_iroh(shared: &Arc<SharedIrohState>, changed: Option<Instant>) {
    let _guard = shared.init_lock.lock().await;
    let action = shared.entry.lock().ok().and_then(|mut entry_guard| {
        // A concurrent dial may already have rebound on the new network.
        if changed.is_some_and(|t| entry_guard.as_ref().is_some_and(|e| e.probe_started > t)) {
            return None;
        }
        if shared.is_in_use() {
            entry_guard
                .as_ref()
                .filter(|e| !e.endpoint.is_closed())
                .map(|e| (true, e.endpoint.clone()))
        } else {
            entry_guard.take().map(|e| (false, e.endpoint))
        }
    });
    if let Some((keep_open, ep)) = action {
        if keep_open {
            ep.network_change().await;
        } else {
            ep.close().await;
        }
    }
}

fn spawn_shared_iroh_prewarm(rt: &OpenUURuntime) {
    if rt.shared_iroh.has_live_endpoint() || rt.shared_iroh.host_leases.load(Ordering::SeqCst) > 0 {
        return;
    }
    let id_arc = Arc::clone(&rt.identity);
    let shared = Arc::clone(&rt.shared_iroh);
    rt.tokio_rt.spawn(async move {
        if let Ok(ep) = prewarm_shared_iroh_endpoint(&shared, &id_arc).await {
            // Warm up Home Relay WebSocket + QAD/UPnP in background so first Connect has zero cold-start lag
            let _ = tokio::time::timeout(Duration::from_millis(2500), ep.online()).await;
        }
    });
}

impl OpenUURuntime {
    fn next_seq(&self) -> u64 {
        self.seq.fetch_add(1, Ordering::Relaxed)
    }

    fn snapshot_identity(&self) -> DeviceIdentity {
        self.identity.lock().unwrap().clone()
    }

    fn signal_host_stop_and_release_lease(&self) {
        if let Ok(mut tx_guard) = self.host_stop_tx.lock() {
            if let Some(tx) = tx_guard.take() {
                let _ = tx.send(true);
            }
        }
        if let Ok(mut lease_guard) = self.host_iroh_lease.lock() {
            lease_guard.take();
        }
    }

    fn begin_connect_attempt(&self) -> (u64, Arc<AtomicU64>) {
        let attempt_id = self.connect_attempt_seq.fetch_add(1, Ordering::SeqCst) + 1;
        if let Ok(mut guard) = self.pending_connect_abort.lock() {
            if let Some(prev) = guard.take() {
                prev.abort();
            }
        }
        (attempt_id, Arc::clone(&self.connect_attempt_seq))
    }

    fn register_connect_abort(&self, handle: tokio::task::AbortHandle) {
        if let Ok(mut guard) = self.pending_connect_abort.lock() {
            *guard = Some(handle);
        }
    }

    fn cancel_in_flight_connect(&self) {
        self.connect_attempt_seq.fetch_add(1, Ordering::SeqCst);
        if let Ok(mut guard) = self.pending_connect_abort.lock() {
            if let Some(prev) = guard.take() {
                prev.abort();
            }
        }
    }

    fn begin_diag_attempt(&self) -> (u64, Arc<AtomicU64>) {
        let attempt_id = self.diag_attempt_seq.fetch_add(1, Ordering::SeqCst) + 1;
        if let Ok(mut guard) = self.pending_diag_abort.lock() {
            if let Some(prev) = guard.take() {
                prev.abort();
            }
        }
        (attempt_id, Arc::clone(&self.diag_attempt_seq))
    }

    fn register_diag_abort(&self, handle: tokio::task::AbortHandle) {
        if let Ok(mut guard) = self.pending_diag_abort.lock() {
            *guard = Some(handle);
        }
    }

    fn cancel_in_flight_diag(&self) {
        self.diag_attempt_seq.fetch_add(1, Ordering::SeqCst);
        if let Ok(mut guard) = self.pending_diag_abort.lock() {
            if let Some(prev) = guard.take() {
                prev.abort();
            }
        }
    }
}

fn format_nine_digit_code(norm: &str) -> String {
    if norm.len() == 9 {
        format!("{} {} {}", &norm[0..3], &norm[3..6], &norm[6..9])
    } else {
        norm.to_string()
    }
}

#[derive(Serialize)]
struct IdentitySnapshotJson {
    device_id: String,
    device_name: String,
    device_code: String,
    formatted_code: String,
    endpoint_id: String,
    cert_fingerprint: String,
    last_connected_peer: String,
    host_ticket: String,
    coord_status: String,
    wan_config: WanConfig,
    trusted_peers: Vec<TrustedPeer>,
}

fn deserialize_null_default<'de, D, T>(deserializer: D) -> std::result::Result<T, D::Error>
where
    T: Default + Deserialize<'de>,
    D: serde::Deserializer<'de>,
{
    Ok(Option::<T>::deserialize(deserializer)?.unwrap_or_default())
}

#[derive(Serialize, Deserialize)]
struct WindowSummaryJson {
    window_id: u32,
    #[serde(
        default,
        deserialize_with = "deserialize_null_default",
        skip_serializing_if = "String::is_empty"
    )]
    bundle_id: String,
    #[serde(default)]
    parent_window_id: u32,
    #[serde(default)]
    kind: i32,
    #[serde(default)]
    rel_x: f32,
    #[serde(default)]
    rel_y: f32,
    #[serde(default)]
    width: f32,
    #[serde(default)]
    height: f32,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    title: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    icon_png_b64: String,
}

#[derive(Serialize, Deserialize, Clone)]
struct AppWindowBriefJson {
    #[serde(default)]
    window_id: u32,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    title: String,
    #[serde(default)]
    is_minimized: bool,
    #[serde(default)]
    is_fullscreen: bool,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    location_hint: String,
}

#[derive(Serialize, Deserialize)]
struct AppSummaryJson {
    #[serde(default, deserialize_with = "deserialize_null_default")]
    bundle_id: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    name: String,
    #[serde(default)]
    pid: u32,
    #[serde(default)]
    window_count: u32,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    icon_png_b64: String,
    #[serde(default)]
    is_installed_only: bool,
    #[serde(default)]
    mru_rank: u32,
    #[serde(default)]
    windows: Vec<AppWindowBriefJson>,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    english_name: String,
    #[serde(default)]
    cannot_quit: bool,
    #[serde(default)]
    zoom_steps: i32,
    #[serde(default)]
    is_zoomable: bool,
}

#[derive(Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
enum ControlEventJson {
    ListAppsReq {
        include_installed: bool,
    },
    ListAppsResp {
        apps: Vec<AppSummaryJson>,
    },
    StartSession {
        bundle_id: String,
        window_id: u32,
    },
    StopSession {
        window_id: u32,
    },
    Mouse {
        window_id: u32,
        normalized: bool,
        x: f32,
        y: f32,
        event_type: i32,
        button: u32,
        click_count: u32,
        modifiers: u32,
    },
    Scroll {
        window_id: u32,
        normalized: bool,
        x: f32,
        y: f32,
        delta_x: f32,
        delta_y: f32,
        is_continuous: bool,
        modifiers: u32,
        scroll_phase: u32,
        momentum_phase: u32,
    },
    Key {
        window_id: u32,
        key_code: u32,
        is_down: bool,
        is_repeat: bool,
        modifiers: u32,
    },
    TextCommit {
        window_id: u32,
        text: String,
    },
    RequestKeyframe {
        window_id: u32,
    },
    AudioControl {
        audio_enabled: bool,
        mute_host: bool,
    },
    StreamQuality {
        quality_mode: u32,
        max_long_edge: u32,
        max_fps: u32,
        max_bitrate_kbps: u32,
        prefer_hevc: bool,
        hevc_unsupported: bool,
    },
    CongestionHint {
        window_id: u32,
    },
    VideoDelivery {
        window_id: u32,
        write_fps: u32,
        queue_ms: u32,
        write_timeouts: u32,
        stream_resets: u32,
        idr_nudges: u32,
    },
    ResizeWindow {
        window_id: u32,
        width: f32,
        height: f32,
    },
    Notification {
        app_bundle_id: String,
        title: String,
        subtitle: String,
        body: String,
        timestamp_ms: u64,
    },
    BadgeUpdate {
        app_bundle_id: String,
        badge_text: String,
    },
    Cursor {
        kind: String,
        hotspot_x: f32,
        hotspot_y: f32,
    },
    WindowTopology {
        windows: Vec<WindowSummaryJson>,
    },
    ClipboardSync {
        content_hash: String,
        clip_kind: i32,
        text: String,
        mime_type: String,
        image_b64: String,
    },
    FileDrop {
        window_id: u32,
        x: f32,
        y: f32,
        blob_id: String,
        local_path: String,
        total_bytes: u64,
    },
    FileTransferProgress {
        window_id: u32,
        x: f32,
        y: f32,
        blob_id: String,
        filename: String,
        received_bytes: u64,
        total_bytes: u64,
        transfer_state: u32,
    },
    LinkQuality {
        link_mode: String,
        rtt_ms: u32,
        remote_addr: String,
        peer_os: String,
    },
    MobileViewport {
        enabled: bool,
        canvas_width_pt: f32,
        canvas_height_pt: f32,
        device_pixel_ratio: f32,
        preferred_base_width: u32,
        device_kind: String,
        target_window_id: u32,
        font_zoom_delta: i32,
        has_default_zoom_override: bool,
        default_zoom_steps: i32,
        height_overflow_policy: u32,
        defer_restore_until_disconnect: bool,
        has_disconnect_grace_override: bool,
        disconnect_grace_secs: u32,
        force_restore_all: bool,
    },
    AppAction {
        action: i32,
        bundle_id: String,
        pid: u32,
        window_id: u32,
    },
    #[serde(rename = "dingpin_ext")]
    DingPinExt {
        kind: String,
        payload_json: String,
    },
    #[serde(rename = "fs_response")]
    FsResponse {
        request_id: String,
        ok: bool,
        error: String,
        resolved_path: String,
        parent_path: String,
        entries: Vec<FsEntryJson>,
        entry: Option<FsEntryJson>,
        offset: u64,
        total_size: u64,
        eof: bool,
        data_b64: String,
    },
    #[serde(rename = "term_opened")]
    TermOpened {
        session_id: String,
        ok: bool,
        error: String,
        cwd: String,
        shell: String,
    },
    #[serde(rename = "term_data")]
    TermData {
        session_id: String,
        data_b64: String,
    },
    #[serde(rename = "term_closed")]
    TermClosed {
        session_id: String,
        exit_code: i32,
        reason: String,
    },
    #[serde(rename = "remote_tools_activity")]
    RemoteToolsActivity {
        tool: String,
        active: bool,
    },
    Other {
        debug: String,
    },
}

#[derive(Serialize)]
struct FsEntryJson {
    name: String,
    path: String,
    is_dir: bool,
    size: u64,
    modified_ms: u64,
    is_symlink: bool,
    read_only: bool,
}

fn fs_entry_to_json(e: &pb::FsEntry) -> FsEntryJson {
    FsEntryJson {
        name: e.name.clone(),
        path: e.path.clone(),
        is_dir: e.is_dir,
        size: e.size,
        modified_ms: e.modified_ms,
        is_symlink: e.is_symlink,
        read_only: e.read_only,
    }
}

// Tally 1.x iOS sends fractions, whereas Android and Web use window points.
// Resolve the legacy convention once per event, bound to its own session. Never
// infer units from the value: (0.5, 0.5) is a valid sub-point location too.
fn envelope_to_json(env: &pb::ControlEnvelope, peer_os: &str) -> String {
    let normalized = peer_os == "ios";
    let evt = match &env.payload {
        Some(pb::control_envelope::Payload::ListAppsReq(req)) => ControlEventJson::ListAppsReq {
            include_installed: req.include_installed,
        },
        Some(pb::control_envelope::Payload::ListAppsResp(resp)) => {
            ControlEventJson::ListAppsResp {
                apps: resp
                    .apps
                    .iter()
                    .map(|a| AppSummaryJson {
                        bundle_id: a.bundle_id.clone(),
                        name: a.name.clone(),
                        pid: a.pid,
                        window_count: a.window_count,
                        icon_png_b64: a.icon_png_b64.clone(),
                        is_installed_only: a.is_installed_only,
                        mru_rank: a.mru_rank,
                        windows: a
                            .windows
                            .iter()
                            .map(|w| AppWindowBriefJson {
                                window_id: w.window_id,
                                title: w.title.clone(),
                                is_minimized: w.is_minimized,
                                is_fullscreen: w.is_fullscreen,
                                location_hint: w.location_hint.clone(),
                            })
                            .collect(),
                        english_name: a.english_name.clone(),
                        cannot_quit: a.cannot_quit,
                        zoom_steps: a.zoom_steps,
                        is_zoomable: a.is_zoomable,
                    })
                    .collect(),
            }
        }
        Some(pb::control_envelope::Payload::StartSession(req)) => ControlEventJson::StartSession {
            bundle_id: req.bundle_id.clone(),
            window_id: req.window_id,
        },
        Some(pb::control_envelope::Payload::StopSession(req)) => ControlEventJson::StopSession {
            window_id: req.window_id,
        },
        Some(pb::control_envelope::Payload::MouseEvent(m)) => ControlEventJson::Mouse {
            window_id: m.window_id,
            normalized,
            x: m.x,
            y: m.y,
            event_type: m.r#type,
            button: m.button,
            click_count: m.click_count,
            modifiers: m.modifiers,
        },
        Some(pb::control_envelope::Payload::ScrollEvent(s)) => ControlEventJson::Scroll {
            window_id: s.window_id,
            normalized,
            x: s.x,
            y: s.y,
            delta_x: s.delta_x,
            delta_y: s.delta_y,
            is_continuous: s.is_continuous,
            modifiers: s.modifiers,
            scroll_phase: s.scroll_phase,
            momentum_phase: s.momentum_phase,
        },
        Some(pb::control_envelope::Payload::KeyEvent(k)) => ControlEventJson::Key {
            window_id: k.window_id,
            key_code: k.key_code,
            is_down: k.is_down,
            is_repeat: k.is_repeat,
            modifiers: k.modifiers,
        },
        Some(pb::control_envelope::Payload::TextCommit(t)) => ControlEventJson::TextCommit {
            window_id: t.window_id,
            text: t.text.clone(),
        },
        Some(pb::control_envelope::Payload::RequestKeyframe(r)) => {
            ControlEventJson::RequestKeyframe {
                window_id: r.window_id,
            }
        }
        Some(pb::control_envelope::Payload::AudioControl(ac)) => ControlEventJson::AudioControl {
            audio_enabled: ac.enabled,
            mute_host: ac.mute_host,
        },
        Some(pb::control_envelope::Payload::StreamQuality(sq)) => ControlEventJson::StreamQuality {
            quality_mode: sq.quality_mode,
            max_long_edge: sq.max_long_edge,
            max_fps: sq.max_fps,
            max_bitrate_kbps: sq.max_bitrate_kbps,
            prefer_hevc: sq.prefer_hevc,
            hevc_unsupported: sq.hevc_unsupported,
        },
        Some(pb::control_envelope::Payload::Notification(n)) => ControlEventJson::Notification {
            app_bundle_id: n.app_bundle_id.clone(),
            title: n.title.clone(),
            subtitle: n.subtitle.clone(),
            body: n.body.clone(),
            timestamp_ms: n.timestamp_ms,
        },
        Some(pb::control_envelope::Payload::BadgeUpdate(b)) => ControlEventJson::BadgeUpdate {
            app_bundle_id: b.app_bundle_id.clone(),
            badge_text: b.badge_text.clone(),
        },
        Some(pb::control_envelope::Payload::CursorUpdate(c)) => ControlEventJson::Cursor {
            kind: c.kind.clone(),
            hotspot_x: c.hotspot_x,
            hotspot_y: c.hotspot_y,
        },
        Some(pb::control_envelope::Payload::WindowTopology(wt)) => {
            ControlEventJson::WindowTopology {
                windows: wt
                    .windows
                    .iter()
                    .map(|w| WindowSummaryJson {
                        window_id: w.window_id,
                        bundle_id: w.bundle_id.clone(),
                        parent_window_id: w.parent_window_id,
                        kind: w.kind,
                        rel_x: w.rel_x,
                        rel_y: w.rel_y,
                        width: w.width,
                        height: w.height,
                        title: w.title.clone(),
                        icon_png_b64: w.icon_png_b64.clone(),
                    })
                    .collect(),
            }
        }
        Some(pb::control_envelope::Payload::ResizeWindow(rw)) => ControlEventJson::ResizeWindow {
            window_id: rw.window_id,
            width: rw.width,
            height: rw.height,
        },
        Some(pb::control_envelope::Payload::ClipboardSync(cb)) => ControlEventJson::ClipboardSync {
            content_hash: cb.content_hash.clone(),
            clip_kind: cb.kind,
            text: cb.text.clone(),
            mime_type: cb.mime_type.clone(),
            image_b64: if cb.image_data.is_empty() {
                String::new()
            } else {
                BASE64_STD.encode(&cb.image_data)
            },
        },
        Some(pb::control_envelope::Payload::FileDrop(fd)) => {
            if fd.state == 0 {
                ControlEventJson::FileDrop {
                    window_id: fd.window_id,
                    x: fd.x,
                    y: fd.y,
                    blob_id: fd.blob_id.clone(),
                    local_path: fd.filename.clone(),
                    total_bytes: fd.total_bytes,
                }
            } else {
                ControlEventJson::FileTransferProgress {
                    window_id: fd.window_id,
                    x: fd.x,
                    y: fd.y,
                    blob_id: fd.blob_id.clone(),
                    filename: fd.filename.clone(),
                    received_bytes: fd.received_bytes,
                    total_bytes: fd.total_bytes,
                    transfer_state: fd.state,
                }
            }
        }
        Some(pb::control_envelope::Payload::MobileViewport(mv)) => {
            ControlEventJson::MobileViewport {
                enabled: mv.enabled,
                canvas_width_pt: mv.canvas_width_pt,
                canvas_height_pt: mv.canvas_height_pt,
                device_pixel_ratio: mv.device_pixel_ratio,
                preferred_base_width: mv.preferred_base_width,
                device_kind: mv.device_kind.clone(),
                target_window_id: mv.target_window_id,
                font_zoom_delta: mv.font_zoom_delta,
                has_default_zoom_override: mv.has_default_zoom_override,
                default_zoom_steps: mv.default_zoom_steps,
                height_overflow_policy: mv.height_overflow_policy,
                defer_restore_until_disconnect: mv.defer_restore_until_disconnect,
                has_disconnect_grace_override: mv.has_disconnect_grace_override,
                disconnect_grace_secs: mv.disconnect_grace_secs,
                force_restore_all: mv.force_restore_all,
            }
        }
        Some(pb::control_envelope::Payload::AppAction(aa)) => ControlEventJson::AppAction {
            action: aa.action,
            bundle_id: aa.bundle_id.clone(),
            pid: aa.pid,
            window_id: aa.window_id,
        },
        Some(pb::control_envelope::Payload::DingpinExt(ext)) => ControlEventJson::DingPinExt {
            kind: ext.kind.clone(),
            payload_json: ext.payload_json.clone(),
        },
        Some(pb::control_envelope::Payload::FsResp(resp)) => ControlEventJson::FsResponse {
            request_id: resp.request_id.clone(),
            ok: resp.ok,
            error: resp.error.clone(),
            resolved_path: resp.resolved_path.clone(),
            parent_path: resp.parent_path.clone(),
            entries: resp.entries.iter().map(fs_entry_to_json).collect(),
            entry: resp.entry.as_ref().map(fs_entry_to_json),
            offset: resp.offset,
            total_size: resp.total_size,
            eof: resp.eof,
            data_b64: if resp.data.is_empty() {
                String::new()
            } else {
                base64::engine::general_purpose::STANDARD.encode(&resp.data)
            },
        },
        Some(pb::control_envelope::Payload::TermOpened(o)) => ControlEventJson::TermOpened {
            session_id: o.session_id.clone(),
            ok: o.ok,
            error: o.error.clone(),
            cwd: o.cwd.clone(),
            shell: o.shell.clone(),
        },
        Some(pb::control_envelope::Payload::TermData(d)) => ControlEventJson::TermData {
            session_id: d.session_id.clone(),
            data_b64: base64::engine::general_purpose::STANDARD.encode(&d.data),
        },
        Some(pb::control_envelope::Payload::TermClosed(c)) => ControlEventJson::TermClosed {
            session_id: c.session_id.clone(),
            exit_code: c.exit_code,
            reason: c.reason.clone(),
        },
        other => ControlEventJson::Other {
            debug: format!("{other:?}"),
        },
    };
    serde_json::to_string(&evt).unwrap_or_else(|_| "{}".to_string())
}

fn emit_status(cb: Option<OpenUUStatusCallback>, ctx: SendPtr, msg: &str) {
    if let Some(cb) = cb {
        let public_message = crate::wan::redact_managed_server_addresses(msg);
        if let Ok(cstr) = CString::new(public_message.as_bytes()) {
            cb(ctx.as_ptr(), cstr.as_ptr());
        }
    }
}

fn format_progress_status(
    stage: &str,
    state: &str,
    local_nat: Option<&str>,
    remote_nat: Option<&str>,
    detail: &str,
) -> String {
    let mut s = format!("progress|stage={stage}|state={state}");
    if let Some(ln) = local_nat.filter(|v| !v.is_empty()) {
        s.push_str(&format!("|local_nat={ln}"));
    }
    if let Some(rn) = remote_nat.filter(|v| !v.is_empty()) {
        s.push_str(&format!("|remote_nat={rn}"));
    }
    if !detail.is_empty() {
        s.push_str(&format!("|detail={detail}"));
    }
    s
}

fn is_free_blocked_by_managed_relay(
    is_cloud_managed: bool,
    wan: &WanConfig,
    has_manual_relay_override: bool,
    extra_relays: &[iroh::RelayUrl],
) -> bool {
    if !is_cloud_managed
        || has_manual_relay_override
        || wan.direct_only_no_relay
        || !wan.relay_auth_token.trim().is_empty()
    {
        return false;
    }
    let default_relay = WanConfig::default().relay_url;
    let default_trimmed = default_relay.trim().trim_end_matches('/');
    if default_trimmed.is_empty() {
        // In cloud-managed builds with empty compiled relay_url, any Free user without
        // a manual self-hosted override and without a Pro lease should see requires_pro.
        return extra_relays.is_empty();
    }
    extra_relays
        .iter()
        .any(|u| u.as_str().trim_end_matches('/') == default_trimmed)
}

fn should_report_host_offline_after_direct_fail(coord_online: Option<bool>) -> bool {
    coord_online == Some(false)
}

fn is_p2p_host_not_listening_failure(host_listening: bool, reason: &str) -> bool {
    !host_listening && reason == "host is not listening for coord punch"
}

fn should_report_host_offline_instead_of_requires_pro(
    coord_online: Option<bool>,
    p2p_host_not_listening: bool,
) -> bool {
    coord_online == Some(false) || p2p_host_not_listening
}

fn emit_control_json(cb: Option<OpenUUControlCallback>, ctx: SendPtr, evt: &ControlEventJson) {
    if let Some(cb) = cb {
        if let Ok(json) = serde_json::to_string(evt) {
            if let Ok(cstr) = CString::new(json) {
                cb(ctx.as_ptr(), cstr.as_ptr());
            }
        }
    }
}

// Closing a QUIC connection does not clear its already buffered callbacks.
// A weak identity check lets old readers exit without extending session life.
fn is_current_session<T>(slot: &Mutex<Option<Arc<T>>>, expected: &std::sync::Weak<T>) -> bool {
    slot.lock().ok().is_some_and(|g| {
        g.as_ref().is_some_and(|s| std::ptr::eq(Arc::as_ptr(s), expected.as_ptr()))
    })
}

/// Installs `session` into `active_session` BEFORE emitting `connected_msg`, ensuring any immediate
/// `openuu_send_app_list_json` / `openuu_request_app_list` triggered from `on_status` finds the live session,
/// then spawns control/video/audio forwarders and periodic link-quality observers.
fn attach_session_callbacks(
    session: Arc<PeerSession>,
    mut channels: IncomingChannels,
    active_session: Arc<SessionSlot>,
    audio_cb_slot: AudioCbSlot,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    ctx: SendPtr,
    connected_msg: &str,
    disconnect_msg: &'static str,
    iroh_client_lease: Option<SharedIrohClientLease>,
) {
    // The host advances its capture generation synchronously in on_status.
    // Do not let a retiring encoder write into the newly published session.
    let lifecycle = active_session.lifecycle.lock().unwrap();
    session.switching_capture.store(true, Ordering::Release);
    if let Ok(mut guard) = active_session.current.lock() {
        if let Some(prev) = guard.replace(Arc::clone(&session)) {
            prev.close();
        }
    }

    if !connected_msg.is_empty() {
        emit_status(on_status, ctx, connected_msg);
    }

    session.switching_capture.store(false, Ordering::Release);
    let identity = Arc::downgrade(&session);
    let current = move |slot: &SessionSlot| is_current_session(&slot.current, &identity);
    if !current(&active_session) {
        return;
    }

    // Emit initial link quality immediately
    let initial_link = session.link_telemetry();
    let peer_os_str = session.peer_os().to_string();
    emit_control_json(
        on_control,
        ctx,
        &ControlEventJson::LinkQuality {
            link_mode: initial_link.mode.as_str().to_string(),
            rtt_ms: initial_link.rtt_ms,
            remote_addr: initial_link.remote_addr.clone(),
            peer_os: peer_os_str.clone(),
        },
    );
    drop(lifecycle);

    let network_change = iroh_client_lease
        .as_ref()
        .map(|lease| Arc::clone(&lease.0.network_change_notify));
    let session_alive = Arc::new(AtomicBool::new(true));
    let alive_ctrl = Arc::clone(&session_alive);
    let session_for_ctrl = Arc::clone(&session);
    let active_for_ctrl = Arc::clone(&active_session);
    let current_ctrl = current.clone();
    tokio::spawn(async move {
        let _iroh_client_lease = iroh_client_lease;
        let pty_mgr = Arc::new(crate::pty_service::SessionPtyManager::default());
        if let Ok(mut g) = active_for_ctrl.active_pty_mgr.lock() {
            if let Some(prev) = g.replace(Arc::clone(&pty_mgr)) {
                prev.close_all();
            }
        }
        let rt_handle = tokio::runtime::Handle::current();
        loop {
            // A video producer can hold the host's capture lock across the FFI call.
            // Deliver local feedback here, never inline on that producer's stack.
            let env = tokio::select! {
                biased;
                event = channels.control_rx.recv() => match event {
                    Some(env) => env,
                    None => break,
                },
                Some((window_id, lifetime)) = channels.congestion_rx.recv() => {
                    if !current_ctrl(&active_for_ctrl) { break; }
                    if lifetime.has_changed().is_ok() {
                        emit_control_json(on_control, ctx, &ControlEventJson::CongestionHint { window_id });
                    }
                    continue;
                }
            };
            match &env.payload {
                Some(pb::control_envelope::Payload::StopSession(req)) => {
                    session_for_ctrl.stop_video_window(req.window_id);
                }
                Some(pb::control_envelope::Payload::FsReq(req)) => {
                    let policy = active_for_ctrl
                        .remote_tools_policy
                        .read()
                        .map(|g| g.clone())
                        .unwrap_or_default();
                    let req_cloned = req.clone();
                    let sess = Arc::clone(&session_for_ctrl);
                    if policy.files_allowed() {
                        emit_control_json(
                            on_control,
                            ctx,
                            &ControlEventJson::RemoteToolsActivity {
                                tool: "files".to_string(),
                                active: true,
                            },
                        );
                    }
                    tokio::spawn(async move {
                        let resp = tokio::task::spawn_blocking(move || {
                            crate::fs_service::handle_fs_request(&req_cloned, &policy)
                        })
                        .await
                        .unwrap_or_else(|_| pb::FsResponse {
                            request_id: String::new(),
                            ok: false,
                            error: "internal_fs_error".to_string(),
                            ..Default::default()
                        });
                        let reply = pb::ControlEnvelope {
                            seq: 0,
                            payload: Some(pb::control_envelope::Payload::FsResp(resp)),
                        };
                        let _ = sess.send_control(&reply).await;
                    });
                    continue;
                }
                Some(pb::control_envelope::Payload::TermOpen(req)) => {
                    let policy = active_for_ctrl
                        .remote_tools_policy
                        .read()
                        .map(|g| g.clone())
                        .unwrap_or_default();
                    let sess = Arc::clone(&session_for_ctrl);
                    let handle = rt_handle.clone();
                    let sink: crate::pty_service::TermOutputSink = Arc::new(move |out_env| {
                        let s = Arc::clone(&sess);
                        handle.spawn(async move {
                            let _ = s.send_control(&out_env).await;
                        });
                    });
                    pty_mgr.open(req, &policy, sink);
                    if policy.terminal_allowed() && pty_mgr.active_count() > 0 {
                        emit_control_json(
                            on_control,
                            ctx,
                            &ControlEventJson::RemoteToolsActivity {
                                tool: "terminal".to_string(),
                                active: true,
                            },
                        );
                    }
                    continue;
                }
                Some(pb::control_envelope::Payload::TermData(td)) => {
                    let policy = active_for_ctrl
                        .remote_tools_policy
                        .read()
                        .map(|g| g.clone())
                        .unwrap_or_default();
                    if policy.host_enabled {
                        if policy.allow_terminal {
                            let mgr = Arc::clone(&pty_mgr);
                            let sid = td.session_id.clone();
                            let data = td.data.clone();
                            tokio::task::spawn_blocking(move || mgr.write_input(&sid, &data));
                        }
                        continue;
                    }
                    // On the client side (`host_enabled == false`), TermData flows Host -> Client
                    // and is forwarded to `on_control`.
                }
                Some(pb::control_envelope::Payload::TermResize(tr)) => {
                    pty_mgr.resize(&tr.session_id, tr.cols, tr.rows);
                    continue;
                }
                Some(pb::control_envelope::Payload::TermClose(tc)) => {
                    pty_mgr.close(&tc.session_id);
                    if pty_mgr.active_count() == 0 {
                        emit_control_json(
                            on_control,
                            ctx,
                            &ControlEventJson::RemoteToolsActivity {
                                tool: "terminal".to_string(),
                                active: false,
                            },
                        );
                    }
                    continue;
                }
                Some(pb::control_envelope::Payload::TermCredit(tc)) => {
                    pty_mgr.add_credit(&tc.session_id, tc.add_bytes);
                    continue;
                }
                _ => {}
            }
            if let Some(cb) = on_control {
                let json = envelope_to_json(&env, session_for_ctrl.peer_os());
                if let Ok(cstr) = CString::new(json) {
                    if !current_ctrl(&active_for_ctrl) {
                        break;
                    }
                    cb(ctx.as_ptr(), cstr.as_ptr());
                }
            }
        }
        pty_mgr.close_all();
        if let Ok(mut g) = active_for_ctrl.active_pty_mgr.lock() {
            if g.as_ref().is_some_and(|cur| Arc::ptr_eq(cur, &pty_mgr)) {
                g.take();
            }
        }
        alive_ctrl.store(false, Ordering::Relaxed);
        // Only clear `active_session` and emit `disconnect_msg` if THIS session is still the
        // active one. A replaced session (or one already closed via `openuu_disconnect` /
        // `openuu_stop_host`) must not emit a spurious disconnect that tears down a live successor.
        let _lifecycle = active_for_ctrl.lifecycle.lock().unwrap();
        let was_active = active_for_ctrl
            .current
            .lock()
            .ok()
            .map(|mut guard| {
                if guard
                    .as_ref()
                    .map(|cur| Arc::ptr_eq(cur, &session_for_ctrl))
                    .unwrap_or(false)
                {
                    guard.take();
                    true
                } else {
                    false
                }
            })
            .unwrap_or(false);
        if was_active {
            active_for_ctrl.ended_notify.notify_waiters();
            let status = if disconnect_msg == "disconnected from host" && session_for_ctrl.timed_out() {
                "disconnected from host: timeout"
            } else {
                disconnect_msg
            };
            emit_status(on_status, ctx, status);
        }
    });

    let received_video = Arc::new(AtomicBool::new(false));
    let video_seen = Arc::clone(&received_video);
    let video_received_once = Arc::new(AtomicBool::new(false));
    let first_video = Arc::clone(&video_received_once);
    let active_for_video = Arc::clone(&active_session);
    let current_video = current.clone();
    tokio::spawn(async move {
        while let Some(frame) = channels.video_rx.recv().await {
            if !current_video(&active_for_video) {
                break;
            }
            video_seen.store(true, Ordering::Relaxed);
            first_video.store(true, Ordering::Relaxed);
            if let Some(cb) = on_video {
                cb(
                    ctx.as_ptr(),
                    frame.codec as u8,
                    frame.flags,
                    frame.window_id,
                    frame.timestamp_us,
                    frame.width,
                    frame.height,
                    frame.payload.as_ptr(),
                    frame.payload.len(),
                );
            }
        }
    });

    let active_for_audio = Arc::clone(&active_session);
    tokio::spawn(async move {
        while let Some(frame) = channels.audio_rx.recv().await {
            if !current(&active_for_audio) {
                break;
            }
            let entry = audio_cb_slot.lock().ok().and_then(|g| *g);
            if let Some((cb, audio_ctx)) = entry {
                cb(
                    audio_ctx.as_ptr(),
                    frame.codec as u8,
                    frame.flags,
                    frame.channels,
                    frame.sample_rate,
                    frame.timestamp_us,
                    frame.payload.as_ptr(),
                    frame.payload.len(),
                );
            }
        }
    });

    // Link path & RTT monitor (detects seamless Relay -> Direct P2P upgrade!)
    let active_for_link = Arc::clone(&active_session);
    tokio::spawn(async move {
        let mut last_mode = initial_link.mode;
        let mut last_rtt = initial_link.rtt_ms;
        let mut delivery_start = Instant::now();
        let mut was_streaming = false;
        let mut last_refresh: Option<Instant> = None;
        loop {
            let mut paths_opt = session
                .iroh_connection()
                .filter(|_| !session.is_webrtc_p2p_active())
                .map(|conn| {
                    let was_relay = last_mode == LinkMode::WanRelay;
                    (conn.paths_stream(), was_relay)
                });
            // Keep the idle polling interval; only accelerate during LAN video.
            let streaming = session.video_active() || received_video.swap(false, Ordering::Relaxed);
            let fast = last_mode == LinkMode::Lan && (streaming || was_streaming);
            was_streaming = streaming;
            let (network_changed, paths_closed) = tokio::select! {
                _ = tokio::time::sleep(Duration::from_millis(if fast { 250 } else { 2000 })) => (false, false),
                _ = async {
                    match &network_change {
                        Some(notify) => notify.notified().await,
                        None => std::future::pending().await,
                    }
                } => (true, false),
                ended = async {
                    match &mut paths_opt {
                        Some((paths, was_relay)) => paths
                            .wait_any(|p| p.is_selected() && p.is_relay() != *was_relay)
                            .await
                            .is_none(),
                        None => std::future::pending().await,
                    }
                } => (false, ended),
            };
            if paths_closed || !session_alive.load(Ordering::Relaxed) {
                break;
            }
            let still_active = active_for_link
                .current
                .lock()
                .ok()
                .and_then(|g| g.as_ref().map(|cur| Arc::ptr_eq(cur, &session)))
                .unwrap_or(false);
            if !still_active {
                break;
            }
            if network_changed {
                session.request_holepunch_retry();
                if video_received_once.load(Ordering::Relaxed)
                    && last_refresh.is_none_or(|at| at.elapsed() >= Duration::from_secs(2))
                    && session.refresh_video_after_network_change().is_ok()
                {
                    last_refresh = Some(Instant::now());
                }
            }
            let elapsed = delivery_start.elapsed();
            if elapsed >= Duration::from_secs(1) {
                delivery_start = Instant::now();
                for snap in session.take_video_delivery(elapsed) {
                    if !is_current_session(&active_for_link.current, &Arc::downgrade(&session)) { break; }
                    emit_control_json(on_control, ctx, &ControlEventJson::VideoDelivery {
                        window_id: snap.window_id,
                        write_fps: snap.write_fps,
                        queue_ms: snap.queue_ms,
                        write_timeouts: snap.write_timeouts,
                        stream_resets: snap.stream_resets,
                        idr_nudges: snap.idr_nudges,
                    });
                }
            }
            let cur = session.link_telemetry();
            let rtt_diff = cur.rtt_ms.abs_diff(last_rtt);
            if cur.mode != last_mode || rtt_diff >= 8 {
                last_mode = cur.mode;
                last_rtt = cur.rtt_ms;
                emit_control_json(
                    on_control,
                    ctx,
                    &ControlEventJson::LinkQuality {
                        link_mode: cur.mode.as_str().to_string(),
                        rtt_ms: cur.rtt_ms,
                        remote_addr: cur.remote_addr,
                        peer_os: peer_os_str.clone(),
                    },
                );
            }
        }
    });
}

#[cfg(target_os = "android")]
static ANDROID_TLS_INIT: AtomicBool = AtomicBool::new(false);
#[cfg(target_os = "android")]
static ANDROID_IROH_JNI_CONTEXT: OnceLock<jni::objects::Global<jni::objects::JObject<'static>>> =
    OnceLock::new();
#[cfg(target_os = "android")]
static ANDROID_IROH_INSTALLED: AtomicBool = AtomicBool::new(false);

#[no_mangle]
pub unsafe extern "C" fn openuu_init_android_tls(
    jni_env: *mut c_void,
    app_context: *mut c_void,
) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        #[cfg(target_os = "android")]
        {
            if jni_env.is_null() || app_context.is_null() {
                return -1;
            }
            if ANDROID_TLS_INIT.load(Ordering::Acquire)
                && ANDROID_IROH_INSTALLED.load(Ordering::Acquire)
            {
                return 0;
            }
            let mut unowned_env = jni::EnvUnowned::from_raw(jni_env as *mut jni::sys::JNIEnv);
            let ok = unowned_env
                .with_env(|env| -> Result<bool, jni::errors::Error> {
                    let context =
                        jni::objects::JObject::from_raw(env, app_context as jni::sys::jobject);
                    // Create a process-lifetime global ref before passing a local ref into
                    // `rustls_platform_verifier::android::init_with_env` (which takes JObject by value).
                    let global_ctx = env.new_global_ref(&context)?;
                    let local_for_tls = env.new_local_ref(&global_ctx)?;
                    // Keep caller's raw jobject alive (it is owned by the JNI frame).
                    std::mem::forget(context);
                    if !ANDROID_TLS_INIT.load(Ordering::Acquire) {
                        rustls_platform_verifier::android::init_with_env(env, local_for_tls)?;
                        ANDROID_TLS_INIT.store(true, Ordering::Release);
                    }
                    let vm_ptr = env.get_java_vm()?.get_raw().cast::<c_void>();
                    let stored = ANDROID_IROH_JNI_CONTEXT.get_or_init(|| global_ctx);
                    if ANDROID_IROH_INSTALLED
                        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
                        .is_ok()
                    {
                        // `iroh 1.5` default DnsResolver calls `ndk_context::android_context()`.
                        // Without this install, `panic = "abort"` crashes Android on first Iroh dial.
                        unsafe {
                            iroh::dns::install_android_jni_context(
                                vm_ptr,
                                stored.as_raw().cast::<c_void>(),
                            );
                        }
                    }
                    Ok(true)
                })
                .resolve::<jni::errors::LogErrorAndDefault>();
            if ok {
                0
            } else {
                -2
            }
        }
        #[cfg(not(target_os = "android"))]
        {
            let _ = (jni_env, app_context);
            0
        }
    }))
    .unwrap_or(-99)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_set_app_dirs(
    config_dir: *const c_char,
    cache_dir: *const c_char,
) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let cfg = if config_dir.is_null() {
            None
        } else {
            match CStr::from_ptr(config_dir).to_str() {
                Ok(s) if !s.trim().is_empty() => Some(PathBuf::from(s.trim())),
                Ok(_) => None,
                Err(_) => return -1,
            }
        };
        let cache = if cache_dir.is_null() {
            None
        } else {
            match CStr::from_ptr(cache_dir).to_str() {
                Ok(s) if !s.trim().is_empty() => Some(PathBuf::from(s.trim())),
                Ok(_) => None,
                Err(_) => return -2,
            }
        };
        crate::identity::set_global_app_dirs(cfg, cache);
        0
    }))
    .unwrap_or(-99)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_runtime_create(device_name: *const c_char) -> *mut OpenUURuntime {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        crate::transport::init_crypto();
        let name = if device_name.is_null() {
            None
        } else {
            CStr::from_ptr(device_name)
                .to_str()
                .ok()
                .filter(|s| !s.is_empty())
                .map(String::from)
        };
        let Some(tokio_rt) = shared_tokio_runtime() else {
            return std::ptr::null_mut();
        };
        let Some((identity, discovery, shared_iroh)) = shared_identity_and_discovery(None, name)
        else {
            return std::ptr::null_mut();
        };
        let rt = Box::new(OpenUURuntime {
            tokio_rt,
            identity,
            discovery,
            host_endpoint: Mutex::new(None),
            shared_iroh,
            host_iroh_lease: Mutex::new(None),
            host_stop_tx: Mutex::new(None),
            active_session: Arc::new(SessionSlot::default()),
            last_connected_peer: Arc::new(Mutex::new(String::new())),
            connect_attempt_seq: Arc::new(AtomicU64::new(0)),
            pending_connect_abort: Mutex::new(None),
            diag_attempt_seq: Arc::new(AtomicU64::new(0)),
            pending_diag_abort: Mutex::new(None),
            host_diag_state: Arc::new(std::sync::RwLock::new(HostDiagSnapshot::default())),
            audio_cb: Arc::new(Mutex::new(None)),
            host_ticket: Arc::new(Mutex::new(String::new())),
            coord_status: Arc::new(Mutex::new("未启动".to_string())),
            host_running: Arc::new(AtomicBool::new(false)),
            pin_limiter: PinRateLimiter::default(),
            seq: AtomicU64::new(10),
        });
        Box::into_raw(rt)
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn openuu_runtime_create_with_dir(
    device_name: *const c_char,
    config_dir: *const c_char,
) -> *mut OpenUURuntime {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        crate::transport::init_crypto();
        let name = if device_name.is_null() {
            None
        } else {
            CStr::from_ptr(device_name)
                .to_str()
                .ok()
                .filter(|s| !s.is_empty())
                .map(String::from)
        };
        let dir_path = if config_dir.is_null() {
            None
        } else {
            CStr::from_ptr(config_dir)
                .to_str()
                .ok()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(PathBuf::from)
        };
        let Some(tokio_rt) = shared_tokio_runtime() else {
            return std::ptr::null_mut();
        };
        let Some((identity, discovery, shared_iroh)) =
            shared_identity_and_discovery(dir_path.as_deref(), name)
        else {
            return std::ptr::null_mut();
        };
        let rt = Box::new(OpenUURuntime {
            tokio_rt,
            identity,
            discovery,
            host_endpoint: Mutex::new(None),
            shared_iroh,
            host_iroh_lease: Mutex::new(None),
            host_stop_tx: Mutex::new(None),
            active_session: Arc::new(SessionSlot::default()),
            last_connected_peer: Arc::new(Mutex::new(String::new())),
            connect_attempt_seq: Arc::new(AtomicU64::new(0)),
            pending_connect_abort: Mutex::new(None),
            diag_attempt_seq: Arc::new(AtomicU64::new(0)),
            pending_diag_abort: Mutex::new(None),
            host_diag_state: Arc::new(std::sync::RwLock::new(HostDiagSnapshot::default())),
            audio_cb: Arc::new(Mutex::new(None)),
            host_ticket: Arc::new(Mutex::new(String::new())),
            coord_status: Arc::new(Mutex::new("未启动".to_string())),
            host_running: Arc::new(AtomicBool::new(false)),
            pin_limiter: PinRateLimiter::default(),
            seq: AtomicU64::new(10),
        });
        Box::into_raw(rt)
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn openuu_runtime_destroy(rt: *mut OpenUURuntime) {
    if !rt.is_null() {
        let boxed = Box::from_raw(rt);
        boxed.cancel_in_flight_connect();
        boxed.cancel_in_flight_diag();
        boxed.host_running.store(false, Ordering::SeqCst);
        boxed.signal_host_stop_and_release_lease();
        if let Ok(mut guard) = boxed.active_session.current.lock() {
            if let Some(session) = guard.take() {
                session.close();
            }
        }
        boxed.active_session.ended_notify.notify_waiters();
        let prev_refs = boxed
            .shared_iroh
            .runtime_refs
            .fetch_sub(1, Ordering::SeqCst);
        if prev_refs <= 1 {
            let shared = Arc::clone(&boxed.shared_iroh);
            boxed.tokio_rt.spawn(async move {
                close_shared_iroh_if_idle(&shared).await;
            });
        }
        drop(boxed);
    }
}

#[no_mangle]
pub unsafe extern "C" fn openuu_get_identity_json(rt: *mut OpenUURuntime) -> *mut c_char {
    if rt.is_null() {
        return std::ptr::null_mut();
    }
    let rt = &*rt;
    let id = rt.snapshot_identity();
    let host_ticket = rt
        .host_ticket
        .lock()
        .ok()
        .map(|g| g.clone())
        .unwrap_or_default();
    let coord_status = rt
        .coord_status
        .lock()
        .ok()
        .map(|g| g.clone())
        .unwrap_or_default();
    let mut trusted: Vec<TrustedPeer> = id.trusted_peers.values().cloned().collect();
    trusted.sort_by(|a, b| b.last_connected_ms.cmp(&a.last_connected_ms));

    let snap = IdentitySnapshotJson {
        device_id: id.device_id.clone(),
        device_name: id.device_name.clone(),
        device_code: id.device_code.clone(),
        formatted_code: id.formatted_device_code(),
        endpoint_id: id.endpoint_id_str(),
        cert_fingerprint: id.cert_fingerprint.clone(),
        last_connected_peer: rt
            .last_connected_peer
            .lock()
            .map(|peer| peer.clone())
            .unwrap_or_default(),
        host_ticket,
        coord_status,
        wan_config: WanConfig { relay_auth_token: String::new(), ..id.wan_config },
        trusted_peers: trusted,
    };
    let json = serde_json::to_string(&snap).unwrap_or_else(|_| "{}".to_string());
    CString::new(json)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn openuu_get_managed_wan_config_json() -> *mut c_char {
    // Applications use these public endpoints for diagnostics, settings, and updater links.
    // The relay credential always stays inside the core.
    let ep = crate::identity::managed_endpoints();
    let defaults = WanConfig::default();
    let json = serde_json::json!({
        "cloud_url": ep.cloud_url,
        "cloud_entitlement_pubkey": ep.cloud_entitlement_pubkey,
        "coord_url": defaults.coord_url,
        "relay_url": defaults.relay_url,
        "relay_configured": !defaults.relay_url.trim().is_empty(),
        "direct_domains": ep.direct_domains,
        "stun_hosts": crate::wan::default_stun_hosts(),
        "releases_page_url": ep.releases.page_url,
        "sparkle_feed_url": ep.releases.sparkle_feed_url,
        "is_cloud_managed": crate::identity::is_cloud_managed_build(),
    });
    CString::new(json.to_string())
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub extern "C" fn openuu_get_cloud_config_json() -> *mut c_char {
    let (cloud_url, pubkey) = crate::identity::cloud_config();
    let json = serde_json::json!({
        "cloud_url": cloud_url,
        "cloud_entitlement_pubkey": pubkey
    });
    CString::new(json.to_string())
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

fn decode_flexible_b64(raw: &str) -> Option<Vec<u8>> {
    use base64::engine::general_purpose::{STANDARD, STANDARD_NO_PAD, URL_SAFE, URL_SAFE_NO_PAD};
    use base64::Engine;
    let clean = raw.trim();
    if clean.is_empty() {
        return None;
    }
    URL_SAFE_NO_PAD
        .decode(clean)
        .or_else(|_| URL_SAFE.decode(clean))
        .or_else(|_| STANDARD_NO_PAD.decode(clean))
        .or_else(|_| STANDARD.decode(clean))
        .ok()
}

/// Verifies an Ed25519 signature over the exact UTF-8 bytes of `payload_b64`.
/// Returns 1 if valid, 0 if signature does not match, negative on invalid input.
#[no_mangle]
pub unsafe extern "C" fn openuu_verify_ed25519_b64(
    pubkey_b64: *const c_char,
    payload_b64: *const c_char,
    sig_b64: *const c_char,
) -> i32 {
    if pubkey_b64.is_null() || payload_b64.is_null() || sig_b64.is_null() {
        return -1;
    }
    let (Ok(pk_str), Ok(payload_str), Ok(sig_str)) = (
        CStr::from_ptr(pubkey_b64).to_str(),
        CStr::from_ptr(payload_b64).to_str(),
        CStr::from_ptr(sig_b64).to_str(),
    ) else {
        return -2;
    };
    let Some(pk_vec) = decode_flexible_b64(pk_str) else { return -3 };
    let Some(sig_vec) = decode_flexible_b64(sig_str) else { return -3 };
    let Ok(pk_arr): std::result::Result<[u8; 32], _> = pk_vec.try_into() else { return -3 };
    let Ok(sig_arr): std::result::Result<[u8; 64], _> = sig_vec.try_into() else { return -3 };
    let Ok(pk) = iroh::PublicKey::from_bytes(&pk_arr) else { return -3 };
    let sig = iroh::Signature::from_bytes(&sig_arr);
    if pk.verify(payload_str.as_bytes(), &sig).is_ok() { 1 } else { 0 }
}

/// Hot-updates cloud-issued short-lived relay credentials in memory without restarting the runtime.
/// Returns 0 if applied, 1 if skipped due to a user's manual self-hosted override, negative on error.
#[no_mangle]
pub unsafe extern "C" fn openuu_set_runtime_relay_auth_json(
    rt: *mut OpenUURuntime,
    json: *const c_char,
) -> i32 {
    if rt.is_null() || json.is_null() {
        return -1;
    }
    let rt = &*rt;
    let Ok(json_str) = CStr::from_ptr(json).to_str() else {
        return -2;
    };
    let Some(auth) = serde_json::from_str::<RuntimeRelayAuth>(json_str)
        .ok()
        .and_then(RuntimeRelayAuth::normalized)
    else {
        return -3;
    };

    let (applied, relay_changed, coord_changed, udp_re_enabled) =
        if let Ok(mut guard) = rt.identity.lock() {
            let before_relay = RelayBindKey::from_wan(&guard.wan_config);
            let before_coord = guard.wan_config.coord_url.clone();
            let before_udp_active =
                guard.wan_config.udp_relay_enabled && guard.wan_config.udp_relay_port > 0;
            let applied = auth.apply_in_memory(&mut guard);
            let after_relay = RelayBindKey::from_wan(&guard.wan_config);
            let after_coord = guard.wan_config.coord_url.clone();
            let after_udp_active =
                guard.wan_config.udp_relay_enabled && guard.wan_config.udp_relay_port > 0;
            (
                applied,
                applied && before_relay != after_relay,
                applied && before_coord != after_coord,
                applied && !before_udp_active && after_udp_active,
            )
        } else {
            return -4;
        };

    if !applied {
        return 1;
    }
    if coord_changed {
        rt.shared_iroh.network_change.send_replace(Some(Instant::now()));
        rt.shared_iroh.network_change_notify.notify_waiters();
    }
    if udp_re_enabled {
        if let Ok(g) = rt.active_session.current.lock() {
            if let Some(session) = g.as_ref() {
                session.request_holepunch_retry();
            }
        }
    }
    if relay_changed {
        rt.shared_iroh
            .relay_rotation
            .send_modify(|v| *v = v.wrapping_add(1));
        let shared = Arc::clone(&rt.shared_iroh);
        rt.tokio_rt.spawn(async move {
            close_shared_iroh_if_idle(&shared).await;
        });
    }
    0
}

/// Executes a blocking Cloud HTTP/HTTPS request using optional pinned custom CA strictly
/// for configured `pinned_ca_origins`, or system roots elsewhere.
/// Caller must call off the UI thread and free the returned JSON string via `openuu_free_string`.
#[no_mangle]
pub unsafe extern "C" fn openuu_cloud_http_request_json(request_json: *const c_char) -> *mut c_char {
    let error_json = |msg: &str| {
        let payload = serde_json::json!({ "status": 0, "body": "", "error": msg });
        CString::new(payload.to_string())
            .map(CString::into_raw)
            .unwrap_or(std::ptr::null_mut())
    };
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if request_json.is_null() {
            return error_json("null request");
        }
        let Ok(raw) = CStr::from_ptr(request_json).to_str() else {
            return error_json("invalid utf8");
        };
        let Ok(req) = serde_json::from_str::<crate::wan::CloudHttpRequest>(raw) else {
            return error_json("invalid request json");
        };
        let resp = match run_on_shared_runtime(crate::wan::execute_cloud_http_request(req)) {
            Ok(resp) => resp,
            Err(msg) => return error_json(msg),
        };
        serde_json::to_string(&resp)
            .ok()
            .and_then(|s| CString::new(s).ok())
            .map(CString::into_raw)
            .unwrap_or_else(|| error_json("response encode error"))
    }))
    .unwrap_or_else(|_| error_json("panic"))
}

unsafe fn network_settings_dir(config_dir: *const c_char) -> Option<std::path::PathBuf> {
    if config_dir.is_null() {
        return Some(DeviceIdentity::default_config_dir());
    }
    let path = CStr::from_ptr(config_dir).to_str().ok()?;
    (!path.is_empty()).then(|| std::path::PathBuf::from(path))
}

unsafe fn read_network_settings(json: *const c_char) -> Option<NetworkOverride> {
    if json.is_null() {
        return None;
    }
    serde_json::from_slice::<NetworkOverride>(CStr::from_ptr(json).to_bytes())
        .ok()?
        .normalized()
}

#[no_mangle]
pub unsafe extern "C" fn openuu_get_network_override_json(config_dir: *const c_char) -> *mut c_char {
    network_settings_dir(config_dir)
        .and_then(|dir| NetworkOverride::load(&dir).ok())
        .and_then(|settings| serde_json::to_vec(&settings).ok())
        .and_then(|json| CString::new(json).ok())
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn openuu_set_network_override_json(
    config_dir: *const c_char,
    json: *const c_char,
) -> i32 {
    let Some(settings) = read_network_settings(json) else { return -3 };
    let Some(dir) = network_settings_dir(config_dir) else { return -4 };
    if settings.save(&dir).is_ok() { 0 } else { -4 }
}

#[no_mangle]
pub unsafe extern "C" fn openuu_check_network_endpoints(json: *const c_char) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Some(settings) = read_network_settings(json) else { return -3 };
        let wan_cfg = settings.apply(false);
        run_on_shared_runtime(async move { crate::wan::check_network_endpoints(&wan_cfg).await })
            .unwrap_or(-4)
    }))
    .unwrap_or(-99)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_fetch_selfhosted_bootstrap_json(coord_url: *const c_char) -> *mut c_char {
    let error_json = |msg: &str| {
        let payload = serde_json::json!({ "ok": false, "error": msg });
        CString::new(payload.to_string())
            .map(CString::into_raw)
            .unwrap_or(std::ptr::null_mut())
    };
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if coord_url.is_null() {
            return error_json("null_coord_url");
        }
        let Ok(raw) = CStr::from_ptr(coord_url).to_str() else {
            return error_json("invalid_utf8");
        };
        let owned = raw.to_string();
        let result = match run_on_shared_runtime(async move {
            crate::wan::fetch_selfhosted_bootstrap(&owned).await
        }) {
            Ok(val) => val,
            Err(msg) => return error_json(msg),
        };
        CString::new(result.to_string())
            .map(CString::into_raw)
            .unwrap_or_else(|_| error_json("encode_error"))
    }))
    .unwrap_or_else(|_| error_json("panic"))
}

#[no_mangle]
pub extern "C" fn openuu_get_tailscale_addresses_json() -> *mut c_char {
    let addresses = local_tailscale_ips();
    CString::new(serde_json::json!(addresses).to_string())
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn openuu_set_wan_config_json(
    rt: *mut OpenUURuntime,
    wan_json: *const c_char,
) -> i32 {
    if rt.is_null() || wan_json.is_null() {
        return -1;
    }
    let rt = &*rt;
    let Ok(json_str) = CStr::from_ptr(wan_json).to_str() else {
        return -2;
    };
    #[derive(Deserialize)]
    struct WanPreferences {
        #[serde(default)]
        direct_only_no_relay: bool,
    }
    let Ok(prefs) = serde_json::from_str::<WanPreferences>(json_str) else {
        return -3;
    };
    update_wan_config(rt, |cfg| WanConfig {
        direct_only_no_relay: prefs.direct_only_no_relay,
        ..cfg.clone()
    })
}

#[cfg(test)]
fn apply_wan_config(rt: &OpenUURuntime, cfg: WanConfig) -> i32 {
    update_wan_config(rt, |_| cfg)
}

fn update_wan_config(rt: &OpenUURuntime, update: impl FnOnce(&WanConfig) -> WanConfig) -> i32 {
    let relay_changed = if let Ok(mut guard) = rt.identity.lock() {
        let cfg = update(&guard.wan_config);
        if guard.wan_config == cfg {
            return 0;
        }
        let changed = RelayBindKey::from_wan(&guard.wan_config) != RelayBindKey::from_wan(&cfg);
        if guard.set_wan_config(cfg).is_err() {
            return -4;
        }
        changed
    } else {
        return -4;
    };
    // Only reset the shared iroh endpoint when relay settings actually changed AND no host or
    // active client session is currently using it (avoids evicting our own host from the relay).
    if relay_changed {
        rt.shared_iroh
            .relay_rotation
            .send_modify(|v| *v = v.wrapping_add(1));
        let shared = Arc::clone(&rt.shared_iroh);
        rt.tokio_rt.spawn(async move {
            close_shared_iroh_if_idle(&shared).await;
        });
    }
    0
}

#[no_mangle]
pub unsafe extern "C" fn openuu_remove_trusted_peer(
    rt: *mut OpenUURuntime,
    device_id: *const c_char,
) -> i32 {
    if rt.is_null() || device_id.is_null() {
        return -1;
    }
    let rt = &*rt;
    let Ok(id_str) = CStr::from_ptr(device_id).to_str() else {
        return -2;
    };
    let Ok(mut guard) = rt.identity.lock() else {
        return -3;
    };
    match guard.remove_trusted_peer(id_str) {
        Ok(true) => 0,
        Ok(false) => 1,
        Err(_) => -4,
    }
}

#[derive(Deserialize)]
struct DeviceProbeQuery {
    #[serde(default, deserialize_with = "deserialize_null_default")]
    id: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    target: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    pin: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    endpoint_id: String,
    #[serde(default)]
    mode: ConnectionMode,
    #[serde(default)]
    port: u16,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    peer_hint: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    cert_fingerprint: String,
    #[serde(default, deserialize_with = "deserialize_null_default")]
    lan_address: String,
    #[serde(default)]
    lan_port: u16,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
struct DeviceProbeResult {
    id: String,
    online: bool,
    via: String, // "lan", "wan", "tailscale", or "offline"
    remote_name: String,
}

fn collect_lan_probe_candidates(
    q: &DeviceProbeQuery,
    raw: &str,
    norm_code: &str,
    q_ep: &str,
    cur_id: &DeviceIdentity,
    lan_peers: &[DiscoveredPeer],
) -> (Vec<(SocketAddr, Option<String>)>, String) {
    let trusted_peer = (!q_ep.is_empty())
        .then(|| {
            cur_id
                .trusted_peers
                .values()
                .find(|tp| tp.endpoint_id.eq_ignore_ascii_case(q_ep))
        })
        .flatten()
        .or_else(|| {
            cur_id.find_trusted_by_code_or_id(if norm_code.len() == 9 {
                norm_code
            } else {
                raw
            })
        })
        .or_else(|| cur_id.find_trusted_by_code_or_id(&q.peer_hint));

    let raw_fp = q.cert_fingerprint.trim();
    let expected_fp: Option<String> = if raw_fp.len() == 64 && raw_fp.bytes().all(|b| b.is_ascii_hexdigit()) {
        Some(raw_fp.to_ascii_lowercase())
    } else {
        trusted_peer.and_then(|tp| {
            let fp = tp.cert_fingerprint.trim();
            (fp.len() == 64 && fp.bytes().all(|b| b.is_ascii_hexdigit()))
                .then(|| fp.to_ascii_lowercase())
        })
    };

    let matched_mdns = lan_peers.iter().find(|p| {
        p.addresses.iter().any(|&ip| q.mode.allows_ip(ip))
            && (p.device_id == raw
                || (!norm_code.is_empty() && p.device_code == norm_code)
                || (!q_ep.is_empty() && p.endpoint_id.eq_ignore_ascii_case(q_ep))
                || (!q.peer_hint.is_empty()
                    && (p.device_id == q.peer_hint
                        || p.endpoint_id.eq_ignore_ascii_case(&q.peer_hint)))
                || p.addresses
                    .iter()
                    .any(|&ip| q.mode.allows_ip(ip) && raw.starts_with(&ip.to_string())))
    });

    let lan_name = matched_mdns
        .map(|p| p.device_name.clone())
        .unwrap_or_default();
    let mut candidates: Vec<(SocketAddr, Option<String>)> = Vec::new();
    let mut push_unique = |addr: SocketAddr, fp: Option<String>| {
        if candidates.len() >= 2 || candidates.iter().any(|(a, _)| *a == addr) {
            return;
        }
        candidates.push((addr, fp));
    };

    if let Some(lp) = matched_mdns {
        let port = if lp.port > 0 { lp.port } else { 39481 };
        // Prioritize IPv4 first for fast mobile Wi-Fi reachability.
        for &ip in lp.addresses.iter().filter(|ip| ip.is_ipv4() && q.mode.allows_ip(**ip)) {
            push_unique(SocketAddr::new(ip, port), expected_fp.clone());
        }
        for &ip in lp.addresses.iter().filter(|ip| ip.is_ipv6() && q.mode.allows_ip(**ip)) {
            push_unique(SocketAddr::new(ip, port), expected_fp.clone());
        }
    }

    // Security guard: accept a client-supplied `lan_address` hint without a live mDNS match
    // ONLY when backed by a 64-hex pinned TLS cert fingerprint (prevents DHCP reuse false positives).
    if let Ok(ip) = q.lan_address.trim().parse::<std::net::IpAddr>() {
        if q.mode.allows_ip(ip) && (matched_mdns.is_some() || expected_fp.is_some()) {
            let port = if q.lan_port > 0 {
                q.lan_port
            } else if q.port > 0 {
                q.port
            } else {
                39481
            };
            push_unique(SocketAddr::new(ip, port), expected_fp.clone());
        }
    }

    (candidates, lan_name)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_probe_devices_online(
    rt: *mut OpenUURuntime,
    queries_json: *const c_char,
    on_result: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        openuu_probe_devices_online_inner(rt, queries_json, on_result, user_ctx)
    }))
    .unwrap_or(-99)
}

unsafe fn openuu_probe_devices_online_inner(
    rt: *mut OpenUURuntime,
    queries_json: *const c_char,
    on_result: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    if rt.is_null() || queries_json.is_null() {
        return -1;
    }
    let rt_ref = &*rt;
    let Ok(json_str) = CStr::from_ptr(queries_json).to_str() else {
        return -2;
    };
    let Ok(queries) = serde_json::from_str::<Vec<DeviceProbeQuery>>(json_str) else {
        return -3;
    };
    let cur_id = rt_ref.snapshot_identity();
    let lan_peers = rt_ref
        .discovery
        .lock()
        .ok()
        .and_then(|g| g.as_ref().map(|d| d.list_peers()))
        .unwrap_or_default();
    let ctx = SendPtr::new(user_ctx);

    rt_ref.tokio_rt.spawn(async move {
        let coord_url = cur_id.wan_config.coord_url.trim().to_string();
        let allow_insecure = cur_id.wan_config.allow_insecure_tls;

        struct StandardProbePlan {
            id: String,
            lan_name: String,
            lan_candidates: Vec<(SocketAddr, Option<String>)>,
            has_wan_query: bool,
        }

        let mut std_plans: Vec<StandardProbePlan> = Vec::new();
        let mut wan_pending: Vec<BatchProbeQueryItem> = Vec::new();
        let mut tailnet_pending = tokio::task::JoinSet::new();
        let mut lan_pending = tokio::task::JoinSet::new();
        let probe_limit = Arc::new(tokio::sync::Semaphore::new(8));
        let cur_id = Arc::new(cur_id);

        for q in queries {
            let raw = q.target.trim().to_string();
            if q.mode == ConnectionMode::Tailscale {
                let identity = cur_id.clone();
                let probe_limit = probe_limit.clone();
                tailnet_pending.spawn(async move {
                    let _permit = probe_limit.acquire().await;
                    let port = if q.port == 0 { 39481 } else { q.port };
                    let mut result = DeviceProbeResult {
                        id: q.id,
                        online: false,
                        via: "offline".into(),
                        remote_name: String::new(),
                    };
                    if let Ok(addr) = tailscale_socket(&raw, port) {
                        let fp = ConnectionOptions {
                            peer_hint: q.peer_hint,
                            cert_fingerprint: q.cert_fingerprint,
                            ..ConnectionOptions::default()
                        }
                        .fingerprint(&identity, addr);
                        if let Ok(Ok((session, _, ack, _, _))) = tokio::time::timeout(
                            Duration::from_secs(3),
                            connect_to_host_pinned_with_options(&identity, addr, &q.pin, fp, true),
                        )
                        .await
                        {
                            session.close();
                            result.online = true;
                            result.via = "tailscale".into();
                            result.remote_name = ack.device_name;
                        }
                    }
                    result
                });
                continue;
            }
            let norm_code = if raw.starts_with(TICKET_PREFIX) {
                OpenUUTicket::decode(&raw)
                    .map(|t| normalize_device_code(&t.device_code))
                    .unwrap_or_default()
            } else {
                normalize_device_code(&raw)
            };
            let q_ep = q.endpoint_id.trim().to_string();
            let (lan_candidates, lan_name) =
                collect_lan_probe_candidates(&q, &raw, &norm_code, &q_ep, &cur_id, &lan_peers);

            if !lan_candidates.is_empty() {
                let id_copy = q.id.clone();
                let cands_copy = lan_candidates.clone();
                let probe_limit = probe_limit.clone();
                lan_pending.spawn(async move {
                    let _permit = probe_limit.acquire().await;
                    for (addr, fp) in cands_copy {
                        if probe_lan_host_reachable(
                            addr,
                            fp.as_deref(),
                            Duration::from_millis(450),
                        )
                        .await
                        {
                            return (id_copy, true);
                        }
                    }
                    (id_copy, false)
                });
            }

            // Look up trusted 256-bit `endpoint_id` if already paired, or compute salted PIN proof
            let ep_id = if PublicKey::from_str(&q_ep).is_ok() {
                q_ep
            } else {
                cur_id
                    .find_trusted_by_code_or_id(if norm_code.len() == 9 {
                        &norm_code
                    } else {
                        &raw
                    })
                    .or_else(|| cur_id.find_trusted_by_code_or_id(&q.peer_hint))
                    .map(|tp| tp.endpoint_id.clone())
                    .unwrap_or_default()
            };
            let pin_proof = if ep_id.is_empty() && norm_code.len() == 9 && !q.pin.trim().is_empty() {
                compute_pin_proof_hex(&norm_code, &q.pin)
            } else {
                String::new()
            };

            let has_wan_query = !coord_url.is_empty() && (!ep_id.is_empty() || !pin_proof.is_empty());
            if has_wan_query {
                wan_pending.push(BatchProbeQueryItem {
                    id: q.id.clone(),
                    endpoint_id: ep_id,
                    device_code: norm_code,
                    pin_proof_hex: pin_proof,
                });
            }

            std_plans.push(StandardProbePlan {
                id: q.id,
                lan_name,
                lan_candidates,
                has_wan_query,
            });
        }

        // Run active LAN QUIC+TLS reachability probes AND batch coord resolve in parallel
        // so LAN hosts never flash "wan" while discovery settles, and dead LAN ports drop instantly.
        let lan_fut = async move {
            let mut map = HashMap::new();
            while let Some(Ok((id, ok))) = lan_pending.join_next().await {
                map.insert(id, ok);
            }
            map
        };
        let wan_fut = async move {
            if wan_pending.is_empty() {
                return HashMap::new();
            }
            tokio::time::timeout(
                Duration::from_millis(6500),
                coord_resolve_batch(&coord_url, allow_insecure, &wan_pending),
            )
            .await
            .ok()
            .and_then(|r| r.ok())
            .unwrap_or_default()
        };
        let (lan_map, wan_map) = tokio::join!(lan_fut, wan_fut);

        let mut results = Vec::with_capacity(std_plans.len() + tailnet_pending.len());
        for plan in std_plans {
            let lan_ok = !plan.lan_candidates.is_empty()
                && lan_map.get(&plan.id).copied().unwrap_or(false);
            let wan_resp = plan.has_wan_query.then(|| wan_map.get(&plan.id)).flatten();
            if lan_ok {
                let remote_name = if !plan.lan_name.is_empty() {
                    plan.lan_name
                } else {
                    wan_resp.map(|r| r.device_name.clone()).unwrap_or_default()
                };
                results.push(DeviceProbeResult {
                    id: plan.id,
                    online: true,
                    via: "lan".to_string(),
                    remote_name,
                });
            } else if let Some(resp) = wan_resp.filter(|r| r.found && r.online) {
                results.push(DeviceProbeResult {
                    id: plan.id,
                    online: true,
                    via: "wan".to_string(),
                    remote_name: resp.device_name.clone(),
                });
            } else {
                results.push(DeviceProbeResult {
                    id: plan.id,
                    online: false,
                    via: "offline".to_string(),
                    remote_name: String::new(),
                });
            }
        }

        while let Some(Ok(result)) = tailnet_pending.join_next().await {
            results.push(result);
        }
        if let Ok(out_json) = serde_json::to_string(&results) {
            emit_status(on_result, ctx, &out_json);
        }
    });

    0
}

#[no_mangle]
pub unsafe extern "C" fn openuu_generate_access_code(strong_alphanumeric: bool) -> *mut c_char {
    let code = if strong_alphanumeric {
        generate_strong_access_code()
    } else {
        generate_pairing_pin()
    };
    CString::new(code)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn openuu_start_host(
    rt: *mut OpenUURuntime,
    bind_port: u16,
    out_pin_buf: *mut c_char,
    out_pin_buf_len: usize,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> u16 {
    start_host(
        rt,
        bind_port,
        None,
        out_pin_buf,
        out_pin_buf_len,
        on_control,
        on_video,
        on_status,
        user_ctx,
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_start_host_with_modes(
    rt: *mut OpenUURuntime,
    bind_port: u16,
    allow_dingpin: bool,
    allow_tailscale: bool,
    out_pin_buf: *mut c_char,
    out_pin_buf_len: usize,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> u16 {
    if !allow_dingpin && !allow_tailscale {
        return 0;
    }
    start_host(
        rt,
        bind_port,
        Some(HostConnectionModes {
            dingpin: allow_dingpin,
            tailscale: allow_tailscale,
        }),
        out_pin_buf,
        out_pin_buf_len,
        on_control,
        on_video,
        on_status,
        user_ctx,
    )
}

unsafe fn start_host(
    rt: *mut OpenUURuntime,
    bind_port: u16,
    modes: Option<HostConnectionModes>,
    out_pin_buf: *mut c_char,
    out_pin_buf_len: usize,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> u16 {
    if rt.is_null() {
        return 0;
    }
    let rt = &*rt;
    let existing_pin = if !out_pin_buf.is_null() && out_pin_buf_len > 1 && *out_pin_buf != 0 {
        CStr::from_ptr(out_pin_buf)
            .to_str()
            .ok()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(String::from)
    } else {
        None
    };
    let pin = existing_pin.unwrap_or_else(generate_pairing_pin);
    if !out_pin_buf.is_null() && out_pin_buf_len > pin.len() {
        let bytes = pin.as_bytes();
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), out_pin_buf as *mut u8, bytes.len());
        *out_pin_buf.add(bytes.len()) = 0;
    }

    let id_snap = rt.snapshot_identity();
    let bind_addr: SocketAddr = format!("0.0.0.0:{bind_port}").parse().unwrap();
    let endpoint = match rt
        .tokio_rt
        .block_on(async { bind_host_endpoint(&id_snap, bind_addr) })
    {
        Ok(ep) => ep,
        Err(e) => {
            emit_status(
                on_status,
                SendPtr::new(user_ctx),
                &format!("host bind error: {e}"),
            );
            return 0;
        }
    };
    let local_port = endpoint.local_addr().map(|a| a.port()).unwrap_or(0);
    if let Ok(mut ep_guard) = rt.host_endpoint.lock() {
        *ep_guard = Some(endpoint.clone());
    }
    rt.signal_host_stop_and_release_lease();
    let (stop_tx, mut stop_rx) = watch::channel(false);
    if let Ok(mut tx_guard) = rt.host_stop_tx.lock() {
        *tx_guard = Some(stop_tx);
    }
    rt.host_running.store(true, Ordering::SeqCst);

    // The private connection mode is published only in the pairing QR.
    let allow_dingpin = modes.is_none_or(|mode| mode.dingpin);
    if let Some(mut disc_guard) = rt.discovery.lock().ok().filter(|_| allow_dingpin) {
        if disc_guard.is_none() {
            if let Ok(d) = DiscoveryService::new() {
                *disc_guard = Some(d);
            }
        }
        if let Some(d) = disc_guard.as_ref() {
            let _ = d.advertise_ext(
                &id_snap.device_id,
                &id_snap.device_name,
                std::env::consts::OS,
                local_port,
                &id_snap.device_code,
                &id_snap.endpoint_id_str(),
            );
        }
    }

    let ctx = SendPtr::new(user_ctx);
    emit_status(
        on_status,
        ctx,
        &format!("host listening on port {local_port}"),
    );

    // 1. Spawn LAN / Dual-Stack IPv6 Quinn accept loop (concurrent per-connection handshakes
    //    so stalled or race-abandoned peers never block accepting subsequent connections).
    let identity_arc_lan = Arc::clone(&rt.identity);
    let active_session_lan = Arc::clone(&rt.active_session);
    let audio_cb_lan = Arc::clone(&rt.audio_cb);
    let stop_rx_lan = stop_rx.clone();
    let limiter_lan = rt.pin_limiter.clone();
    let pin_lan = pin.clone();
    let host_diag_lan = Arc::clone(&rt.host_diag_state);
    let lan_handshake_sem = Arc::new(tokio::sync::Semaphore::new(MAX_CONCURRENT_HOST_HANDSHAKES));
    rt.tokio_rt.spawn(async move {
        while let Some(incoming) = endpoint.accept().await {
            if *stop_rx_lan.borrow() {
                incoming.refuse();
                break;
            }
            if modes.is_some_and(|mode| {
                !mode.allows_direct(incoming.local_ip(), incoming.remote_address().ip())
            }) {
                incoming.refuse();
                continue;
            }
            let Ok(permit) = Arc::clone(&lan_handshake_sem).try_acquire_owned() else {
                incoming.refuse();
                continue;
            };
            let identity_arc = Arc::clone(&identity_arc_lan);
            let active_session = Arc::clone(&active_session_lan);
            let audio_cb = Arc::clone(&audio_cb_lan);
            let stop_rx = stop_rx_lan.clone();
            let host_diag_slot = Arc::clone(&host_diag_lan);
            let limiter = limiter_lan.clone();
            let pin = pin_lan.clone();
            tokio::spawn(async move {
                let _permit = permit;
                let cur_id = identity_arc.lock().unwrap().clone();
                match tokio::time::timeout(
                    HOST_HANDSHAKE_TIMEOUT,
                    accept_quinn_incoming_handshake(incoming, &cur_id, Some(&pin), &limiter),
                )
                .await
                {
                    Ok(Ok((session, mut channels, hello, verified_pk))) => {
                        if *stop_rx.borrow() {
                            session.close();
                            return;
                        }
                        if let Ok(g) = host_diag_slot.read() {
                            let mut snap = g.clone();
                            snap.host_name = cur_id.device_name.clone();
                            snap.host_os = std::env::consts::OS.to_string();
                            session.set_host_diag_snapshot(snap);
                        }
                        if let Some(pk) = verified_pk.filter(|_| !hello.diagnostic_only) {
                            if let Ok(mut guard) = identity_arc.lock() {
                                let _ = guard.trust_peer(TrustedPeer {
                                    inbound_endpoint_id: pk.clone(),
                                    device_id: hello.device_id.clone(),
                                    device_name: hello.device_name.clone(),
                                    cert_fingerprint: String::new(),
                                    endpoint_id: pk,
                                    device_code: String::new(),
                                    last_relay_url: String::new(),
                                    last_ticket: String::new(),
                                    last_connected_ms: now_epoch_ms(),
                                    last_tailscale_ip: String::new(),
                                    last_lan_ip: String::new(),
                                });
                            }
                        }
                        if hello.diagnostic_only {
                            let _ = tokio::time::timeout(Duration::from_secs(16), async {
                                while channels.control_rx.recv().await.is_some() {}
                            })
                            .await;
                            session.close();
                            return;
                        }
                        let conn_msg = format!("client connected: {} (LAN/IP)", hello.device_name);
                        attach_session_callbacks(
                            session,
                            channels,
                            active_session,
                            audio_cb,
                            on_control,
                            on_video,
                            on_status,
                            ctx,
                            &conn_msg,
                            "client disconnected",
                            None,
                        );
                    }
                    Ok(Err(crate::error::OpenUUError::PreHandshakeClosed(_))) => {}
                    Ok(Err(e)) => {
                        let msg = format!("{e}");
                        if !msg.contains("closed") && !*stop_rx.borrow() {
                            emit_status(on_status, ctx, &format!("accept error: {e}"));
                        }
                    }
                    Err(_) => {}
                }
            });
        }
    });

    // 2. The Iroh endpoint and coordinator belong to DingPin Network.
    if allow_dingpin && (bind_port > 0 || modes.is_some()) {
        if let Ok(mut lease_guard) = rt.host_iroh_lease.lock() {
            *lease_guard = Some(SharedIrohHostLease::new(Arc::clone(&rt.shared_iroh)));
        }

        let identity_arc_wan = Arc::clone(&rt.identity);
        let shared_iroh_wan = Arc::clone(&rt.shared_iroh);
        let ticket_slot = Arc::clone(&rt.host_ticket);
        let coord_status_slot = Arc::clone(&rt.coord_status);
        let active_session_wan = Arc::clone(&rt.active_session);
        let audio_cb_wan = Arc::clone(&rt.audio_cb);
        let host_diag_wan = Arc::clone(&rt.host_diag_state);
        let host_running = Arc::clone(&rt.host_running);
        let limiter_wan = rt.pin_limiter.clone();
        let pin_wan = pin;

        let preferred_iroh_port = if local_port > 0 && local_port < u16::MAX {
            local_port + 1
        } else {
            DEFAULT_IROH_HOST_PORT
        };

        rt.tokio_rt.spawn(async move {
            let init_id = identity_arc_wan.lock().unwrap().clone();
            if *stop_rx.borrow() || !host_running.load(Ordering::SeqCst) {
                return;
            }
            if let Ok(mut st) = coord_status_slot.lock() {
                *st = "正在连接跨网打洞/中继网络...".to_string();
            }

            // Background zero-media P2P hole-punch rendezvous long-poll loop via coord.
            // Runs once per host lifecycle (independent of the rotating `iroh::Endpoint`).
            {
                let id_punch = Arc::clone(&identity_arc_wan);
                let active_punch = Arc::clone(&active_session_wan);
                let audio_punch = Arc::clone(&audio_cb_wan);
                let diag_punch = Arc::clone(&host_diag_wan);
                let running_punch = Arc::clone(&host_running);
                let mut stop_rx_punch = stop_rx.clone();
                let limiter_punch = limiter_wan.clone();
                let pin_punch = pin_wan.clone();
                let punch_sem = Arc::new(tokio::sync::Semaphore::new(MAX_CONCURRENT_HOST_HANDSHAKES));
                tokio::spawn(async move {
                    let mut cached_client: Option<(String, bool, reqwest::Client)> = None;
                    let mut backoff_ms: u64 = 1_000;
                    loop {
                        if *stop_rx_punch.borrow() || !running_punch.load(Ordering::SeqCst) {
                            break;
                        }
                        let cur_id = id_punch.lock().unwrap().clone();
                        let coord_url = cur_id.wan_config.coord_url.trim().to_string();
                        let allow_insecure = cur_id.wan_config.allow_insecure_tls;
                        if coord_url.is_empty() {
                            tokio::select! {
                                _ = stop_rx_punch.changed() => break,
                                _ = tokio::time::sleep(Duration::from_secs(3)) => continue,
                            }
                        }
                        let need_new_client = cached_client
                            .as_ref()
                            .is_none_or(|(u, ins, _)| u != &coord_url || *ins != allow_insecure);
                        if need_new_client {
                            match build_coord_longpoll_client(
                                &coord_url,
                                allow_insecure,
                                Duration::from_secs(24),
                            ) {
                                Ok(c) => cached_client = Some((coord_url.clone(), allow_insecure, c)),
                                Err(_) => {
                                    tokio::select! {
                                        _ = stop_rx_punch.changed() => break,
                                        _ = tokio::time::sleep(Duration::from_millis(backoff_ms)) => {
                                            backoff_ms = (backoff_ms * 2).min(8_000);
                                            continue;
                                        }
                                    }
                                }
                            }
                        }
                        let client = cached_client.as_ref().unwrap().2.clone();
                        let poll_res = tokio::select! {
                            biased;
                            _ = stop_rx_punch.changed() => break,
                            res = coord_punch_poll_with_client(&client, &coord_url, &cur_id, 18_000) => res,
                        };
                        match poll_res {
                            Ok(offers) => {
                                backoff_ms = 1_000;
                                for offer in offers {
                                    let Ok(permit) = Arc::clone(&punch_sem).try_acquire_owned() else {
                                        continue;
                                    };
                                    let coord_u = coord_url.clone();
                                    let id_task = Arc::clone(&id_punch);
                                    let active_task = Arc::clone(&active_punch);
                                    let audio_task = Arc::clone(&audio_punch);
                                    let diag_task = Arc::clone(&diag_punch);
                                    let running_task = Arc::clone(&running_punch);
                                    let stop_task = stop_rx_punch.clone();
                                    let limiter_task = limiter_punch.clone();
                                    let pin_task = pin_punch.clone();
                                    tokio::spawn(async move {
                                        let _permit = permit;
                                        let host_id_snap = id_task.lock().unwrap().clone();
                                        let Ok(conn) = punch_direct_quic_via_coord_host(
                                            &coord_u,
                                            allow_insecure,
                                            &host_id_snap,
                                            offer,
                                        )
                                        .await
                                        else {
                                            return;
                                        };
                                        match tokio::time::timeout(
                                            HOST_HANDSHAKE_TIMEOUT,
                                            accept_quinn_connection_handshake(
                                                conn,
                                                &host_id_snap,
                                                Some(&pin_task),
                                                &limiter_task,
                                            ),
                                        )
                                        .await
                                        {
                                            Ok(Ok((session, mut channels, hello, verified_pk))) => {
                                                if *stop_task.borrow()
                                                    || !running_task.load(Ordering::SeqCst)
                                                {
                                                    session.close();
                                                    return;
                                                }
                                                if let Ok(g) = diag_task.read() {
                                                    let mut snap = g.clone();
                                                    snap.host_name = host_id_snap.device_name.clone();
                                                    snap.host_os = std::env::consts::OS.to_string();
                                                    session.set_host_diag_snapshot(snap);
                                                }
                                                if let Some(pk) =
                                                    verified_pk.filter(|_| !hello.diagnostic_only)
                                                {
                                                    if let Ok(mut guard) = id_task.lock() {
                                                        let _ = guard.trust_peer(TrustedPeer {
                                                            inbound_endpoint_id: pk.clone(),
                                                            device_id: hello.device_id.clone(),
                                                            device_name: hello.device_name.clone(),
                                                            cert_fingerprint: String::new(),
                                                            endpoint_id: pk,
                                                            device_code: String::new(),
                                                            last_relay_url: String::new(),
                                                            last_ticket: String::new(),
                                                            last_connected_ms: now_epoch_ms(),
                                                            last_tailscale_ip: String::new(),
                                                            last_lan_ip: String::new(),
                                                        });
                                                    }
                                                }
                                                if hello.diagnostic_only {
                                                    let _ = tokio::time::timeout(
                                                        Duration::from_secs(16),
                                                        async {
                                                            while channels.control_rx.recv().await.is_some() {}
                                                        },
                                                    )
                                                    .await;
                                                    session.close();
                                                    return;
                                                }
                                                let link = session.link_telemetry();
                                                let conn_msg = format!(
                                                    "client connected: {} (P2P 打洞直连 {}ms)",
                                                    hello.device_name, link.rtt_ms
                                                );
                                                attach_session_callbacks(
                                                    session,
                                                    channels,
                                                    active_task,
                                                    audio_task,
                                                    on_control,
                                                    on_video,
                                                    on_status,
                                                    ctx,
                                                    &conn_msg,
                                                    "client disconnected",
                                                    None,
                                                );
                                            }
                                            _ => {}
                                        }
                                    });
                                }
                            }
                            Err(_) => {
                                tokio::select! {
                                    _ = stop_rx_punch.changed() => break,
                                    _ = tokio::time::sleep(Duration::from_millis(backoff_ms)) => {
                                        backoff_ms = (backoff_ms * 2).min(8_000);
                                    }
                                }
                            }
                        }
                    }
                });
            }

            let wan_handshake_sem =
                Arc::new(tokio::sync::Semaphore::new(MAX_CONCURRENT_HOST_HANDSHAKES));
            let mut relay_rot_rx = shared_iroh_wan.relay_rotation.subscribe();
            let mut pending_relay_rotation = false;
            let mut need_relay_rotate_now = false;
            let mut restart_backoff_ms: u64 = 500;

            let make_ticket = move |endpoint: &iroh::Endpoint, identity: &DeviceIdentity| {
                let mut ticket = OpenUUTicket::from_endpoint(endpoint, identity, local_port);
                if modes.is_some() {
                    ticket.direct_addrs.retain(|addr| !is_tailscale_ip(addr.ip()));
                }
                ticket
            };

            // Outer supervisor loop: rotates `iroh::Endpoint` in-place on relay credential renewal
            // (without unregistering from coord or restarting LAN listener) and self-heals if
            // `iroh_ep.accept()` exits unexpectedly while `host_running` is still true.
            loop {
                if *stop_rx.borrow() || !host_running.load(Ordering::SeqCst) {
                    break;
                }
                let mut network_hb = shared_iroh_wan.network_change.subscribe();
                let (iroh_ep, stun_init) = if need_relay_rotate_now {
                    need_relay_rotate_now = false;
                    match rotate_shared_iroh_for_host(
                        &shared_iroh_wan,
                        &identity_arc_wan,
                        preferred_iroh_port,
                    )
                    .await
                    {
                        Ok((ep, stun, deferred)) => {
                            if deferred {
                                pending_relay_rotation = true;
                            }
                            (ep, stun)
                        }
                        Err(e) => {
                            if let Ok(mut st) = coord_status_slot.lock() {
                                *st = format!("跨网组件轮换失败，重试中: {e}");
                            }
                            tokio::select! {
                                _ = stop_rx.changed() => break,
                                _ = tokio::time::sleep(Duration::from_millis(restart_backoff_ms)) => {
                                    restart_backoff_ms = (restart_backoff_ms * 2).min(5_000);
                                    need_relay_rotate_now = true;
                                    continue;
                                }
                            }
                        }
                    }
                } else {
                    match acquire_shared_iroh_for_host(
                        &shared_iroh_wan,
                        &identity_arc_wan,
                        preferred_iroh_port,
                    )
                    .await
                    {
                        Ok(res) => res,
                        Err(e) => {
                            if let Ok(mut st) = coord_status_slot.lock() {
                                *st = format!("跨网组件启动失败，重试中: {e}");
                            }
                            tokio::select! {
                                _ = stop_rx.changed() => break,
                                _ = tokio::time::sleep(Duration::from_millis(restart_backoff_ms)) => {
                                    restart_backoff_ms = (restart_backoff_ms * 2).min(5_000);
                                    continue;
                                }
                            }
                        }
                    }
                };
                restart_backoff_ms = 500;
                if *stop_rx.borrow() || !host_running.load(Ordering::SeqCst) {
                    close_shared_iroh_if_idle(&shared_iroh_wan).await;
                    break;
                }
                let init_nat = stun_init.nat_type_code().to_string();
                let init_nat_unknown = init_nat == "unknown";
                let init_env = crate::wan::detect_local_network_env();
                if let Ok(mut g) = host_diag_wan.write() {
                    g.host_name = init_id.device_name.clone();
                    g.host_nat_type = init_nat;
                    apply_local_net_env(&mut g, &init_env);
                }

                // Publish initial ticket immediately (already includes STUN external IPv4 + LAN/IPv6 direct addrs!),
                // then stream live updates via `ep.watch_addr()` as Home Relay & UPnP settle.
                if let Ok(t) = make_ticket(&iroh_ep, &identity_arc_wan.lock().unwrap().clone()).encode() {
                    if let Ok(mut slot) = ticket_slot.lock() {
                        *slot = t;
                    }
                }

                // Per-generation stop signal so the old heartbeat exits promptly on endpoint rotation.
                let (gen_stop_tx, mut gen_stop_rx) = watch::channel(false);

                // Background event-driven ticket refresher, ISP PPPoE IP-rotation self-healer & Coordinator heartbeat
                let ep_hb = iroh_ep.clone();
                let id_hb = Arc::clone(&identity_arc_wan);
                let ticket_hb = Arc::clone(&ticket_slot);
                let status_hb = Arc::clone(&coord_status_slot);
                let running_hb = Arc::clone(&host_running);
                let shared_hb = Arc::clone(&shared_iroh_wan);
                let diag_hb = Arc::clone(&host_diag_wan);
                let active_hb = Arc::clone(&active_session_wan);
                let mut stop_rx_hb = stop_rx.clone();
                let pin_hb = pin_wan.clone();
                tokio::spawn(async move {
                    const COORD_HEARTBEAT_INTERVAL: Duration = Duration::from_secs(30);
                    const COORD_HEARTBEAT_RETRY_INTERVAL: Duration = Duration::from_secs(10);

                    let mut addr_watcher = ep_hb.watch_addr();
                    // Wait up to 6s for home relay handshake so initial ticket captures the real active RelayUrl
                    let _ = tokio::time::timeout(Duration::from_secs(6), ep_hb.online()).await;
                    // Brief 250ms settle so asynchronous UPnP/PCP/NAT-PMP (`portmapper`) also lands in the first push
                    let _ =
                        tokio::time::timeout(Duration::from_millis(250), addr_watcher.updated()).await;

                    // Desktop platforms also report interface changes through Iroh.
                    // Ignore relay/QAD/UPnP updates and our own external-address edits.
                    let local_v4s = || {
                        ep_hb
                            .addr()
                            .ip_addrs()
                            .filter_map(|sa| match sa.ip() {
                                std::net::IpAddr::V4(ip) if ip.is_private() => Some(ip),
                                _ => None,
                            })
                            .collect::<Vec<_>>()
                    };
                    let mut previous_v4s = local_v4s();
                    let mut next_probe = Instant::now()
                        + if init_nat_unknown {
                            Duration::from_secs(10)
                        } else {
                            STUN_REFRESH_INTERVAL
                        };
                    let mut network_switched = false;

                    let mut last_registered_ticket = String::new();
                    let mut last_registered_coord = String::new();
                    let mut next_heartbeat_at = Instant::now();

                    loop {
                        if *stop_rx_hb.borrow()
                            || *gen_stop_rx.borrow()
                            || !running_hb.load(Ordering::SeqCst)
                        {
                            break;
                        }

                        // On OS network changes or every 3 minutes, verify whether router's
                        // public IPv4 pool rotated without inventing measurements or dropping valid NAT state.
                        if Instant::now() >= next_probe {
                            let started = Instant::now();
                            let probe = probe_ephemeral_stun().await;
                            if *stop_rx_hb.borrow()
                                || *gen_stop_rx.borrow()
                                || !running_hb.load(Ordering::SeqCst)
                            {
                                break;
                            }
                            if shared_hb.network_changed_since(started) {
                                next_probe = Instant::now() + Duration::from_millis(500);
                                continue;
                            }
                            let was_network_switched = network_switched;
                            // Mobile platforms may signal network loss just before a new route is usable.
                            let retry = network_switched && probe.observed_v4_ips.is_empty();
                            network_switched = false;
                            let interval = if retry {
                                Duration::from_secs(5)
                            } else {
                                STUN_REFRESH_INTERVAL
                            };
                            next_probe = Instant::now() + interval;
                            if !probe.observed_v4_ips.is_empty() {
                                shared_hb
                                    .refresh_external_ips(&ep_hb, &probe.observed_v4_ips)
                                    .await;
                            }
                            let local_env = crate::wan::detect_local_network_env();
                            let cached_nat = shared_hb
                                .cached_stun_outcome()
                                .map(|s| s.nat_type_code())
                                .filter(|&n| n != "unknown");
                            let probe_nat = Some(probe.nat_type_code()).filter(|&n| n != "unknown");
                            let effective_nat = if probe_nat == Some("multi_exit") || cached_nat == Some("udp_blocked") {
                                probe_nat.or(cached_nat)
                            } else {
                                cached_nat.or(probe_nat)
                            };
                            let changed = diag_hb.write().ok().and_then(|mut snap| {
                                let mut dirty = apply_local_net_env(&mut snap, &local_env);
                                if let Some(nat) = effective_nat {
                                    if snap.host_nat_type != nat {
                                        snap.host_nat_type = nat.to_string();
                                        dirty = true;
                                    }
                                } else if was_network_switched && snap.host_nat_type != "unknown" {
                                    snap.host_nat_type = "unknown".to_string();
                                    dirty = true;
                                }
                                dirty.then(|| snap.clone())
                            });
                            if let Some(snap) = changed {
                                if let Some(sess) =
                                    active_hb.current.lock().ok().and_then(|g| g.clone())
                                {
                                    sess.set_host_diag_snapshot(snap);
                                }
                            }
                        }

                        let cur_id = id_hb.lock().unwrap().clone();
                        let ticket_obj = make_ticket(&ep_hb, &cur_id);
                        let encoded_ticket = ticket_obj.encode().unwrap_or_default();
                        if let Ok(mut slot) = ticket_hb.lock() {
                            *slot = encoded_ticket.clone();
                        }

                        let has_relay = !ticket_obj.relay_urls.is_empty();
                        let coord_url = cur_id.wan_config.coord_url.trim().to_string();

                        // Keep coordinator status well inside server `ONLINE_WINDOW_MS = 180s`:
                        // push every 60s when healthy, retry every 10s on failure, and push immediately
                        // on ticket/coord/network change.
                        let should_push = encoded_ticket != last_registered_ticket
                            || coord_url != last_registered_coord
                            || Instant::now() >= next_heartbeat_at;

                        if !coord_url.is_empty() && should_push {
                            match coord_register_heartbeat(
                                &coord_url,
                                cur_id.wan_config.allow_insecure_tls,
                                &cur_id,
                                &encoded_ticket,
                                Some(&pin_hb),
                            )
                            .await
                            {
                                Ok(resp) if resp.ok => {
                                    last_registered_ticket = encoded_ticket.clone();
                                    last_registered_coord = coord_url.clone();
                                    next_heartbeat_at = Instant::now() + COORD_HEARTBEAT_INTERVAL;
                                    if !resp.assigned_code.is_empty()
                                        && resp.assigned_code != cur_id.device_code
                                    {
                                        if let Ok(mut guard) = id_hb.lock() {
                                            let _ = guard.set_device_code(resp.assigned_code);
                                        }
                                        // Re-push immediately on next iteration so `pin_proof_hex` binds to new `assigned_code`
                                        last_registered_ticket.clear();
                                        next_heartbeat_at = Instant::now();
                                        continue;
                                    }
                                    if let Ok(mut st) = status_hb.lock() {
                                        *st = if has_relay {
                                            "跨网就绪（寻址服务 + 中继在线）".to_string()
                                        } else {
                                            "寻址服务已注册（直连 IPv6/UDP 就绪）".to_string()
                                        };
                                    }
                                }
                                Ok(resp) => {
                                    next_heartbeat_at = Instant::now() + COORD_HEARTBEAT_RETRY_INTERVAL;
                                    if let Ok(mut st) = status_hb.lock() {
                                        *st = format!("寻址注册拒绝: {}", resp.message);
                                    }
                                }
                                Err(e) => {
                                    next_heartbeat_at = Instant::now() + COORD_HEARTBEAT_RETRY_INTERVAL;
                                    if let Ok(mut st) = status_hb.lock() {
                                        *st = if has_relay {
                                            format!("中继在线（寻址服务暂不可达，可用连接串直连: {e}）")
                                        } else {
                                            format!("寻址服务连接失败: {e}")
                                        };
                                    }
                                }
                            }
                        } else if coord_url.is_empty() {
                            next_heartbeat_at = Instant::now() + COORD_HEARTBEAT_INTERVAL;
                            if let Ok(mut st) = status_hb.lock() {
                                *st = if has_relay {
                                    "跨网中继已就绪（未配寻址服，可复制连接串跨网直连）".to_string()
                                } else {
                                    "局域网 / IPv6 直连就绪".to_string()
                                };
                            }
                        }

                        // Event-driven wakeup via `ep.watch_addr()` or OS network change so Wi-Fi/IPv6/UPnP/Relay changes sync in <300ms!
                        tokio::select! {
                            biased;
                            _ = stop_rx_hb.changed() => {
                                if *stop_rx_hb.borrow() {
                                    break;
                                }
                            }
                            _ = gen_stop_rx.changed() => {
                                if *gen_stop_rx.borrow() {
                                    break;
                                }
                            }
                            _ = network_hb.changed() => {
                                network_switched = true;
                                next_probe = Instant::now() + Duration::from_millis(500);
                                last_registered_ticket.clear();
                                next_heartbeat_at = Instant::now();
                                let local_env = crate::wan::detect_local_network_env();
                                let changed = diag_hb.write().ok().and_then(|mut snap| {
                                    apply_local_net_env(&mut snap, &local_env).then(|| snap.clone())
                                });
                                if let Some(snap) = changed {
                                    if let Some(sess) = active_hb.current.lock().ok().and_then(|g| g.clone()) {
                                        sess.set_host_diag_snapshot(snap);
                                    }
                                }
                            }
                            res = addr_watcher.updated() => {
                                if res.is_ok() {
                                    // Coalesce rapid interface / QAD / UPnP burst updates into a single HTTP register
                                    tokio::time::sleep(Duration::from_millis(250)).await;
                                    let current = local_v4s();
                                    if !current.is_empty() && !current.iter().any(|ip| previous_v4s.contains(ip)) {
                                        network_switched = true;
                                        next_probe = Instant::now() + Duration::from_millis(500);
                                    }
                                    previous_v4s = current;
                                    let local_env = crate::wan::detect_local_network_env();
                                    let changed = diag_hb.write().ok().and_then(|mut snap| {
                                        apply_local_net_env(&mut snap, &local_env).then(|| snap.clone())
                                    });
                                    if let Some(snap) = changed {
                                        if let Some(sess) = active_hb.current.lock().ok().and_then(|g| g.clone()) {
                                            sess.set_host_diag_snapshot(snap);
                                        }
                                    }
                                } else {
                                    break;
                                }
                            }
                            _ = tokio::time::sleep_until(next_probe.into()) => {}
                            _ = tokio::time::sleep_until(next_heartbeat_at.into()) => {}
                        }
                    }
                });

                // Accept incoming WAN Iroh P2P / Relay connections on the shared endpoint.
                // Uses level-triggered `stop_rx` so stopping Host exits cleanly without closing
                // the shared endpoint when outbound client sessions are still active, and rotates
                // cleanly in-place when relay credentials change and no client session is active.
                let mut want_rotate = false;
                loop {
                    if *stop_rx.borrow() || !host_running.load(Ordering::SeqCst) {
                        break;
                    }
                    if pending_relay_rotation && !active_session_wan.has_active() {
                        let want_key = RelayBindKey::from_wan(&identity_arc_wan.lock().unwrap().wan_config);
                        if shared_iroh_wan.current_relay_key().as_ref() != Some(&want_key) {
                            want_rotate = true;
                            break;
                        }
                        pending_relay_rotation = false;
                    }
                    let incoming_opt = tokio::select! {
                        biased;
                        changed = stop_rx.changed() => {
                            if changed.is_err() || *stop_rx.borrow() {
                                break;
                            }
                            continue;
                        }
                        rot = relay_rot_rx.changed() => {
                            if rot.is_ok() {
                                let want_key = RelayBindKey::from_wan(&identity_arc_wan.lock().unwrap().wan_config);
                                if shared_iroh_wan.current_relay_key().as_ref() != Some(&want_key) {
                                    if !active_session_wan.has_active() {
                                        want_rotate = true;
                                        break;
                                    }
                                    pending_relay_rotation = true;
                                }
                            }
                            continue;
                        }
                        _ = active_session_wan.ended_notify.notified(), if pending_relay_rotation => {
                            if !active_session_wan.has_active() {
                                let want_key = RelayBindKey::from_wan(&identity_arc_wan.lock().unwrap().wan_config);
                                if shared_iroh_wan.current_relay_key().as_ref() != Some(&want_key) {
                                    want_rotate = true;
                                    break;
                                }
                                pending_relay_rotation = false;
                            }
                            continue;
                        }
                        inc = iroh_ep.accept() => inc,
                    };
                    let Some(incoming) = incoming_opt else {
                        break;
                    };
                    if *stop_rx.borrow() || !host_running.load(Ordering::SeqCst) {
                        incoming.refuse();
                        break;
                    }
                    if modes.is_some() {
                        use iroh::endpoint::{IncomingAddr, LocalTransportAddr};
                        let from_tailnet = matches!(incoming.remote_addr(), IncomingAddr::Ip(addr) if is_tailscale_ip(addr.ip()));
                        let into_tailnet = matches!(incoming.local_addr(), LocalTransportAddr::Ip(Some(ip)) if is_tailscale_ip(ip));
                        if from_tailnet || into_tailnet {
                            incoming.refuse();
                            continue;
                        }
                    }
                    let Ok(permit) = Arc::clone(&wan_handshake_sem).try_acquire_owned() else {
                        incoming.refuse();
                        continue;
                    };
                    let identity_arc = Arc::clone(&identity_arc_wan);
                    let active_session = Arc::clone(&active_session_wan);
                    let audio_cb = Arc::clone(&audio_cb_wan);
                    let host_diag_slot = Arc::clone(&host_diag_wan);
                    let host_running_task = Arc::clone(&host_running);
                    let stop_rx_task = stop_rx.clone();
                    let limiter = limiter_wan.clone();
                    let pin = pin_wan.clone();
                    tokio::spawn(async move {
                        let _permit = permit;
                        let cur_id = identity_arc.lock().unwrap().clone();
                        match tokio::time::timeout(
                            HOST_HANDSHAKE_TIMEOUT,
                            accept_iroh_incoming_handshake(incoming, &cur_id, Some(&pin), &limiter),
                        )
                        .await
                        {
                            Ok(Ok((session, mut channels, hello, verified_pk))) => {
                                if *stop_rx_task.borrow() || !host_running_task.load(Ordering::SeqCst) {
                                    session.close();
                                    return;
                                }
                                if let Ok(g) = host_diag_slot.read() {
                                    let mut snap = g.clone();
                                    snap.host_name = cur_id.device_name.clone();
                                    snap.host_os = std::env::consts::OS.to_string();
                                    session.set_host_diag_snapshot(snap);
                                }
                                if let Some(pk) = verified_pk.filter(|_| !hello.diagnostic_only) {
                                    if let Ok(mut guard) = identity_arc.lock() {
                                        let _ = guard.trust_peer(TrustedPeer {
                                            inbound_endpoint_id: pk.clone(),
                                            device_id: hello.device_id.clone(),
                                            device_name: hello.device_name.clone(),
                                            cert_fingerprint: String::new(),
                                            endpoint_id: pk,
                                            device_code: String::new(),
                                            last_relay_url: String::new(),
                                            last_ticket: String::new(),
                                            last_connected_ms: now_epoch_ms(),
                                            last_tailscale_ip: String::new(),
                                            last_lan_ip: String::new(),
                                        });
                                    }
                                }
                                if hello.diagnostic_only {
                                    let _ = tokio::time::timeout(Duration::from_secs(16), async {
                                        while channels.control_rx.recv().await.is_some() {}
                                    })
                                    .await;
                                    session.close();
                                    return;
                                }
                                let link = session.link_telemetry();
                                let conn_msg = format!(
                                    "client connected: {} ({}, {}ms)",
                                    hello.device_name,
                                    link.mode.as_str(),
                                    link.rtt_ms
                                );
                                attach_session_callbacks(
                                    session,
                                    channels,
                                    active_session,
                                    audio_cb,
                                    on_control,
                                    on_video,
                                    on_status,
                                    ctx,
                                    &conn_msg,
                                    "client disconnected",
                                    None,
                                );
                            }
                            Ok(Err(crate::error::OpenUUError::PreHandshakeClosed(_))) => {}
                            Ok(Err(e)) => {
                                let msg = format!("{e}");
                                if !msg.contains("closed")
                                    && !*stop_rx_task.borrow()
                                    && host_running_task.load(Ordering::SeqCst)
                                {
                                    emit_status(on_status, ctx, &format!("wan accept error: {e}"));
                                }
                            }
                            Err(_) => {}
                        }
                    });
                }

                let _ = gen_stop_tx.send(true);
                if *stop_rx.borrow() || !host_running.load(Ordering::SeqCst) {
                    break;
                }
                if want_rotate {
                    pending_relay_rotation = false;
                    need_relay_rotate_now = true;
                    continue;
                }
                // Unexpected `accept()` close while host is still running: self-heal with bounded backoff.
                tokio::select! {
                    _ = stop_rx.changed() => break,
                    _ = tokio::time::sleep(Duration::from_millis(restart_backoff_ms)) => {
                        restart_backoff_ms = (restart_backoff_ms * 2).min(5_000);
                    }
                }
            }
        });
    }

    local_port
}

#[no_mangle]
pub unsafe extern "C" fn openuu_start_discovery(rt: *mut OpenUURuntime) -> i32 {
    browse_lan(rt, true)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_browse_lan(rt: *mut OpenUURuntime) -> i32 {
    browse_lan(rt, false)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_stop_browsing_lan(rt: *mut OpenUURuntime) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let Some(rt) = rt.as_ref() else { return -1 };
        let Ok(discovery) = rt.discovery.lock() else { return -1 };
        match discovery.as_ref() {
            Some(service) if service.stop_browsing().is_err() => -2,
            _ => 0,
        }
    }))
    .unwrap_or(-99)
}

unsafe fn browse_lan(rt: *mut OpenUURuntime, prewarm_dingpin: bool) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if rt.is_null() {
            return -1;
        }
        let rt = &*rt;
        if prewarm_dingpin {
            spawn_shared_iroh_prewarm(rt);
        }
        let self_id = rt.snapshot_identity().device_id;
        let Ok(mut guard) = rt.discovery.lock() else {
            return -1;
        };
        if guard.is_none() {
            match DiscoveryService::new() {
                Ok(d) => *guard = Some(d),
                Err(_) => return -2,
            }
        }
        if let Some(d) = guard.as_ref() {
            if d.start_browsing(Some(self_id)).is_ok() {
                return 0;
            }
        }
        -3
    }))
    .unwrap_or(-99)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_list_peers_json(rt: *mut OpenUURuntime) -> *mut c_char {
    if rt.is_null() {
        return std::ptr::null_mut();
    }
    let rt = &*rt;
    let peers = rt
        .discovery
        .lock()
        .ok()
        .and_then(|g| g.as_ref().map(|d| d.list_peers()))
        .unwrap_or_default();
    let json = serde_json::to_string(&peers).unwrap_or_else(|_| "[]".to_string());
    CString::new(json)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn openuu_connect_client(
    rt: *mut OpenUURuntime,
    host_ip: *const c_char,
    port: u16,
    pin: *const c_char,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        openuu_connect_client_inner(
            rt, host_ip, port, pin, on_control, on_video, on_status, user_ctx,
        )
    }))
    .unwrap_or(-99)
}

unsafe fn openuu_connect_client_inner(
    rt: *mut OpenUURuntime,
    host_ip: *const c_char,
    port: u16,
    pin: *const c_char,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    if rt.is_null() || host_ip.is_null() || pin.is_null() {
        return -1;
    }
    let Ok(host_str) = CStr::from_ptr(host_ip).to_str() else {
        return -2;
    };
    let trimmed = host_str.trim();
    if trimmed.is_empty() {
        return -3;
    }
    // Delegate directly to smart connect if user pasted a 9-digit device code or `openuu://` ticket into Host box!
    if trimmed.starts_with(TICKET_PREFIX) || normalize_device_code(trimmed).len() == 9 {
        return openuu_connect_smart(
            rt,
            host_ip,
            port,
            pin,
            on_control,
            on_video,
            on_status,
            user_ctx,
        );
    }

    let rt_ref = &*rt;
    let Ok(pin_str) = CStr::from_ptr(pin).to_str() else {
        return -4;
    };
    let host_owned = trimmed.to_string();
    let pin_owned = pin_str.trim().to_string();
    let identity_arc = Arc::clone(&rt_ref.identity);
    let active_session = Arc::clone(&rt_ref.active_session);
    let audio_cb = Arc::clone(&rt_ref.audio_cb);
    let ctx = SendPtr::new(user_ctx);
    let (attempt_id, attempt_seq) = rt_ref.begin_connect_attempt();

    let join = rt_ref.tokio_rt.spawn(async move {
        let is_current = || attempt_seq.load(Ordering::SeqCst) == attempt_id;
        let emit_step = |msg: &str| {
            if is_current() {
                emit_status(on_status, ctx, msg);
            }
        };

        emit_step(&format!("正在解析目标地址 {host_owned}:{port}..."));
        let addr = match resolve_host_socket_addr(&host_owned, port).await {
            Ok(a) => a,
            Err(e) => {
                emit_step(&format!("connect failed: {e}"));
                return;
            }
        };
        emit_step(&format!("正在向 {addr} 发起 QUIC 加密握手与身份验证..."));
        let cur_id = identity_arc.lock().unwrap().clone();
        match connect_to_host_pinned(&cur_id, addr, &pin_owned, None).await {
            Ok((session, channels, ack, cert_fp, verified_pk)) => {
                if !is_current() {
                    session.close();
                    return;
                }
                if let Ok(mut guard) = identity_arc.lock() {
                    let preserved_code = guard
                        .trusted_peers
                        .get(&ack.device_id)
                        .map(|p| p.device_code.clone())
                        .filter(|c| !c.is_empty())
                        .unwrap_or_default();
                    let _ = guard.trust_peer(TrustedPeer {
                        inbound_endpoint_id: String::new(),
                        device_id: ack.device_id.clone(),
                        device_name: ack.device_name.clone(),
                        cert_fingerprint: cert_fp.unwrap_or_default(),
                        endpoint_id: verified_pk.unwrap_or_default(),
                        device_code: preserved_code,
                        last_relay_url: String::new(),
                        last_ticket: format!("{host_owned}:{port}"),
                        last_connected_ms: now_epoch_ms(),
                        last_tailscale_ip: if is_tailscale_ip(addr.ip()) {
                            addr.ip().to_string()
                        } else {
                            String::new()
                        },
                        last_lan_ip: if !is_tailscale_ip(addr.ip()) && is_lan_or_private_ip(addr.ip()) {
                            addr.ip().to_string()
                        } else {
                            String::new()
                        },
                    });
                }
                let conn_msg = format!("connected to host: {}", ack.device_name);
                attach_session_callbacks(
                    session,
                    channels,
                    active_session,
                    audio_cb,
                    on_control,
                    on_video,
                    on_status,
                    ctx,
                    &conn_msg,
                    "disconnected from host",
                    None,
                );
            }
            Err(e) => {
                let msg = match e {
                    crate::error::OpenUUError::PairingRejected(ref m) => m.clone(),
                    _ => format!("{e}"),
                };
                emit_step(&format!("connect failed: {msg}"));
            }
        }
    });
    rt_ref.register_connect_abort(join.abort_handle());

    0
}

#[no_mangle]
pub unsafe extern "C" fn openuu_connect_smart(
    rt: *mut OpenUURuntime,
    target: *const c_char,
    default_port: u16,
    pin: *const c_char,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        openuu_connect_smart_inner(
            rt,
            target,
            default_port,
            pin,
            ConnectionOptions::default(),
            on_control,
            on_video,
            on_status,
            user_ctx,
        )
    }))
    .unwrap_or(-99)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_connect_in_mode(
    rt: *mut OpenUURuntime,
    target: *const c_char,
    default_port: u16,
    pin: *const c_char,
    options_json: *const c_char,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    let Some(options) = ConnectionOptions::from_ffi(options_json) else {
        return -5;
    };
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        openuu_connect_smart_inner(
            rt,
            target,
            default_port,
            pin,
            options,
            on_control,
            on_video,
            on_status,
            user_ctx,
        )
    }))
    .unwrap_or(-99)
}

// Discovery provides an address. With a ticket, the TLS pin authenticates the host
// before sending the PIN; endpoint-only tickets are authenticated by Iroh instead.
fn discover_direct_peer(
    discovery: &DiscoveryService,
    identity: &DeviceIdentity,
    target: &str,
    ticket: Option<&OpenUUTicket>,
) -> Option<(DiscoveredPeer, Option<String>)> {
    if let Some(ticket) = ticket {
        if ticket.cert_fingerprint.is_empty() {
            return None;
        }
        for key in [&ticket.endpoint_id, &ticket.device_id, &ticket.device_code] {
            if key.is_empty() {
                continue;
            }
            if let Some(peer) = discovery.find_peer_by_code_or_id(key) {
                if (!ticket.device_id.is_empty() && ticket.device_id != peer.device_id)
                    || (!ticket.endpoint_id.is_empty() && !peer.endpoint_id.is_empty()
                        && ticket.endpoint_id != peer.endpoint_id)
                {
                    continue;
                }
                return Some((peer, Some(ticket.cert_fingerprint.clone())));
            }
        }
        return None;
    }
    let peer = discovery.find_peer_by_code_or_id(target)?;
    let fingerprint = identity.trusted_peers.get(&peer.device_id)
        .map(|peer| peer.cert_fingerprint.clone()).filter(|fp| !fp.is_empty());
    Some((peer, fingerprint))
}

unsafe fn openuu_connect_smart_inner(
    rt: *mut OpenUURuntime,
    target: *const c_char,
    default_port: u16,
    pin: *const c_char,
    options: ConnectionOptions,
    on_control: Option<OpenUUControlCallback>,
    on_video: Option<OpenUUVideoCallback>,
    on_status: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    if rt.is_null() || target.is_null() || pin.is_null() {
        return -1;
    }
    let rt_ref = &*rt;
    let Ok(target_str) = CStr::from_ptr(target).to_str() else {
        return -2;
    };
    let Ok(pin_str) = CStr::from_ptr(pin).to_str() else {
        return -3;
    };
    let raw_target = target_str.trim().to_string();
    if raw_target.is_empty() {
        return -4;
    }
    let pin_owned = pin_str.trim().to_string();
    let mode = options.mode;
    let uses_dingpin = mode != ConnectionMode::Tailscale;
    let fallback_port = if default_port == 0 {
        39481
    } else {
        default_port
    };

    let identity_arc = Arc::clone(&rt_ref.identity);
    let discovery_arc = Arc::clone(&rt_ref.discovery);
    let shared_iroh = Arc::clone(&rt_ref.shared_iroh);
    let active_session = Arc::clone(&rt_ref.active_session);
    let audio_cb = Arc::clone(&rt_ref.audio_cb);
    let ctx = SendPtr::new(user_ctx);
    let (attempt_id, attempt_seq) = rt_ref.begin_connect_attempt();
    let last_connected_peer = Arc::clone(&rt_ref.last_connected_peer);

    let join = rt_ref.tokio_rt.spawn(async move {
        let is_current = || attempt_seq.load(Ordering::SeqCst) == attempt_id;
        let emit_step = |msg: &str| {
            if is_current() {
                emit_status(on_status, ctx, msg);
            }
        };

        let cur_id = identity_arc.lock().unwrap().clone();
        let norm_code = normalize_device_code(&raw_target);

        // ====================================================================
        // LAYER 1: Same-LAN mDNS Fast Path (< 2ms, zero Internet dependency)
        // ====================================================================
        let predecoded_ticket = if uses_dingpin && raw_target.starts_with(TICKET_PREFIX) {
            OpenUUTicket::decode(&raw_target).ok()
        } else {
            None
        };
        let lan_peer = uses_dingpin.then(|| discovery_arc.lock().ok()).flatten().and_then(|g| {
            discover_direct_peer(g.as_ref()?, &cur_id, &raw_target, predecoded_ticket.as_ref())
        });
        let lan_candidate = lan_peer.and_then(|(peer, fingerprint)| {
            let ip = peer.addresses.into_iter().find(|&ip| mode.allows_ip(ip))?;
            let addr = SocketAddr::new(ip, peer.port);
            let fingerprint = fingerprint.or_else(|| options.fingerprint(&cur_id, addr));
            Some((addr, fingerprint, peer.device_name, peer.endpoint_id, peer.device_code))
        }).or_else(|| options.lan_hint(fallback_port, &cur_id).map(|(addr, fingerprint, name)| {
            (addr, fingerprint, name, String::new(), options.device_code.clone())
        }));
        let mut lan_stage_reported = false;
        if let Some((lan_addr, expected_fp, name, endpoint_id, device_code)) = lan_candidate {
            let lan_ip = lan_addr.ip();
            lan_stage_reported = true;
            emit_step(&format_progress_status(
                "lan",
                "active",
                None,
                None,
                &format!("发现同局域网设备 {name} ({lan_ip})，正在建立局域网高速直连..."),
            ));
            let lan_result = tokio::time::timeout(
                Duration::from_millis(1200),
                connect_to_host_pinned(&cur_id, lan_addr, &pin_owned, expected_fp),
            ).await;
            if let Ok(Err(crate::error::OpenUUError::PairingRejected(reason))) = &lan_result {
                emit_step(&format!("connect failed: {reason}"));
                return;
            }
            if let Ok(Ok((session, channels, ack, cert_fp, verified_pk))) = lan_result {
                if !is_current() {
                    session.close();
                    return;
                }
                emit_step(&format_progress_status(
                    "lan",
                    "ok",
                    None,
                    None,
                    "局域网高速直连成功",
                ));
                if let Ok(mut guard) = identity_arc.lock() {
                    let existing = guard.trusted_peers.get(&ack.device_id).cloned();
                    let _ = guard.trust_peer(TrustedPeer {
                        inbound_endpoint_id: String::new(),
                        device_id: ack.device_id.clone(),
                        device_name: ack.device_name.clone(),
                        cert_fingerprint: cert_fp
                            .or_else(|| existing.as_ref().map(|p| p.cert_fingerprint.clone()))
                            .unwrap_or_default(),
                        endpoint_id: verified_pk
                            .filter(|s| !s.is_empty())
                            .unwrap_or(endpoint_id),
                        device_code: if !device_code.is_empty() {
                            device_code
                        } else {
                            existing.as_ref().map(|p| p.device_code.clone()).unwrap_or_default()
                        },
                        last_relay_url: existing
                            .as_ref()
                            .map(|p| p.last_relay_url.clone())
                            .unwrap_or_default(),
                        last_ticket: existing
                            .as_ref()
                            .map(|p| p.last_ticket.clone())
                            .unwrap_or_default(),
                        last_connected_ms: now_epoch_ms(),
                        last_tailscale_ip: if is_tailscale_ip(lan_ip) {
                            lan_ip.to_string()
                        } else {
                            String::new()
                        },
                        last_lan_ip: if !is_tailscale_ip(lan_ip) && is_lan_or_private_ip(lan_ip) {
                            lan_ip.to_string()
                        } else {
                            String::new()
                        },
                    });
                }
                if let Ok(mut peer) = last_connected_peer.lock() {
                    *peer = ack.device_id.clone();
                }
                let conn_msg = format!("connected to host: {} (局域网直连)", ack.device_name);
                attach_session_callbacks(
                    session,
                    channels,
                    active_session,
                    audio_cb,
                    on_control,
                    on_video,
                    on_status,
                    ctx,
                    &conn_msg,
                    "disconnected from host",
                    None,
                );
                return;
            }
            emit_step(&format_progress_status(
                "lan",
                "failed",
                None,
                None,
                "局域网直连未响应，正在查询跨网路由...",
            ));
        }

        // ====================================================================
        // Resolve Ticket / EndpointAddr across Layers 2..5:
        // - Explicit `openuu://` Ticket
        // - 9-digit code through the DingPin coordinator
        // - Cached trusted identity using the DingPin relay and saved direct addresses
        // - Direct `host:port` / IPv6 / DDNS fallback
        if uses_dingpin {
            emit_step(&format_progress_status(
                "resolve",
                "active",
                None,
                None,
                "正在查询目标设备最新在线地址与网络路径...",
            ));
        }
        let direct_only = cur_id.wan_config.direct_only_no_relay;
        let has_warm_ep = shared_iroh.has_live_endpoint();
        let extra_relays = if direct_only {
            Vec::new()
        } else {
            parse_custom_relay_urls(&cur_id.wan_config.relay_url)
        };
        let mut resolved_ticket: Option<OpenUUTicket> = None;
        let mut target_ep_addr: Option<EndpointAddr> = None;
        let mut saved_code = norm_code.clone();
        let mut coord_online: Option<bool> = None;

        if uses_dingpin && raw_target.starts_with(TICKET_PREFIX) {
            emit_step("正在解析跨网连接串并提取候选路由...");
            match OpenUUTicket::decode(&raw_target) {
                Ok(t) => {
                    saved_code = t.device_code.clone();
                    match t.to_endpoint_addr(&extra_relays) {
                        Ok(addr) => {
                            target_ep_addr = Some(addr);
                            resolved_ticket = Some(t);
                        }
                        Err(e) => {
                            emit_step(&format!("connect failed: {e}"));
                            return;
                        }
                    }
                }
                Err(e) => {
                    emit_step(&format!("connect failed: {e}"));
                    return;
                }
            }
        } else if uses_dingpin && norm_code.len() == 9 {
            let mut rate_limited = false;
            let mut last_coord_wan_err: Option<String> = None;
            let pretty_code = format_nine_digit_code(&norm_code);
            let trusted_entry = cur_id.find_trusted_by_code_or_id(&norm_code).cloned();

            if !cur_id.wan_config.coord_url.trim().is_empty() {
                let mut resolve_res = if !pin_owned.trim().is_empty() {
                    emit_step(&format!("正在连接寻址服务验证设备码 {pretty_code}..."));
                    coord_resolve_code(
                        &cur_id.endpoint_id_str(),
                        &cur_id.wan_config.coord_url,
                        cur_id.wan_config.allow_insecure_tls,
                        &norm_code,
                        &pin_owned,
                    )
                    .await
                } else {
                    Err(crate::error::OpenUUError::PairingRejected(
                        UNIFIED_AUTH_OR_CODE_ERR.into(),
                    ))
                };

                // If PIN was empty OR remote Host rotated its temporary PIN since last week,
                // an already-paired `TrustedPeer` seamlessly resolves via its 256-bit `endpoint_id`!
                if resolve_res.is_err() {
                    let is_rl = matches!(
                        resolve_res,
                        Err(crate::error::OpenUUError::PairingRejected(ref m)) if m == RATE_LIMIT_ERR
                    );
                    if !is_rl {
                        let fallback_ep = trusted_entry
                            .as_ref()
                            .map(|tp| tp.endpoint_id.as_str())
                            .filter(|s| !s.is_empty())
                            .or_else(|| {
                                let hint = options.peer_hint.trim();
                                PublicKey::from_str(hint).ok().map(|_| hint)
                            });
                        if let Some(ep_id) = fallback_ep {
                            emit_step(&format!(
                                "正在通过已信任设备密钥获取 {pretty_code} 最新在线地址..."
                            ));
                            match coord_resolve_endpoint(
                                &cur_id.endpoint_id_str(),
                                &cur_id.wan_config.coord_url,
                                cur_id.wan_config.allow_insecure_tls,
                                ep_id,
                            )
                            .await
                            {
                                Ok(ep_resp) => {
                                    coord_online = Some(ep_resp.found && ep_resp.online);
                                    resolve_res = Ok(ep_resp);
                                }
                                Err(crate::error::OpenUUError::Wan(m)) => {
                                    resolve_res = Err(crate::error::OpenUUError::Wan(m));
                                }
                                Err(crate::error::OpenUUError::PairingRejected(_)) => {
                                    coord_online = Some(false);
                                }
                                Err(_) => {}
                            }
                        }
                    }
                }

                match resolve_res {
                    Ok(resp) if resp.found && !resp.ticket.is_empty() => {
                        coord_online = Some(resp.online);
                        if let Ok(t) = OpenUUTicket::decode(&resp.ticket) {
                            if let Ok(addr) = t.to_endpoint_addr(&extra_relays) {
                                target_ep_addr = Some(addr);
                                resolved_ticket = Some(t);
                            }
                        }
                    }
                    Ok(_) => {
                        coord_online = Some(false);
                    }
                    Err(crate::error::OpenUUError::PairingRejected(ref m))
                        if m == RATE_LIMIT_ERR =>
                    {
                        rate_limited = true;
                    }
                    Err(crate::error::OpenUUError::Wan(ref m)) => {
                        last_coord_wan_err = Some(m.clone());
                    }
                    _ => {}
                }
            }

            // Fallback: check local TrustedPeer cache ONLY when already paired (`trusted_entry` exists)
            if !rate_limited && target_ep_addr.is_none() {
                if let Some(tp) = trusted_entry {
                    emit_step("寻址服务未命中，正在使用本地缓存地址尝试重连...");
                    if tp.last_ticket.starts_with(TICKET_PREFIX) {
                        if let Ok(t) = OpenUUTicket::decode(&tp.last_ticket) {
                            if let Ok(addr) = t.to_endpoint_addr(&extra_relays) {
                                target_ep_addr = Some(addr);
                                resolved_ticket = Some(t);
                            }
                        }
                    }
                    if target_ep_addr.is_none() && !tp.endpoint_id.is_empty() {
                        if let Ok(pk) = PublicKey::from_str(&tp.endpoint_id) {
                            let addrs: Vec<TransportAddr> = extra_relays
                                .iter()
                                .cloned()
                                .map(TransportAddr::Relay)
                                .collect();
                            target_ep_addr = Some(EndpointAddr::from_parts(pk, addrs));
                        }
                    }
                }
            }

            if target_ep_addr.is_none() {
                if !rate_limited && last_coord_wan_err.is_none() && coord_online == Some(false) {
                    emit_step(&format_progress_status(
                        "resolve",
                        "failed",
                        None,
                        None,
                        "目标电脑当前离线，请确认电脑已开机并运行 Tally Agent",
                    ));
                    emit_step("connect failed: host_offline");
                    return;
                }
                let hint: &str = if rate_limited {
                    RATE_LIMIT_ERR
                } else if cur_id.wan_config.coord_url.trim().is_empty() {
                    "未配置 9 位设备码寻址服务地址：请在网络设置中配置协调服务地址，或直接粘贴跨网连接串"
                } else if let Some(ref wan_err) = last_coord_wan_err {
                    wan_err.as_str()
                } else {
                    UNIFIED_AUTH_OR_CODE_ERR
                };
                emit_step(&format!("connect failed: {hint}"));
                return;
            }
        } else if let Some(tp) = cur_id.find_trusted_by_code_or_id(&raw_target).filter(|_| uses_dingpin) {
            // Reconnecting to a saved TrustedPeer by `device_id` or `endpoint_id`
            saved_code = tp.device_code.clone();
            emit_step(&format!("正在查询已信任设备 {} 的最新在线地址...", tp.device_name));
            if !cur_id.wan_config.coord_url.trim().is_empty() {
                let used_endpoint_lookup = pin_owned.trim().is_empty() || tp.device_code.len() != 9;
                let resolve_res = if !used_endpoint_lookup {
                    coord_resolve_code(
                        &cur_id.endpoint_id_str(),
                        &cur_id.wan_config.coord_url,
                        cur_id.wan_config.allow_insecure_tls,
                        &tp.device_code,
                        &pin_owned,
                    )
                    .await
                } else if !tp.endpoint_id.is_empty() {
                    coord_resolve_endpoint(
                        &cur_id.endpoint_id_str(),
                        &cur_id.wan_config.coord_url,
                        cur_id.wan_config.allow_insecure_tls,
                        &tp.endpoint_id,
                    )
                    .await
                } else {
                    Err(crate::error::OpenUUError::PairingRejected(
                        UNIFIED_AUTH_OR_CODE_ERR.into(),
                    ))
                };
                match resolve_res {
                    Ok(resp) => {
                        coord_online = Some(resp.found && resp.online);
                        if resp.found {
                            if let Ok(t) = OpenUUTicket::decode(&resp.ticket) {
                                if let Ok(addr) = t.to_endpoint_addr(&extra_relays) {
                                    target_ep_addr = Some(addr);
                                    resolved_ticket = Some(t);
                                }
                            }
                        }
                    }
                    Err(crate::error::OpenUUError::PairingRejected(_)) if used_endpoint_lookup => {
                        coord_online = Some(false);
                    }
                    _ => {}
                }
            }
            if target_ep_addr.is_none() && tp.last_ticket.starts_with(TICKET_PREFIX) {
                if let Ok(t) = OpenUUTicket::decode(&tp.last_ticket) {
                    if let Ok(addr) = t.to_endpoint_addr(&extra_relays) {
                        target_ep_addr = Some(addr);
                        resolved_ticket = Some(t);
                    }
                }
            }
            if target_ep_addr.is_none() && !tp.endpoint_id.is_empty() {
                if let Ok(pk) = PublicKey::from_str(&tp.endpoint_id) {
                    let addrs: Vec<TransportAddr> = extra_relays
                        .iter()
                        .cloned()
                        .map(TransportAddr::Relay)
                        .collect();
                    target_ep_addr = Some(EndpointAddr::from_parts(pk, addrs));
                }
            }
            // If TrustedPeer was a direct IP:Port LAN/DDNS entry without Iroh EndpointId
            if target_ep_addr.is_none() && !tp.last_ticket.is_empty() {
                let (h, p) = split_host_and_port(&tp.last_ticket, fallback_port);
                emit_step(&format!("正在解析历史直连地址 {h}:{p}..."));
                if let Some(sa) = resolve_host_socket_addr(&h, p).await.ok().filter(|sa| mode.allows_ip(sa.ip())) {
                    emit_step(&format!("正在向 {sa} 发起 QUIC 加密握手与身份验证..."));
                    let fp = Some(tp.cert_fingerprint.clone()).filter(|s| !s.is_empty());
                    match connect_to_host_pinned(&cur_id, sa, &pin_owned, fp).await {
                        Ok((session, channels, ack, _, _)) => {
                            if !is_current() {
                                session.close();
                                return;
                            }
                            if let Ok(mut peer) = last_connected_peer.lock() {
                                *peer = ack.device_id.clone();
                            }
                            let conn_msg = format!("connected to host: {}", ack.device_name);
                            attach_session_callbacks(
                                session,
                                channels,
                                active_session,
                                audio_cb,
                                on_control,
                                on_video,
                                on_status,
                                ctx,
                                &conn_msg,
                                "disconnected from host",
                                None,
                            );
                            return;
                        }
                        Err(e) => {
                            emit_step(&format!("connect failed: {e}"));
                            return;
                        }
                    }
                }
            }
        } else if let Some(pk) = PublicKey::from_str(&raw_target).ok().filter(|_| uses_dingpin) {
            // Raw 64-hex Iroh EndpointId (e.g. synced from Tally Cloud): query coordinator first to obtain
            // live LAN / IPv6 / STUN P2P hole-punch candidates, then fall back to direct/relay EndpointAddr.
            emit_step("正在查询设备实时在线地址与 P2P 穿透路径...");
            if !cur_id.wan_config.coord_url.trim().is_empty() {
                match coord_resolve_endpoint(
                    &cur_id.endpoint_id_str(),
                    &cur_id.wan_config.coord_url,
                    cur_id.wan_config.allow_insecure_tls,
                    &raw_target,
                )
                .await
                {
                    Ok(resp) => {
                        coord_online = Some(resp.found && resp.online);
                        if resp.found && !resp.ticket.is_empty() {
                            if let Ok(t) = OpenUUTicket::decode(&resp.ticket) {
                                if let Ok(addr) = t.to_endpoint_addr(&extra_relays) {
                                    saved_code = t.device_code.clone();
                                    target_ep_addr = Some(addr);
                                    resolved_ticket = Some(t);
                                }
                            }
                        }
                    }
                    Err(crate::error::OpenUUError::PairingRejected(_)) => {
                        coord_online = Some(false);
                    }
                    Err(_) => {}
                }
            }
            if target_ep_addr.is_none() {
                emit_step("正在准备对端公钥直连与加密中继路由...");
                let addrs: Vec<TransportAddr> = extra_relays
                    .iter()
                    .cloned()
                    .map(TransportAddr::Relay)
                    .collect();
                target_ep_addr = Some(EndpointAddr::from_parts(pk, addrs));
            }
        } else {
            let (host_part, port_part) = split_host_and_port(&raw_target, fallback_port);
            let addr = if mode == ConnectionMode::Tailscale {
                tailscale_socket(&raw_target, fallback_port)
            } else {
                resolve_host_socket_addr(&host_part, port_part).await.and_then(|addr| {
                    if mode.allows_ip(addr.ip()) {
                        Ok(addr)
                    } else {
                        Err(crate::error::OpenUUError::Wan("select Tailscale for this address".into()))
                    }
                })
            };
            match addr {
                Ok(addr) => {
                    emit_step(&format!("正在向 {addr} 发起 QUIC 加密握手与身份验证..."));
                    let fingerprint = if mode == ConnectionMode::Automatic {
                        None
                    } else {
                        options.fingerprint(&cur_id, addr)
                    };
                    let result = tokio::time::timeout(CLIENT_HANDSHAKE_TIMEOUT,
                        connect_to_host_pinned(&cur_id, addr, &pin_owned, fingerprint)).await;
                    match result.unwrap_or_else(|_| Err(crate::error::OpenUUError::Wan("direct connection timed out".into()))) {
                        Ok((session, channels, ack, cert_fp, verified_pk)) => {
                            if !is_current() {
                                session.close();
                                return;
                            }
                            if let Ok(mut guard) = identity_arc.lock() {
                                let existing = guard.trusted_peers.get(&ack.device_id).cloned();
                                let preserved_ticket = existing
                                    .as_ref()
                                    .map(|p| p.last_ticket.clone())
                                    .filter(|t| t.starts_with(TICKET_PREFIX) || (mode == ConnectionMode::Tailscale && !t.is_empty()))
                                    .unwrap_or_else(|| if addr.is_ipv6() { addr.to_string() } else { format!("{host_part}:{port_part}") });
                                let _ = guard.trust_peer(TrustedPeer {
                                    inbound_endpoint_id: String::new(),
                                    device_id: ack.device_id.clone(),
                                    device_name: ack.device_name.clone(),
                                    cert_fingerprint: cert_fp.unwrap_or_default(),
                                    endpoint_id: verified_pk
                                        .filter(|s| !s.is_empty())
                                        .unwrap_or_else(|| {
                                            existing
                                                .as_ref()
                                                .map(|p| p.endpoint_id.clone())
                                                .unwrap_or_default()
                                        }),
                                    device_code: existing
                                        .as_ref()
                                        .map(|p| p.device_code.clone())
                                        .filter(|code| !code.is_empty())
                                        .unwrap_or_else(|| normalize_device_code(&options.device_code)),
                                    last_relay_url: existing
                                        .as_ref()
                                        .map(|p| p.last_relay_url.clone())
                                        .unwrap_or_default(),
                                    last_ticket: preserved_ticket,
                                    last_connected_ms: now_epoch_ms(),
                                    last_tailscale_ip: if is_tailscale_ip(addr.ip()) {
                                        addr.ip().to_string()
                                    } else {
                                        String::new()
                                    },
                                    last_lan_ip: if !is_tailscale_ip(addr.ip()) && is_lan_or_private_ip(addr.ip()) {
                                        addr.ip().to_string()
                                    } else {
                                        String::new()
                                    },
                                });
                            }
                            if let Ok(mut peer) = last_connected_peer.lock() {
                                *peer = ack.device_id.clone();
                            }
                            let conn_msg = format!("connected to host: {}", ack.device_name);
                            attach_session_callbacks(
                                session,
                                channels,
                                active_session,
                                audio_cb,
                                on_control,
                                on_video,
                                on_status,
                                ctx,
                                &conn_msg,
                                "disconnected from host",
                                None,
                            );
                            return;
                        }
                        Err(e) => {
                            emit_step(&format!("connect failed: {e}"));
                            return;
                        }
                    }
                }
                Err(e) => {
                    emit_step(&format!("connect failed: {e}"));
                    return;
                }
            }
        }

        // ====================================================================
        // Happy-Eyeballs Concurrent Multi-Path Race:
        // Races Same-Subnet Unicast LAN QUIC + Public Direct QUIC (IPv6 / Port-Forward)
        // + Iroh (concurrent UDP hole-punching + Relay) in parallel!
        // - Same-subnet LAN gets a 180ms head-start so true LAN wins cleanly in ~5ms
        //   while mismatched private subnets (e.g. 192.168.1.x at two different sites)
        //   only add 180ms instead of a 900ms serial stall.
        // - Public Direct QUIC races concurrently from t=0ms instead of waiting 22s for Iroh timeout.
        // ====================================================================
        let Some(mut ep_addr) = target_ep_addr else {
            emit_step(&format_progress_status(
                "resolve",
                "failed",
                None,
                None,
                "未获取到目标设备地址",
            ));
            emit_step("connect failed: unable to build target EndpointAddr");
            return;
        };
        ep_addr = mode.filter_endpoint(ep_addr);
        if direct_only {
            ep_addr = strip_relays_from_endpoint_addr(ep_addr);
        }

        let matched_trusted = cur_id.find_trusted_by_code_or_id(&raw_target).or_else(|| {
            resolved_ticket
                .as_ref()
                .and_then(|t| cur_id.trusted_peers.get(&t.device_id))
        });

        let same_subnet_lan_sa: Option<(SocketAddr, Option<String>)> = resolved_ticket
            .as_ref()
            .filter(|t| t.lan_quic_port > 0)
            .and_then(|t| {
                let my_lan_v4s = local_private_ipv4s();
                let lan_v4 = t.direct_addrs.iter().find_map(|sa| match sa.ip() {
                    std::net::IpAddr::V4(v4)
                        if my_lan_v4s
                            .iter()
                            .any(|mine| shares_ipv4_lan_subnet(*mine, v4)) =>
                    {
                        Some(v4)
                    }
                    _ => None,
                })?;
                let expected_fp = Some(t.cert_fingerprint.clone()).filter(|s| !s.is_empty())?;
                Some((
                    SocketAddr::new(std::net::IpAddr::V4(lan_v4), t.lan_quic_port),
                    Some(expected_fp),
                ))
            });

        let public_direct_candidates: Vec<(SocketAddr, String)> = resolved_ticket
            .as_ref()
            .map(|t| {
                let pinned_fp = Some(t.cert_fingerprint.clone()).filter(|s| !s.is_empty());
                let Some(fp) = pinned_fp else {
                    return Vec::new();
                };
                t.public_quic_candidates(|ip| mode.allows_ip(ip))
                    .into_iter()
                    .map(|addr| (addr, fp.clone()))
                    .collect()
            })
            .unwrap_or_default();

        // Phase 1: Race QUIC transport establishment ONLY (no `Hello` sent during the race).
        // Once the first transport connects, abort and drain all losing tasks so their
        // `PendingClientTransport` handles immediately close with `"race lost"`, then execute
        // Phase 2 (`Hello` / `HelloAck`) on the single winner.
        enum DialRaceOutcome {
            DirectReady {
                is_lan: bool,
                transport: PendingClientTransport,
            },
            DirectFailed(crate::error::OpenUUError),
        }

        enum DialWinner {
            Direct {
                is_lan: bool,
                transport: PendingClientTransport,
            },
            Iroh {
                transport: PendingClientTransport,
                client_lease: SharedIrohClientLease,
            },
        }

        let dial_timeout = Duration::from_secs(22);
        let recent_reconnect = !has_warm_ep && resolved_ticket.as_ref().is_some_and(|ticket| {
            !ticket.relay_urls.is_empty() && cur_id.trusted_peers.get(&ticket.device_id)
                .is_some_and(|peer| recent_relay_peer(peer, &ticket.endpoint_id, now_epoch_ms()))
        });
        let first_dial_timeout = if recent_reconnect {
            Duration::from_secs(8)
        } else if has_warm_ep {
            Duration::from_secs(14)
        } else {
            dial_timeout
        };

        // Layer 1.6: Tailscale optional zero-config direct accelerator (when both ends run Tailscale)
        let expected_ts_fp = if let Some(ticket) = &resolved_ticket {
            Some(ticket.cert_fingerprint.clone()).filter(|fp| !fp.is_empty())
        } else {
            matched_trusted.map(|peer| peer.cert_fingerprint.clone()).filter(|fp| !fp.is_empty())
        };
        let tailscale_candidates: Vec<(SocketAddr, Option<String>)> = if let Some(fp) =
            expected_ts_fp.filter(|_| mode == ConnectionMode::Automatic && !local_tailscale_ips().is_empty())
        {
            let expected_fp = Some(fp);
            let mut out = Vec::new();
            let mut seen_ips = Vec::new();
            if let Some(ref t) = resolved_ticket {
                let port = if t.lan_quic_port > 0 { t.lan_quic_port } else { fallback_port };
                for sa in &t.direct_addrs {
                    let ip = sa.ip();
                    if is_tailscale_ip(ip) && !seen_ips.contains(&ip) {
                        seen_ips.push(ip);
                        out.push((SocketAddr::new(ip, port), expected_fp.clone()));
                    }
                }
            }
            if let Some(tp) = matched_trusted {
                if !tp.last_tailscale_ip.is_empty() {
                    if let Ok(ts_ip) = tp.last_tailscale_ip.parse::<std::net::IpAddr>() {
                        if is_tailscale_ip(ts_ip) && !seen_ips.contains(&ts_ip) {
                            let port = resolved_ticket
                                .as_ref()
                                .map(|t| t.lan_quic_port)
                                .filter(|&p| p > 0)
                                .unwrap_or(fallback_port);
                            out.push((SocketAddr::new(ts_ip, port), expected_fp));
                        }
                    }
                }
            }
            out
        } else {
            Vec::new()
        };

        // ====================================================================
        // Stage 2: Direct Fast Race (LAN Unicast / Tailscale / Public IPv6)
        // ====================================================================
        let mut direct_set: tokio::task::JoinSet<DialRaceOutcome> = tokio::task::JoinSet::new();
        let has_direct_candidates = !tailscale_candidates.is_empty()
            || same_subnet_lan_sa.is_some()
            || !public_direct_candidates.is_empty();

        if coord_online == Some(false) {
            if !has_direct_candidates {
                emit_step(&format_progress_status(
                    "resolve",
                    "failed",
                    None,
                    None,
                    "目标电脑当前离线，请确认电脑已开机并运行 Tally Agent",
                ));
                emit_step("connect failed: host_offline");
                return;
            }
            emit_step(&format_progress_status(
                "resolve",
                "active",
                None,
                None,
                "协调服务显示设备离线，正在尝试局域网 / Tailscale 直连...",
            ));
        } else {
            emit_step(&format_progress_status(
                "resolve",
                "ok",
                None,
                None,
                "已获取目标设备在线地址",
            ));
        }

        if has_direct_candidates {
            if !lan_stage_reported {
                let direct_desc = if !tailscale_candidates.is_empty() {
                    "正在探测局域网 / Tailscale 直连..."
                } else if same_subnet_lan_sa.is_some() {
                    "检测到同网段内网地址，正在探测局域网直连..."
                } else {
                    "正在探测公网 IPv6 / 端口映射直连..."
                };
                emit_step(&format_progress_status("lan", "active", None, None, direct_desc));
            }
            for (ts_sa, expected_fp) in tailscale_candidates.clone() {
                direct_set.spawn(async move {
                    match tokio::time::timeout(
                        Duration::from_millis(1800),
                        dial_host_pinned(ts_sa, expected_fp),
                    )
                    .await
                    {
                        Ok(Ok(transport)) => DialRaceOutcome::DirectReady {
                            is_lan: false,
                            transport,
                        },
                        Ok(Err(e)) => DialRaceOutcome::DirectFailed(e),
                        Err(_) => DialRaceOutcome::DirectFailed(crate::error::OpenUUError::Wan(
                            "tailscale direct timeout".into(),
                        )),
                    }
                });
            }
            if let Some((lan_sa, expected_fp)) = same_subnet_lan_sa.clone() {
                direct_set.spawn(async move {
                    match tokio::time::timeout(
                        Duration::from_millis(900),
                        dial_host_pinned(lan_sa, expected_fp),
                    )
                    .await
                    {
                        Ok(Ok(transport)) => DialRaceOutcome::DirectReady {
                            is_lan: true,
                            transport,
                        },
                        Ok(Err(e)) => DialRaceOutcome::DirectFailed(e),
                        Err(_) => DialRaceOutcome::DirectFailed(crate::error::OpenUUError::Wan(
                            "lan direct timeout".into(),
                        )),
                    }
                });
            }
            for (direct_sa, fp) in public_direct_candidates {
                direct_set.spawn(async move {
                    match tokio::time::timeout(
                        Duration::from_millis(1800),
                        dial_host_pinned(direct_sa, Some(fp)),
                    )
                    .await
                    {
                        Ok(Ok(transport)) => DialRaceOutcome::DirectReady {
                            is_lan: false,
                            transport,
                        },
                        Ok(Err(e)) => DialRaceOutcome::DirectFailed(e),
                        Err(_) => DialRaceOutcome::DirectFailed(crate::error::OpenUUError::Wan(
                            "public direct timeout".into(),
                        )),
                    }
                });
            }
        } else if !lan_stage_reported {
            emit_step(&format_progress_status(
                "lan",
                "skipped",
                None,
                None,
                "未发现同局域网或 Tailscale 直连地址，进入跨网 P2P 打洞",
            ));
        }

        let mut winner: Option<DialWinner> = None;
        let mut iroh_dial_err: Option<crate::error::OpenUUError> = None;
        let mut last_direct_err: Option<crate::error::OpenUUError> = None;
        let mut p2p_local_nat = String::from("unknown");
        let mut p2p_remote_nat = resolved_ticket
            .as_ref()
            .map(|t| t.analyze_candidates().nat_type_hint)
            .unwrap_or_else(|| "unknown".to_string());

        while let Some(joined) = direct_set.join_next().await {
            let Ok(outcome) = joined else { continue };
            match outcome {
                DialRaceOutcome::DirectReady { is_lan, transport } => {
                    emit_step(&format_progress_status(
                        "lan",
                        "ok",
                        None,
                        None,
                        if is_lan {
                            "局域网高速直连已打通"
                        } else {
                            "直连通道已打通"
                        },
                    ));
                    winner = Some(DialWinner::Direct { is_lan, transport });
                    break;
                }
                DialRaceOutcome::DirectFailed(e) => {
                    last_direct_err = Some(e);
                }
            }
        }
        direct_set.shutdown().await;

        if winner.is_some() && coord_online == Some(false) {
            emit_step(&format_progress_status(
                "resolve",
                "ok",
                None,
                None,
                "直连地址已连通",
            ));
        }

        if winner.is_none() && has_direct_candidates && !lan_stage_reported {
            emit_step(&format_progress_status(
                "lan",
                "failed",
                None,
                None,
                "内网 / 端口直连未响应，进入跨网 P2P 打洞",
            ));
        }

        if winner.is_none() && should_report_host_offline_after_direct_fail(coord_online) {
            emit_step(&format_progress_status(
                "resolve",
                "failed",
                None,
                None,
                "目标电脑当前离线，请确认电脑已开机并运行 Tally Agent",
            ));
            emit_step("connect failed: host_offline");
            return;
        }

        // ====================================================================
        // Stage 3: Zero-Relay-Bandwidth Standalone P2P Hole-Punch via Coord
        // Runs for BOTH Free and Pro before ever touching Relay!
        // ====================================================================
        let coord_url_for_punch = cur_id.wan_config.coord_url.trim().to_string();
        let target_ep_hex = ep_addr.id.to_string();
        let expected_punch_fp = resolved_ticket
            .as_ref()
            .map(|t| t.cert_fingerprint.clone())
            .filter(|s| !s.is_empty())
            .or_else(|| {
                matched_trusted
                    .map(|p| p.cert_fingerprint.clone())
                    .filter(|s| !s.is_empty())
            });

        let mut p2p_host_not_listening = false;
        if winner.is_none() && uses_dingpin && !coord_url_for_punch.is_empty() && target_ep_hex.len() == 64 {
            emit_step(&format_progress_status(
                "p2p",
                "active",
                None,
                Some(&p2p_remote_nat),
                "正在探测 NAT 类型并发起跨网 P2P 打洞...",
            ));
            let punch_outcome = punch_direct_quic_via_coord_client(
                &coord_url_for_punch,
                cur_id.wan_config.allow_insecure_tls,
                &cur_id,
                &target_ep_hex,
                expected_punch_fp,
                &p2p_remote_nat,
                |ln, rn, phase| {
                    let detail = match phase {
                        "stage1_offer" => "正在与电脑交换实时公网 UDP 候选地址...",
                        "stage1_punch" => "正在并发发射 P2P UDP 打洞包（Stage 1）...",
                        "stage2_birthday" => "对称 NAT 穿透中：启动 Stage 2 生日攻击打洞...",
                        _ => "正在跨网 P2P 打洞...",
                    };
                    emit_step(&format_progress_status("p2p", "active", Some(ln), Some(rn), detail));
                },
            )
            .await;

            match punch_outcome {
                CoordPunchClientOutcome::Connected {
                    transport,
                    stage,
                    local_nat,
                    remote_nat,
                } => {
                    p2p_local_nat = local_nat;
                    p2p_remote_nat = remote_nat;
                    emit_step(&format_progress_status(
                        "p2p",
                        "ok",
                        Some(&p2p_local_nat),
                        Some(&p2p_remote_nat),
                        if stage == 2 {
                            "跨网 P2P 打洞成功（Stage 2 对称穿透）"
                        } else {
                            "跨网 P2P 打洞成功（零中继直连）"
                        },
                    ));
                    winner = Some(DialWinner::Direct {
                        is_lan: false,
                        transport,
                    });
                }
                CoordPunchClientOutcome::Failed {
                    local_nat,
                    remote_nat,
                    host_listening,
                    reason,
                } => {
                    tracing::debug!(
                        host_listening,
                        %reason,
                        %local_nat,
                        %remote_nat,
                        "coord standalone P2P punch failed"
                    );
                    p2p_local_nat = local_nat;
                    p2p_remote_nat = remote_nat;
                    p2p_host_not_listening = is_p2p_host_not_listening_failure(host_listening, &reason);
                    emit_step(&format_progress_status(
                        "p2p",
                        "failed",
                        Some(&p2p_local_nat),
                        Some(&p2p_remote_nat),
                        "跨网 P2P 打洞未通",
                    ));
                }
            }
        }

        // ====================================================================
        // Stage 4: Managed Relay Fallback (Pro) vs Clear Free Upgrade Gate
        // ====================================================================
        let free_blocked_relay = is_free_blocked_by_managed_relay(
            crate::identity::is_cloud_managed_build(),
            &cur_id.wan_config,
            cur_id.has_manual_relay_override(),
            &extra_relays,
        );
        if winner.is_none() && free_blocked_relay {
            if should_report_host_offline_instead_of_requires_pro(
                coord_online,
                p2p_host_not_listening,
            ) {
                emit_step(&format_progress_status(
                    "resolve",
                    "failed",
                    None,
                    None,
                    "目标电脑当前离线，请确认电脑已开机并运行 Tally Agent",
                ));
                emit_step("connect failed: host_offline");
                return;
            }
            emit_step(&format_progress_status(
                "relay",
                "requires_pro",
                Some(&p2p_local_nat),
                Some(&p2p_remote_nat),
                "局域网与 P2P 打洞均未打通，跨网中继需要 Pro 权益",
            ));
            emit_step(&format!(
                "connect failed: relay_requires_pro|local_nat={p2p_local_nat}|remote_nat={p2p_remote_nat}"
            ));
            return;
        }

        let can_launch_iroh = winner.is_none() && (!direct_only || ep_addr.ip_addrs().next().is_some());
        if can_launch_iroh {
            emit_step(&format_progress_status(
                "relay",
                "active",
                Some(&p2p_local_nat),
                Some(&p2p_remote_nat),
                if direct_only {
                    "正在尝试备用 P2P 穿透路径..."
                } else {
                    "P2P 直连受限，正在切换云端高速中继通道..."
                },
            ));
            match acquire_shared_iroh_for_client(&shared_iroh, &identity_arc).await {
                Ok((client_ep, client_lease)) => {
                    match tokio::time::timeout(
                        first_dial_timeout,
                        dial_iroh_with_progress(&client_ep, ep_addr.clone(), |step| {
                            emit_step(&format_progress_status(
                                "relay",
                                "active",
                                Some(&p2p_local_nat),
                                Some(&p2p_remote_nat),
                                step,
                            ));
                        }),
                    )
                    .await
                    {
                        Ok(Ok(transport)) => {
                            emit_step(&format_progress_status(
                                "relay",
                                "ok",
                                Some(&p2p_local_nat),
                                Some(&p2p_remote_nat),
                                "云端高速中继通道已建立",
                            ));
                            winner = Some(DialWinner::Iroh {
                                transport,
                                client_lease,
                            });
                        }
                        Ok(Err(e)) => {
                            iroh_dial_err = Some(e);
                        }
                        Err(_) => {
                            iroh_dial_err = Some(crate::error::OpenUUError::Wan(
                                "连接超时：双方中继或直连 UDP 不可达".into(),
                            ));
                        }
                    }
                }
                Err(e) => {
                    iroh_dial_err = Some(e);
                }
            }
        }

        if !is_current() {
            drop(winner);
            return;
        }

        // No application Hello or PIN has been sent on a failed dial.
        let retry_cold_dial = recent_reconnect && winner.is_none();
        let mut direct_handshake_failed = false;
        let mut connect_res: crate::error::Result<(
            Arc<PeerSession>,
            IncomingChannels,
            pb::HelloAck,
            String,
            SharedIrohClientLease,
        )> = match winner {
            Some(DialWinner::Direct { is_lan, transport }) => {
                match tokio::time::timeout(
                    CLIENT_HANDSHAKE_TIMEOUT,
                    transport.handshake_with_options(&cur_id, &pin_owned, false),
                )
                .await
                {
                    Ok(Ok((session, channels, ack, cert_fp, verified_pk))) => {
                        if !is_current() {
                            session.close();
                            return;
                        }
                        let link = session.link_telemetry();
                        let (ticket_lan_ip, ticket_ts_ip) =
                            extract_ticket_lan_and_tailscale(resolved_ticket.as_ref());
                        if let Some(ref t) = resolved_ticket {
                            let ticket_str = t.encode().unwrap_or_default();
                            if let Ok(mut guard) = identity_arc.lock() {
                                let _ = guard.trust_peer(TrustedPeer {
                                    inbound_endpoint_id: String::new(),
                                    device_id: ack.device_id.clone(),
                                    device_name: ack.device_name.clone(),
                                    cert_fingerprint: cert_fp
                                        .unwrap_or_else(|| t.cert_fingerprint.clone()),
                                    endpoint_id: verified_pk
                                        .unwrap_or_else(|| t.endpoint_id.clone()),
                                    device_code: saved_code,
                                    last_relay_url: t
                                        .relay_urls
                                        .first()
                                        .cloned()
                                        .unwrap_or_default(),
                                    last_ticket: ticket_str,
                                    last_connected_ms: now_epoch_ms(),
                                    last_tailscale_ip: ticket_ts_ip,
                                    last_lan_ip: ticket_lan_ip,
                                });
                            }
                        }
                        if let Ok(mut peer) = last_connected_peer.lock() {
                            *peer = ack.device_id.clone();
                        }
                        let conn_msg = if link.mode == LinkMode::Tailscale {
                            format!(
                                "connected to host: {} (Tailscale 直连 {}ms)",
                                ack.device_name, link.rtt_ms
                            )
                        } else if is_lan {
                            format!("connected to host: {} (局域网直连)", ack.device_name)
                        } else {
                            format!(
                                "connected to host: {} (P2P 直连 {}ms)",
                                ack.device_name, link.rtt_ms
                            )
                        };
                        attach_session_callbacks(
                            session,
                            channels,
                            active_session,
                            audio_cb,
                            on_control,
                            on_video,
                            on_status,
                            ctx,
                            &conn_msg,
                            "disconnected from host",
                            None,
                        );
                        return;
                    }
                    Ok(Err(e)) => {
                        if !matches!(e, crate::error::OpenUUError::PairingRejected(_)) {
                            direct_handshake_failed = true;
                        }
                        Err(e)
                    }
                    Err(_) => {
                        direct_handshake_failed = true;
                        Err(crate::error::OpenUUError::Wan(
                            "直连握手超时，正在切换跨网穿透重试...".into(),
                        ))
                    }
                }
            }
            Some(DialWinner::Iroh {
                transport,
                client_lease,
            }) => {
                if let Some(telemetry) = transport.link_telemetry() {
                    emit_step(&format_iroh_tunnel_ready_step(&telemetry));
                }
                match tokio::time::timeout(
                    CLIENT_HANDSHAKE_TIMEOUT,
                    transport.handshake(&cur_id, &pin_owned),
                )
                .await
                {
                    Ok(Ok((session, channels, ack, _cert_fp, verified_pk))) => Ok((
                        session,
                        channels,
                        ack,
                        verified_pk.unwrap_or_default(),
                        client_lease,
                    )),
                    Ok(Err(e)) => {
                        drop(client_lease);
                        Err(e)
                    }
                    Err(_) => {
                        drop(client_lease);
                        Err(crate::error::OpenUUError::Wan(
                            "跨网握手超时：远端主机未响应身份认证".into(),
                        ))
                    }
                }
            }
            None => Err(if direct_only {
                crate::error::OpenUUError::Wan(
                    "纯直连模式连接失败：未发现可达的局域网、Tailscale 或公网直连路径（已禁止使用中继服务器）".into(),
                )
            } else {
                iroh_dial_err.or(last_direct_err).unwrap_or_else(|| {
                    crate::error::OpenUUError::Wan(
                        "连接超时：双方中继或直连 UDP 不可达".into(),
                    )
                })
            }),
        };

        // On non-auth WAN errors: refresh (or reset when idle) the shared `iroh::Endpoint`
        // (handles Wi-Fi/5G/VPN changes and mobile Doze/background socket suspension without
        // breaking an active Host or sibling remote sessions), optionally refresh a stale
        // `openuu://` ticket, and retry once.
        if let Err(ref first_err) = connect_res {
            if !matches!(first_err, crate::error::OpenUUError::PairingRejected(_)) {
                refresh_or_reset_shared_iroh_after_error(&shared_iroh).await;

                if !is_current() {
                    return;
                }

                let mut refreshed_ticket = false;
                if raw_target.starts_with(TICKET_PREFIX)
                    && !cur_id.wan_config.coord_url.trim().is_empty()
                {
                    if let Some(ref orig_ticket) = resolved_ticket {
                        if orig_ticket.endpoint_id.len() == 64 {
                            emit_step("原连接串可能已变更，正在向寻址服务查询最新地址...");
                            if let Ok(resp) = coord_resolve_endpoint(
                                &cur_id.endpoint_id_str(),
                                &cur_id.wan_config.coord_url,
                                cur_id.wan_config.allow_insecure_tls,
                                &orig_ticket.endpoint_id,
                            )
                            .await
                            {
                                if resp.found && !resp.ticket.is_empty() && resp.ticket != raw_target
                                {
                                    if let Ok(mut fresh_ticket) = OpenUUTicket::decode(&resp.ticket) {
                                        if fresh_ticket.endpoint_id == orig_ticket.endpoint_id
                                            && (orig_ticket.device_id.is_empty()
                                                || fresh_ticket.device_id == orig_ticket.device_id)
                                        {
                                            fresh_ticket.cert_fingerprint = orig_ticket.cert_fingerprint.clone();
                                            if let Ok(mut fresh_addr) = fresh_ticket.to_endpoint_addr(&extra_relays) {
                                                if direct_only {
                                                    fresh_addr = strip_relays_from_endpoint_addr(fresh_addr);
                                                }
                                                resolved_ticket = Some(fresh_ticket);
                                                ep_addr = fresh_addr;
                                                refreshed_ticket = true;
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if (retry_cold_dial || refreshed_ticket || has_warm_ep || direct_handshake_failed)
                    && (!direct_only || ep_addr.ip_addrs().next().is_some())
                {
                    if !is_current() {
                        return;
                    }
                    if refreshed_ticket {
                        emit_step("已获取最新在线地址，正在初始化第 2 次穿透重连...");
                    } else {
                        emit_step("检测到本机网络通道可能已失效，正在重建打洞组件并自动重试...");
                    }
                    if let Ok((fresh_ep, retry_lease)) =
                        acquire_shared_iroh_for_client(&shared_iroh, &identity_arc).await
                    {
                        let retry_timeout = if retry_cold_dial {
                            dial_timeout - first_dial_timeout
                        } else {
                            dial_timeout
                        };
                        connect_res = match tokio::time::timeout(
                            retry_timeout,
                            connect_via_iroh_with_progress(
                                &fresh_ep,
                                &cur_id,
                                ep_addr.clone(),
                                &pin_owned,
                                |step| emit_step(step),
                            ),
                        )
                        .await
                        {
                            Ok(Ok((session, channels, ack, verified_pk))) => {
                                Ok((session, channels, ack, verified_pk, retry_lease))
                            }
                            Ok(Err(e)) => Err(e),
                            Err(_) => Err(crate::error::OpenUUError::Wan(
                                format!(
                                    "重试连接超时（{}s）：请检查双方网络/代理或自建中继连通性",
                                    retry_timeout.as_secs()
                                ),
                            )),
                        };
                    }
                }
            }
        }

        match connect_res {
            Ok((session, channels, ack, verified_host_pk, client_lease)) => {
                if !is_current() {
                    session.close();
                    return;
                }
                let link = session.link_telemetry();
                let ticket_str = resolved_ticket
                    .as_ref()
                    .and_then(|t| t.encode().ok())
                    .unwrap_or_default();
                let relay_str = resolved_ticket
                    .as_ref()
                    .and_then(|t| t.relay_urls.first().cloned())
                    .unwrap_or_default();
                let cert_fp_str = resolved_ticket
                    .as_ref()
                    .map(|t| t.cert_fingerprint.clone())
                    .unwrap_or_default();

                let (ticket_lan_ip, ticket_ts_ip) =
                    extract_ticket_lan_and_tailscale(resolved_ticket.as_ref());

                if let Ok(mut guard) = identity_arc.lock() {
                    let _ = guard.trust_peer(TrustedPeer {
                        inbound_endpoint_id: String::new(),
                        device_id: ack.device_id.clone(),
                        device_name: ack.device_name.clone(),
                        cert_fingerprint: cert_fp_str,
                        endpoint_id: verified_host_pk,
                        device_code: saved_code,
                        last_relay_url: relay_str,
                        last_ticket: ticket_str,
                        last_connected_ms: now_epoch_ms(),
                        last_tailscale_ip: ticket_ts_ip,
                        last_lan_ip: ticket_lan_ip,
                    });
                }

                if let Ok(mut peer) = last_connected_peer.lock() {
                    *peer = ack.device_id.clone();
                }
                let mode_zh = match link.mode {
                    LinkMode::Lan => "局域网直连",
                    LinkMode::Tailscale => "Tailscale 直连",
                    LinkMode::WanDirect => "P2P 直连",
                    LinkMode::WanRelay => "中继保底",
                };
                let conn_msg = format!(
                    "connected to host: {} ({} {}ms)",
                    ack.device_name, mode_zh, link.rtt_ms
                );
                attach_session_callbacks(
                    session,
                    channels,
                    active_session,
                    audio_cb,
                    on_control,
                    on_video,
                    on_status,
                    ctx,
                    &conn_msg,
                    "disconnected from host",
                    Some(client_lease),
                );
            }
            Err(e) => {
                let msg = match e {
                    crate::error::OpenUUError::PairingRejected(ref m) => m.clone(),
                    _ if p2p_host_not_listening => "host_offline".to_string(),
                    _ => {
                        let relays: Vec<String> =
                            ep_addr.relay_urls().map(|u| u.to_string()).collect();
                        let direct_cnt = ep_addr.ip_addrs().count();
                        if !direct_only && !relays.is_empty() && cur_id.wan_config.relay_auth_token.trim().is_empty() && free_blocked_relay {
                            format!("relay_requires_pro|local_nat={p2p_local_nat}|remote_nat={p2p_remote_nat}")
                        } else if relays.is_empty() {
                            format!("{e}（无中继地址，候选直连IP={direct_cnt}）")
                        } else {
                            format!(
                                "{e}（目标中继={}，候选直连IP={direct_cnt}）",
                                relays.join(",")
                            )
                        }
                    }
                };
                emit_step(&format!("connect failed: {msg}"));
            }
        }
    });
    rt_ref.register_connect_abort(join.abort_handle());

    0
}

fn split_host_and_port(raw: &str, default_port: u16) -> (String, u16) {
    let trimmed = raw.trim();
    // Bracketed IPv6: `[240e:...]:39481` or `[240e:...]`
    if let Some(rest) = trimmed.strip_prefix('[') {
        if let Some((v6, after)) = rest.split_once(']') {
            if let Some(p_str) = after.strip_prefix(':') {
                if let Ok(p) = p_str.parse::<u16>() {
                    return (v6.to_string(), p);
                }
            }
            return (v6.to_string(), default_port);
        }
    }
    // Unbracketed IPv6 literal has multiple colons (`240e:390::1`)
    if trimmed.matches(':').count() > 1 {
        return (trimmed.to_string(), default_port);
    }
    if let Some((h, p_str)) = trimmed.rsplit_once(':') {
        if let Ok(p) = p_str.parse::<u16>() {
            return (h.to_string(), p);
        }
    }
    (trimmed.to_string(), default_port)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_disconnect(rt: *mut OpenUURuntime) {
    if rt.is_null() {
        return;
    }
    let rt = &*rt;
    rt.cancel_in_flight_connect();
    if let Ok(mut guard) = rt.active_session.current.lock() {
        if let Some(session) = guard.take() {
            session.close();
        }
    }
    rt.active_session.ended_notify.notify_waiters();
}

#[no_mangle]
pub unsafe extern "C" fn openuu_update_host_diag_state(
    rt: *mut OpenUURuntime,
    active_streams: u32,
    target_fps: u32,
    dynamic_res_enabled: bool,
    has_screen_permission: bool,
    has_input_permission: bool,
) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if rt.is_null() {
            return -1;
        }
        let rt_ref = &*rt;
        let cur_id = rt_ref.snapshot_identity();
        let cached_nat = rt_ref
            .shared_iroh
            .cached_stun_outcome()
            .map(|outcome| outcome.nat_type_code())
            .unwrap_or("unknown");
        let local_env = crate::wan::detect_local_network_env();
        let mut snap = HostDiagSnapshot {
            host_name: cur_id.device_name,
            host_os: std::env::consts::OS.to_string(),
            active_streams,
            target_fps: if target_fps > 0 { target_fps } else { 45 },
            dynamic_res_enabled,
            has_screen_permission,
            has_input_permission,
            host_nat_type: cached_nat.to_string(),
            host_has_ipv6: local_env.has_global_ipv6,
            host_tun_detected: local_env.tun_detected,
            host_tun_interface: local_env.tun_interface,
            host_proxy_detected: local_env.proxy_detected,
            host_proxy_detail: local_env.proxy_detail,
        };
        if let Ok(mut g) = rt_ref.host_diag_state.write() {
            if !g.host_nat_type.is_empty() && g.host_nat_type != "unknown" {
                snap.host_nat_type.clone_from(&g.host_nat_type);
            }
            *g = snap.clone();
        }
        if let Ok(g) = rt_ref.active_session.current.lock() {
            if let Some(sess) = g.as_ref() {
                sess.set_host_diag_snapshot(snap);
            }
        }
        0
    }))
    .unwrap_or(-99)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_cancel_diagnosis(rt: *mut OpenUURuntime) {
    if rt.is_null() {
        return;
    }
    let rt_ref = &*rt;
    rt_ref.cancel_in_flight_diag();
}

fn enrich_diag_report(
    rep: &mut LinkDiagReport,
    local_nat_opt: Option<&str>,
    ticket_opt: Option<&OpenUUTicket>,
) {
    if let Some(nat) = local_nat_opt {
        if !nat.is_empty() {
            rep.local_nat_type = nat.to_string();
        }
    }
    if let Some(t) = ticket_opt {
        let cand = t.analyze_candidates();
        if cand.has_global_ipv6 {
            rep.remote_has_ipv6 = true;
        }
        if cand.has_public_ipv4 {
            rep.remote_has_public_ipv4 = true;
        }
        // A current host can explicitly report inconclusive STUN results.
        // Use ticket heuristics only when no measurement was reported.
        if rep.remote_nat_type.is_empty()
            || (!rep.probe_supported && rep.remote_nat_type == "unknown")
        {
            rep.remote_nat_type = cand.nat_type_hint;
        }
    }
}

fn emit_diag_report(on_result: Option<OpenUUStatusCallback>, ctx: SendPtr, mut report: LinkDiagReport) {
    for text in [&mut report.error, &mut report.host_name, &mut report.transport_protocol, &mut report.remote_addr] {
        *text = text.replace("OpenUU", "Tally").replace("openuu", "Tally").replace("OPENUU", "TALLY");
    }
    if let Ok(json) = serde_json::to_string(&report) {
        emit_status(on_result, ctx, &json);
    }
}

fn emit_diag_failure_report(
    on_result: Option<OpenUUStatusCallback>,
    ctx: SendPtr,
    mode: ConnectionMode,
    local_nat_opt: Option<&str>,
    ticket_opt: Option<&OpenUUTicket>,
    err_msg: impl Into<String>,
) {
    let local_env = crate::wan::detect_local_network_env();
    let mut rep = LinkDiagReport {
        ok: false,
        error: err_msg.into(),
        link_mode: if mode == ConnectionMode::Tailscale {
            "tailscale".into()
        } else {
            String::new()
        },
        local_has_ipv6: local_env.has_global_ipv6,
        local_tun_detected: local_env.tun_detected,
        local_tun_interface: local_env.tun_interface,
        local_proxy_detected: local_env.proxy_detected,
        local_proxy_detail: local_env.proxy_detail,
        local_nat_type: "unknown".to_string(),
        remote_nat_type: "unknown".to_string(),
        ..LinkDiagReport::default()
    };
    enrich_diag_report(&mut rep, local_nat_opt, ticket_opt);
    emit_diag_report(on_result, ctx, rep);
}

#[no_mangle]
pub unsafe extern "C" fn openuu_diagnose_active_session(
    rt: *mut OpenUURuntime,
    on_progress: Option<OpenUUStatusCallback>,
    on_result: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if rt.is_null() {
            return -1;
        }
        let rt_ref = &*rt;
        let Some(session) = rt_ref.active_session.current.lock().ok().and_then(|g| g.clone()) else {
            return -3;
        };
        let shared_iroh = Arc::clone(&rt_ref.shared_iroh);
        let peer_ep_id = session.iroh_connection().map(|c| c.remote_id().to_string());
        let saved_ticket = rt_ref.identity.lock().ok().and_then(|id| {
            let ep = peer_ep_id.as_deref().unwrap_or("");
            id.trusted_peers
                .values()
                .find(|tp| (!ep.is_empty() && tp.endpoint_id == ep) || tp.device_name == session.peer_name())
                .filter(|tp| tp.last_ticket.starts_with(TICKET_PREFIX))
                .and_then(|tp| OpenUUTicket::decode(&tp.last_ticket).ok())
        });
        let ctx = SendPtr::new(user_ctx);
        let (attempt_id, attempt_seq) = rt_ref.begin_diag_attempt();
        let join = rt_ref.tokio_rt.spawn(async move {
            let is_current = || attempt_seq.load(Ordering::SeqCst) == attempt_id;
            let cached_nat = shared_iroh
                .cached_stun_outcome()
                .map(|s| s.nat_type_code().to_string())
                .filter(|s| s != "unknown");
            let tailscale = session.link_telemetry().mode == LinkMode::Tailscale;
            let nat_fut = async {
                if tailscale {
                    "unknown".to_string()
                } else if let Some(n) = cached_nat {
                    n
                } else {
                    crate::wan::diagnose_nat_type().await.to_string()
                }
            };
            let diag_fut = session.run_link_diagnostics(true, 0, "", "", false, |step| {
                if is_current() {
                    emit_status(on_progress, ctx, step);
                }
            });
            let (mut report, local_nat) = tokio::join!(diag_fut, nat_fut);
            if !tailscale {
                enrich_diag_report(&mut report, Some(&local_nat), saved_ticket.as_ref());
            }
            if is_current() {
                emit_diag_report(on_result, ctx, report);
            }
        });
        rt_ref.register_diag_abort(join.abort_handle());
        0
    }))
    .unwrap_or(-99)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_diagnose_target(
    rt: *mut OpenUURuntime,
    target: *const c_char,
    default_port: u16,
    pin: *const c_char,
    on_progress: Option<OpenUUStatusCallback>,
    on_result: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    diagnose_target(
        rt,
        target,
        default_port,
        pin,
        ConnectionOptions::default(),
        on_progress,
        on_result,
        user_ctx,
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_diagnose_target_in_mode(
    rt: *mut OpenUURuntime,
    target: *const c_char,
    default_port: u16,
    pin: *const c_char,
    options_json: *const c_char,
    on_progress: Option<OpenUUStatusCallback>,
    on_result: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    let Some(options) = ConnectionOptions::from_ffi(options_json) else {
        return -5;
    };
    diagnose_target(
        rt,
        target,
        default_port,
        pin,
        options,
        on_progress,
        on_result,
        user_ctx,
    )
}

unsafe fn diagnose_target(
    rt: *mut OpenUURuntime,
    target: *const c_char,
    default_port: u16,
    pin: *const c_char,
    options: ConnectionOptions,
    on_progress: Option<OpenUUStatusCallback>,
    on_result: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if rt.is_null() || target.is_null() || pin.is_null() {
            return -1;
        }
        let rt_ref = &*rt;
        let Ok(target_str) = CStr::from_ptr(target).to_str() else {
            return -2;
        };
        let Ok(pin_str) = CStr::from_ptr(pin).to_str() else {
            return -3;
        };
        let raw_target = target_str.trim().to_string();
        if raw_target.is_empty() {
            return -4;
        }
        let pin_owned = pin_str.trim().to_string();
        let mode = options.mode;
        let fallback_port = if default_port == 0 { 39481 } else { default_port };

        let identity_arc = Arc::clone(&rt_ref.identity);
        let discovery_arc = Arc::clone(&rt_ref.discovery);
        let shared_iroh = Arc::clone(&rt_ref.shared_iroh);
        let ctx = SendPtr::new(user_ctx);
        let (attempt_id, attempt_seq) = rt_ref.begin_diag_attempt();

        let join = rt_ref.tokio_rt.spawn(async move {
            let is_current = || attempt_seq.load(Ordering::SeqCst) == attempt_id;
            let emit_step = |msg: &str| {
                if is_current() {
                    emit_status(on_progress, ctx, msg);
                }
            };

            let t_dial_start = Instant::now();
            emit_step("stage:handshake");

            let cur_id = identity_arc.lock().unwrap().clone();
            if mode == ConnectionMode::Tailscale {
                let result = async {
                    let addr = tailscale_socket(&raw_target, fallback_port)?;
                    let fingerprint = options.fingerprint(&cur_id, addr);
                    let (session, _channels, ack, _, _) = tokio::time::timeout(
                        CLIENT_HANDSHAKE_TIMEOUT,
                        connect_to_host_pinned_with_options(&cur_id, addr, &pin_owned, fingerprint, true),
                    ).await.map_err(|_| crate::error::OpenUUError::Wan("direct connection timed out".into()))??;
                    let hs_ms = t_dial_start.elapsed().as_millis().min(99999) as u32;
                    let report = session.run_link_diagnostics(
                        false, hs_ms, &ack.device_name, &ack.os, false, |step| emit_step(step),
                    ).await;
                    session.close();
                    Ok::<_, crate::error::OpenUUError>(report)
                }.await;
                if is_current() {
                    match result {
                        Ok(report) => emit_diag_report(on_result, ctx, report),
                        Err(e) => emit_diag_failure_report(on_result, ctx, mode, None, None, format!("{e}")),
                    }
                }
                return;
            }

            let norm_code = normalize_device_code(&raw_target);

            // 1. Same-LAN mDNS Fast Path
            let predecoded_ticket = if raw_target.starts_with(TICKET_PREFIX) {
                OpenUUTicket::decode(&raw_target).ok()
            } else {
                None
            };
            let lan_peer = discovery_arc.lock().ok().and_then(|g| {
                discover_direct_peer(g.as_ref()?, &cur_id, &raw_target, predecoded_ticket.as_ref())
            });

            let lan_candidate = lan_peer.as_ref().and_then(|(peer, fingerprint)| {
                let ip = peer.addresses.iter().copied().find(|&ip| mode.allows_ip(ip))?;
                let addr = SocketAddr::new(ip, peer.port);
                Some((addr, fingerprint.clone().or_else(|| options.fingerprint(&cur_id, addr)), peer.device_name.clone()))
            }).or_else(|| options.lan_hint(fallback_port, &cur_id));
            if let Some((lan_addr, expected_fp, _)) = lan_candidate {
                    if let Ok(Ok((session, _ch, ack, _, _))) = tokio::time::timeout(
                        Duration::from_millis(1800),
                        connect_to_host_pinned_with_options(
                            &cur_id,
                            lan_addr,
                            &pin_owned,
                            expected_fp,
                            true,
                        ),
                    )
                    .await
                    {
                        if !is_current() {
                            session.close();
                            return;
                        }
                        let hs_ms = t_dial_start.elapsed().as_millis().min(99999) as u32;
                        let mut report = session
                            .run_link_diagnostics(
                                false,
                                hs_ms,
                                &ack.device_name,
                                &ack.os,
                                true,
                                |step| emit_step(step),
                            )
                            .await;
                        let cached_nat = shared_iroh
                            .cached_stun_outcome()
                            .map(|s| s.nat_type_code().to_string());
                        enrich_diag_report(
                            &mut report,
                            cached_nat.as_deref(),
                            predecoded_ticket.as_ref(),
                        );
                        session.close();
                        if is_current() {
                            emit_diag_report(on_result, ctx, report);
                        }
                        return;
                    }
            }

            // 2. Resolve Ticket / EndpointAddr or Direct IP:Port
            let direct_only = cur_id.wan_config.direct_only_no_relay;
            let extra_relays = if direct_only {
                Vec::new()
            } else {
                parse_custom_relay_urls(&cur_id.wan_config.relay_url)
            };
            let mut resolved_ticket: Option<OpenUUTicket> = None;
            let mut target_ep_addr: Option<EndpointAddr> = None;
            let mut coord_online: Option<bool> = None;
            let emit_fail = |t_opt: Option<&OpenUUTicket>, msg: String| {
                if is_current() {
                    let cached_nat = shared_iroh
                        .cached_stun_outcome()
                        .map(|s| s.nat_type_code().to_string());
                    emit_diag_failure_report(
                        on_result,
                        ctx,
                        mode,
                        cached_nat.as_deref(),
                        t_opt,
                        msg,
                    );
                }
            };

            if raw_target.starts_with(TICKET_PREFIX) {
                match OpenUUTicket::decode(&raw_target) {
                    Ok(t) => match t.to_endpoint_addr(&extra_relays) {
                        Ok(addr) => {
                            target_ep_addr = Some(addr);
                            resolved_ticket = Some(t);
                        }
                        Err(e) => {
                            emit_fail(Some(&t), format!("{e}"));
                            return;
                        }
                    },
                    Err(e) => {
                        emit_fail(None, format!("{e}"));
                        return;
                    }
                }
            } else if norm_code.len() == 9 {
                let mut rate_limited = false;
                let mut last_coord_wan_err: Option<String> = None;
                let trusted_entry = cur_id.find_trusted_by_code_or_id(&norm_code).cloned();

                if !cur_id.wan_config.coord_url.trim().is_empty() {
                    let mut resolve_res = if !pin_owned.trim().is_empty() {
                        coord_resolve_code(
                            &cur_id.endpoint_id_str(),
                            &cur_id.wan_config.coord_url,
                            cur_id.wan_config.allow_insecure_tls,
                            &norm_code,
                            &pin_owned,
                        )
                        .await
                    } else {
                        Err(crate::error::OpenUUError::PairingRejected(
                            UNIFIED_AUTH_OR_CODE_ERR.into(),
                        ))
                    };

                    if resolve_res.is_err() {
                        let is_rl = matches!(
                            resolve_res,
                            Err(crate::error::OpenUUError::PairingRejected(ref m)) if m == RATE_LIMIT_ERR
                        );
                        if !is_rl {
                            let fallback_ep = trusted_entry
                                .as_ref()
                                .map(|tp| tp.endpoint_id.as_str())
                                .filter(|s| !s.is_empty())
                                .or_else(|| {
                                    let hint = options.peer_hint.trim();
                                    PublicKey::from_str(hint).ok().map(|_| hint)
                                });
                            if let Some(ep_id) = fallback_ep {
                                match coord_resolve_endpoint(
                                    &cur_id.endpoint_id_str(),
                                    &cur_id.wan_config.coord_url,
                                    cur_id.wan_config.allow_insecure_tls,
                                    ep_id,
                                )
                                .await
                                {
                                    Ok(ep_resp) => {
                                        coord_online = Some(ep_resp.found && ep_resp.online);
                                        resolve_res = Ok(ep_resp);
                                    }
                                    Err(crate::error::OpenUUError::Wan(m)) => {
                                        resolve_res = Err(crate::error::OpenUUError::Wan(m));
                                    }
                                    Err(crate::error::OpenUUError::PairingRejected(_)) => {
                                        coord_online = Some(false);
                                    }
                                    Err(_) => {}
                                }
                            }
                        }
                    }

                    match resolve_res {
                        Ok(resp) if resp.found && !resp.ticket.is_empty() => {
                            coord_online = Some(resp.online);
                            if let Ok(t) = OpenUUTicket::decode(&resp.ticket) {
                                if let Ok(addr) = t.to_endpoint_addr(&extra_relays) {
                                    target_ep_addr = Some(addr);
                                    resolved_ticket = Some(t);
                                }
                            }
                        }
                        Ok(_) => {
                            coord_online = Some(false);
                        }
                        Err(crate::error::OpenUUError::PairingRejected(ref m))
                            if m == RATE_LIMIT_ERR =>
                        {
                            rate_limited = true;
                        }
                        Err(crate::error::OpenUUError::Wan(ref m)) => {
                            last_coord_wan_err = Some(m.clone());
                        }
                        _ => {}
                    }
                }

                if !rate_limited && target_ep_addr.is_none() {
                    if let Some(tp) = trusted_entry {
                        if tp.last_ticket.starts_with(TICKET_PREFIX) {
                            if let Ok(t) = OpenUUTicket::decode(&tp.last_ticket) {
                                if let Ok(addr) = t.to_endpoint_addr(&extra_relays) {
                                    target_ep_addr = Some(addr);
                                    resolved_ticket = Some(t);
                                }
                            }
                        }
                        if target_ep_addr.is_none() && !tp.endpoint_id.is_empty() {
                            if let Ok(pk) = PublicKey::from_str(&tp.endpoint_id) {
                                let addrs: Vec<TransportAddr> = extra_relays
                                    .iter()
                                    .cloned()
                                    .map(TransportAddr::Relay)
                                    .collect();
                                target_ep_addr = Some(EndpointAddr::from_parts(pk, addrs));
                            }
                        }
                    }
                }

                if target_ep_addr.is_none() {
                    if !rate_limited && last_coord_wan_err.is_none() && coord_online == Some(false) {
                        emit_fail(
                            resolved_ticket.as_ref(),
                            "host_offline: 目标电脑当前离线，请确认电脑已开机并运行 Tally Agent".to_string(),
                        );
                        return;
                    }
                    let hint = if rate_limited {
                        RATE_LIMIT_ERR.to_string()
                    } else if cur_id.wan_config.coord_url.trim().is_empty() {
                        "未配置 9 位设备码寻址服务地址".to_string()
                    } else if let Some(ref wan_err) = last_coord_wan_err {
                        wan_err.clone()
                    } else {
                        UNIFIED_AUTH_OR_CODE_ERR.to_string()
                    };
                    emit_fail(resolved_ticket.as_ref(), hint);
                    return;
                }
            } else if let Some(tp) = cur_id.find_trusted_by_code_or_id(&raw_target) {
                if !cur_id.wan_config.coord_url.trim().is_empty() {
                    let used_endpoint_lookup = pin_owned.trim().is_empty() || tp.device_code.len() != 9;
                    let resolve_res = if !used_endpoint_lookup {
                        coord_resolve_code(
                            &cur_id.endpoint_id_str(),
                            &cur_id.wan_config.coord_url,
                            cur_id.wan_config.allow_insecure_tls,
                            &tp.device_code,
                            &pin_owned,
                        )
                        .await
                    } else if !tp.endpoint_id.is_empty() {
                        coord_resolve_endpoint(
                            &cur_id.endpoint_id_str(),
                            &cur_id.wan_config.coord_url,
                            cur_id.wan_config.allow_insecure_tls,
                            &tp.endpoint_id,
                        )
                        .await
                    } else {
                        Err(crate::error::OpenUUError::PairingRejected(
                            UNIFIED_AUTH_OR_CODE_ERR.into(),
                        ))
                    };
                    match resolve_res {
                        Ok(resp) => {
                            coord_online = Some(resp.found && resp.online);
                            if resp.found {
                                if let Ok(t) = OpenUUTicket::decode(&resp.ticket) {
                                    if let Ok(addr) = t.to_endpoint_addr(&extra_relays) {
                                        target_ep_addr = Some(addr);
                                        resolved_ticket = Some(t);
                                    }
                                }
                            }
                        }
                        Err(crate::error::OpenUUError::PairingRejected(_)) if used_endpoint_lookup => {
                            coord_online = Some(false);
                        }
                        _ => {}
                    }
                }
                if target_ep_addr.is_none() && tp.last_ticket.starts_with(TICKET_PREFIX) {
                    if let Ok(t) = OpenUUTicket::decode(&tp.last_ticket) {
                        if let Ok(addr) = t.to_endpoint_addr(&extra_relays) {
                            target_ep_addr = Some(addr);
                            resolved_ticket = Some(t);
                        }
                    }
                }
                if target_ep_addr.is_none() && !tp.endpoint_id.is_empty() {
                    if let Ok(pk) = PublicKey::from_str(&tp.endpoint_id) {
                        let addrs: Vec<TransportAddr> = extra_relays
                            .iter()
                            .cloned()
                            .map(TransportAddr::Relay)
                            .collect();
                        target_ep_addr = Some(EndpointAddr::from_parts(pk, addrs));
                    }
                }
                if target_ep_addr.is_none() && !tp.last_ticket.is_empty() {
                    let (h, p) = split_host_and_port(&tp.last_ticket, fallback_port);
                    if let Some(sa) = resolve_host_socket_addr(&h, p).await.ok().filter(|sa| mode.allows_ip(sa.ip())) {
                        let fp = Some(tp.cert_fingerprint.clone()).filter(|s| !s.is_empty());
                        match connect_to_host_pinned_with_options(&cur_id, sa, &pin_owned, fp, true)
                            .await
                        {
                            Ok((session, _ch, ack, _, _)) => {
                                if !is_current() {
                                    session.close();
                                    return;
                                }
                                let hs_ms = t_dial_start.elapsed().as_millis().min(99999) as u32;
                                let mut report = session
                                    .run_link_diagnostics(
                                        false,
                                        hs_ms,
                                        &ack.device_name,
                                        &ack.os,
                                        false,
                                        |step| emit_step(step),
                                    )
                                    .await;
                                let cached_nat = shared_iroh
                                    .cached_stun_outcome()
                                    .map(|s| s.nat_type_code().to_string());
                                enrich_diag_report(
                                    &mut report,
                                    cached_nat.as_deref(),
                                    resolved_ticket.as_ref(),
                                );
                                session.close();
                                if is_current() {
                                    emit_diag_report(on_result, ctx, report);
                                }
                                return;
                            }
                            Err(e) => {
                                emit_fail(resolved_ticket.as_ref(), format!("{e}"));
                                return;
                            }
                        }
                    }
                }
            } else if let Ok(pk) = PublicKey::from_str(&raw_target) {
                if !cur_id.wan_config.coord_url.trim().is_empty() {
                    match coord_resolve_endpoint(
                        &cur_id.endpoint_id_str(),
                        &cur_id.wan_config.coord_url,
                        cur_id.wan_config.allow_insecure_tls,
                        &raw_target,
                    )
                    .await
                    {
                        Ok(resp) => {
                            coord_online = Some(resp.found && resp.online);
                            if resp.found && !resp.ticket.is_empty() {
                                if let Ok(t) = OpenUUTicket::decode(&resp.ticket) {
                                    if let Ok(addr) = t.to_endpoint_addr(&extra_relays) {
                                        target_ep_addr = Some(addr);
                                        resolved_ticket = Some(t);
                                    }
                                }
                            }
                        }
                        Err(crate::error::OpenUUError::PairingRejected(_)) => {
                            coord_online = Some(false);
                        }
                        Err(_) => {}
                    }
                }
                if target_ep_addr.is_none() {
                    let addrs: Vec<TransportAddr> = extra_relays
                        .iter()
                        .cloned()
                        .map(TransportAddr::Relay)
                        .collect();
                    target_ep_addr = Some(EndpointAddr::from_parts(pk, addrs));
                }
            } else {
                // Direct IPv4 / IPv6 / DDNS hostname[:port]
                let (host_part, port_part) = split_host_and_port(&raw_target, fallback_port);
                match resolve_host_socket_addr(&host_part, port_part).await {
                    Ok(addr) if mode.allows_ip(addr.ip()) => {
                        let fingerprint = if mode == ConnectionMode::Dingpin {
                            options.fingerprint(&cur_id, addr)
                        } else { None };
                        match connect_to_host_pinned_with_options(
                            &cur_id, addr, &pin_owned, fingerprint, true,
                        )
                        .await
                        {
                            Ok((session, _ch, ack, _, _)) => {
                                if !is_current() {
                                    session.close();
                                    return;
                                }
                                let hs_ms = t_dial_start.elapsed().as_millis().min(99999) as u32;
                                let mut report = session
                                    .run_link_diagnostics(
                                        false,
                                        hs_ms,
                                        &ack.device_name,
                                        &ack.os,
                                        false,
                                        |step| emit_step(step),
                                    )
                                    .await;
                                let cached_nat = shared_iroh
                                    .cached_stun_outcome()
                                    .map(|s| s.nat_type_code().to_string());
                                enrich_diag_report(&mut report, cached_nat.as_deref(), None);
                                session.close();
                                if is_current() {
                                    emit_diag_report(on_result, ctx, report);
                                }
                                return;
                            }
                            Err(e) => {
                                emit_fail(None, format!("{e}"));
                                return;
                            }
                        }
                    }
                    Ok(_) => {
                        emit_fail(None, "select Tailscale for this address".into());
                        return;
                    }
                    Err(e) => {
                        emit_fail(None, format!("{e}"));
                        return;
                    }
                }
            }

            let Some(mut ep_addr) = target_ep_addr else {
                emit_fail(
                    resolved_ticket.as_ref(),
                    UNIFIED_AUTH_OR_CODE_ERR.to_string(),
                );
                return;
            };
            ep_addr = mode.filter_endpoint(ep_addr);
            if direct_only {
                ep_addr = strip_relays_from_endpoint_addr(ep_addr);
            }

            // 3. Same-Subnet LAN check & Happy-Eyeballs race with `diagnostic_only = true`
            let same_subnet_lan_sa: Option<(SocketAddr, Option<String>)> = resolved_ticket
                .as_ref()
                .filter(|t| t.lan_quic_port > 0)
                .and_then(|t| {
                    let my_lan_v4s = local_private_ipv4s();
                    let lan_v4 = t.direct_addrs.iter().find_map(|sa| match sa.ip() {
                        std::net::IpAddr::V4(v4)
                            if my_lan_v4s
                                .iter()
                                .any(|mine| shares_ipv4_lan_subnet(*mine, v4)) =>
                        {
                            Some(v4)
                        }
                        _ => None,
                    })?;
                    let expected_fp = Some(t.cert_fingerprint.clone()).filter(|s| !s.is_empty())?;
                    Some((
                        SocketAddr::new(std::net::IpAddr::V4(lan_v4), t.lan_quic_port),
                        Some(expected_fp),
                    ))
                });
            // Only local L2 mDNS multicast discovery (`lan_peer.is_some()`) proves two devices are physically
            // on the same LAN. Never treat matching RFC1918 subnets (e.g. two different homes both using
            // `192.168.1.x` or `192.168.31.x`) as proof of sharing a physical LAN!
            let proven_same_lan = lan_peer.is_some();

            if let Some((lan_sa, expected_fp)) = same_subnet_lan_sa {
                if let Ok(Ok((session, _ch, ack, _, _))) = tokio::time::timeout(
                    Duration::from_millis(900),
                    connect_to_host_pinned_with_options(
                        &cur_id,
                        lan_sa,
                        &pin_owned,
                        expected_fp,
                        true,
                    ),
                )
                .await
                {
                    if !is_current() {
                        session.close();
                        return;
                    }
                    let hs_ms = t_dial_start.elapsed().as_millis().min(99999) as u32;
                    let mut report = session
                        .run_link_diagnostics(
                            false,
                            hs_ms,
                            &ack.device_name,
                            &ack.os,
                            true,
                            |step| emit_step(step),
                        )
                        .await;
                    let cached_nat = shared_iroh
                        .cached_stun_outcome()
                        .map(|s| s.nat_type_code().to_string());
                    enrich_diag_report(
                        &mut report,
                        cached_nat.as_deref(),
                        resolved_ticket.as_ref(),
                    );
                    session.close();
                    if is_current() {
                        emit_diag_report(on_result, ctx, report);
                    }
                    return;
                }
            }

            if mode == ConnectionMode::Automatic && !local_tailscale_ips().is_empty() {
                if let Some(t) = resolved_ticket.as_ref().filter(|t| !t.cert_fingerprint.is_empty()) {
                    let port = if t.lan_quic_port > 0 { t.lan_quic_port } else { fallback_port };
                    if let Some(ts_sa) = t
                        .direct_addrs
                        .iter()
                        .copied()
                        .find(|sa| is_tailscale_ip(sa.ip()))
                        .map(|sa| SocketAddr::new(sa.ip(), port))
                    {
                        let expected_fp = Some(t.cert_fingerprint.clone()).filter(|s| !s.is_empty());
                        if let Ok(Ok((session, _ch, ack, _, _))) = tokio::time::timeout(
                            Duration::from_millis(1800),
                            connect_to_host_pinned_with_options(
                                &cur_id,
                                ts_sa,
                                &pin_owned,
                                expected_fp,
                                true,
                            ),
                        )
                        .await
                        {
                            if !is_current() {
                                session.close();
                                return;
                            }
                            let hs_ms = t_dial_start.elapsed().as_millis().min(99999) as u32;
                            let mut report = session
                                .run_link_diagnostics(
                                    false,
                                    hs_ms,
                                    &ack.device_name,
                                    &ack.os,
                                    false,
                                    |step| emit_step(step),
                                )
                                .await;
                            let cached_nat = shared_iroh
                                .cached_stun_outcome()
                                .map(|s| s.nat_type_code().to_string());
                            enrich_diag_report(
                                &mut report,
                                cached_nat.as_deref(),
                                resolved_ticket.as_ref(),
                            );
                            session.close();
                            if is_current() {
                                emit_diag_report(on_result, ctx, report);
                            }
                            return;
                        }
                    }
                }
            }

            if should_report_host_offline_after_direct_fail(coord_online) {
                emit_fail(
                    resolved_ticket.as_ref(),
                    "host_offline: 目标电脑当前离线，请确认电脑已开机并运行 Tally Agent".to_string(),
                );
                return;
            }

            // 3.5 Standalone zero-media P2P hole-punch via coord before falling back to relay
            let coord_url_diag = cur_id.wan_config.coord_url.trim().to_string();
            let target_ep_diag = ep_addr.id.to_string();
            let mut diag_local_nat: Option<String> = None;
            let mut diag_remote_nat: Option<String> = None;
            let mut diag_p2p_host_not_listening = false;
            if !coord_url_diag.is_empty() && target_ep_diag.len() == 64 {
                emit_step("stage:path");
                let expected_fp_diag = resolved_ticket
                    .as_ref()
                    .map(|t| t.cert_fingerprint.clone())
                    .filter(|s| !s.is_empty());
                let fallback_rn = resolved_ticket
                    .as_ref()
                    .map(|t| t.analyze_candidates().nat_type_hint)
                    .unwrap_or_else(|| "unknown".to_string());
                match punch_direct_quic_via_coord_client(
                    &coord_url_diag,
                    cur_id.wan_config.allow_insecure_tls,
                    &cur_id,
                    &target_ep_diag,
                    expected_fp_diag,
                    &fallback_rn,
                    |_, _, _| {},
                )
                .await
                {
                    CoordPunchClientOutcome::Connected {
                        transport,
                        local_nat,
                        remote_nat,
                        ..
                    } => {
                        if let Ok(Ok((session, _ch, ack, _, _))) = tokio::time::timeout(
                            CLIENT_HANDSHAKE_TIMEOUT,
                            transport.handshake_with_options(&cur_id, &pin_owned, true),
                        )
                        .await
                        {
                            if !is_current() {
                                session.close();
                                return;
                            }
                            let hs_ms = t_dial_start.elapsed().as_millis().min(99999) as u32;
                            let mut report = session
                                .run_link_diagnostics(
                                    false,
                                    hs_ms,
                                    &ack.device_name,
                                    &ack.os,
                                    proven_same_lan,
                                    |step| emit_step(step),
                                )
                                .await;
                            if report.remote_nat_type.is_empty() || report.remote_nat_type == "unknown" {
                                report.remote_nat_type = remote_nat;
                            }
                            enrich_diag_report(&mut report, Some(&local_nat), resolved_ticket.as_ref());
                            session.close();
                            if is_current() {
                                emit_diag_report(on_result, ctx, report);
                            }
                            return;
                        }
                    }
                    CoordPunchClientOutcome::Failed {
                        local_nat,
                        remote_nat,
                        host_listening,
                        reason,
                    } => {
                        diag_local_nat = Some(local_nat);
                        diag_remote_nat = Some(remote_nat);
                        diag_p2p_host_not_listening =
                            is_p2p_host_not_listening_failure(host_listening, &reason);
                    }
                }
            }

            if is_free_blocked_by_managed_relay(
                crate::identity::is_cloud_managed_build(),
                &cur_id.wan_config,
                cur_id.has_manual_relay_override(),
                &extra_relays,
            ) {
                if should_report_host_offline_instead_of_requires_pro(
                    coord_online,
                    diag_p2p_host_not_listening,
                ) {
                    emit_fail(
                        resolved_ticket.as_ref(),
                        "host_offline: 目标电脑当前离线，请确认电脑已开机并运行 Tally Agent".to_string(),
                    );
                    return;
                }
                if is_current() {
                    let local_env = crate::wan::detect_local_network_env();
                    let mut rep = LinkDiagReport {
                        ok: false,
                        error: "relay_requires_pro: 局域网与跨网 P2P 打洞均未通，需升级 Pro 开启云端高速中继（或开启 Tailscale 直连）".to_string(),
                        local_has_ipv6: local_env.has_global_ipv6,
                        local_tun_detected: local_env.tun_detected,
                        local_tun_interface: local_env.tun_interface,
                        local_proxy_detected: local_env.proxy_detected,
                        local_proxy_detail: local_env.proxy_detail,
                        local_nat_type: diag_local_nat.unwrap_or_else(|| "unknown".to_string()),
                        remote_nat_type: diag_remote_nat.unwrap_or_else(|| "unknown".to_string()),
                        ..LinkDiagReport::default()
                    };
                    enrich_diag_report(&mut rep, None, resolved_ticket.as_ref());
                    emit_diag_report(on_result, ctx, rep);
                }
                return;
            }

            if direct_only && ep_addr.ip_addrs().next().is_none() {
                emit_fail(
                    resolved_ticket.as_ref(),
                    "纯直连模式连接失败：未发现可达的局域网、Tailscale 或公网直连路径（已禁止使用中继服务器）"
                        .to_string(),
                );
                return;
            }

            let (client_ep, _client_lease) =
                match acquire_shared_iroh_for_client(&shared_iroh, &identity_arc).await {
                    Ok(pair) => pair,
                    Err(e) => {
                        emit_fail(resolved_ticket.as_ref(), format!("{e}"));
                        return;
                    }
                };

            let pending = match tokio::time::timeout(
                Duration::from_secs(16),
                dial_iroh_with_progress(&client_ep, ep_addr, |_| {}),
            )
            .await
            {
                Ok(Ok(p)) => p,
                Ok(Err(e)) => {
                    emit_fail(resolved_ticket.as_ref(), format!("{e}"));
                    return;
                }
                Err(_) => {
                    emit_fail(
                        resolved_ticket.as_ref(),
                        "连接超时：对方设备离线或中继/UDP 不可达".to_string(),
                    );
                    return;
                }
            };

            match tokio::time::timeout(
                CLIENT_HANDSHAKE_TIMEOUT,
                pending.handshake_with_options(&cur_id, &pin_owned, true),
            )
            .await
            {
                Ok(Ok((session, _ch, ack, _, _))) => {
                    if !is_current() {
                        session.close();
                        return;
                    }
                    let hs_ms = t_dial_start.elapsed().as_millis().min(99999) as u32;
                    let cached_nat = shared_iroh
                        .cached_stun_outcome()
                        .map(|s| s.nat_type_code().to_string())
                        .filter(|s| s != "unknown");
                    let nat_fut = async {
                        if let Some(n) = cached_nat {
                            n
                        } else {
                            crate::wan::diagnose_nat_type().await.to_string()
                        }
                    };
                    let diag_fut = session.run_link_diagnostics(
                        false,
                        hs_ms,
                        &ack.device_name,
                        &ack.os,
                        proven_same_lan,
                        |step| emit_step(step),
                    );
                    let (mut report, local_nat) = tokio::join!(diag_fut, nat_fut);
                    enrich_diag_report(&mut report, Some(&local_nat), resolved_ticket.as_ref());
                    session.close();
                    if is_current() {
                        emit_diag_report(on_result, ctx, report);
                    }
                }
                Ok(Err(e)) => {
                    let msg = match e {
                        crate::error::OpenUUError::PairingRejected(m) => m,
                        other => format!("{other}"),
                    };
                    emit_fail(resolved_ticket.as_ref(), msg);
                }
                Err(_) => {
                    emit_fail(
                        resolved_ticket.as_ref(),
                        "握手超时：远端主机未响应身份认证".to_string(),
                    );
                }
            }
        });

        rt_ref.register_diag_abort(join.abort_handle());
        0
    }))
    .unwrap_or(-99)
}

/// Notify the runtime that the OS default network interface changed (e.g. Wi-Fi <-> 5G or VPN toggle).
/// - When the shared `iroh::Endpoint` is in use (Host running or active WAN client session), calls
///   `network_change()` (debounced across sibling bridges) to re-probe interfaces & relays without closing it.
/// - When idle, closes the cached shared `iroh::Endpoint` so the next connect binds fresh sockets.
#[no_mangle]
pub unsafe extern "C" fn openuu_notify_network_change(rt: *mut OpenUURuntime) {
    if rt.is_null() {
        return;
    }
    let rt = &*rt;
    // Flush stale mDNS LAN cache immediately so Wi-Fi -> 5G transitions never hit dead LAN IPs.
    if let Ok(disc_guard) = rt.discovery.lock() {
        if let Some(d) = disc_guard.as_ref() {
            d.clear_peers();
        }
    }
    let now = Instant::now();
    let shared = Arc::clone(&rt.shared_iroh);
    if !shared.network_change.send_if_modified(|last| {
        if last.is_some_and(|t| now.saturating_duration_since(t) < Duration::from_millis(400)) {
            return false;
        }
        *last = Some(now);
        true
    }) {
        return;
    }
    rt.tokio_rt.spawn(async move {
        refresh_or_reset_shared_iroh(&shared, Some(now)).await;
        if shared.is_in_use() {
            shared.network_change_notify.notify_waiters();
        }
    });
}

#[no_mangle]
pub unsafe extern "C" fn openuu_stop_host(rt: *mut OpenUURuntime) {
    if rt.is_null() {
        return;
    }
    let rt = &*rt;
    let was_running = rt.host_running.swap(false, Ordering::SeqCst);
    rt.signal_host_stop_and_release_lease();
    if was_running {
        let cur_id = rt.snapshot_identity();
        let coord_url = cur_id.wan_config.coord_url.trim().to_string();
        let allow_insecure = cur_id.wan_config.allow_insecure_tls;
        if !coord_url.is_empty() && normalize_device_code(&cur_id.device_code).len() == 9 {
            // Wait up to 1.2s synchronously so app-quit / system-sleep doesn't kill the
            // unregister HTTP request in flight before Coord marks the host offline.
            let unreg_fut = async move {
                let _ = tokio::time::timeout(
                    Duration::from_millis(1200),
                    coord_unregister(&coord_url, allow_insecure, &cur_id),
                )
                .await;
            };
            if tokio::runtime::Handle::try_current().is_ok() {
                rt.tokio_rt.spawn(unreg_fut);
            } else {
                rt.tokio_rt.block_on(unreg_fut);
            }
        }
    }

    if let Ok(mut guard) = rt.active_session.current.lock() {
        if let Some(session) = guard.take() {
            session.close();
        }
    }
    rt.active_session.ended_notify.notify_waiters();
    if let Ok(mut ep_guard) = rt.host_endpoint.lock() {
        if let Some(ep) = ep_guard.take() {
            ep.close(0u32.into(), b"host stopped");
        }
    }
    let shared = Arc::clone(&rt.shared_iroh);
    rt.tokio_rt.spawn(async move {
        close_shared_iroh_if_idle(&shared).await;
    });
    if let Ok(mut t_guard) = rt.host_ticket.lock() {
        t_guard.clear();
    }
    if let Ok(mut st) = rt.coord_status.lock() {
        *st = "已停止".to_string();
    }
    if let Ok(mut disc_guard) = rt.discovery.lock() {
        *disc_guard = None;
    }
}

#[no_mangle]
pub unsafe extern "C" fn openuu_video_encode_budget(
    rt: *mut OpenUURuntime,
    window_id: u32,
    max_kbps: *mut u32,
) -> i32 {
    if rt.is_null() || max_kbps.is_null() {
        return -1;
    }
    *max_kbps = 0;
    let rt_ref = &*rt;
    let Some(session) = rt_ref.active_session.current.lock().ok().and_then(|g| g.clone()) else {
        return -3;
    };
    let (defer, cap) = session.video_encode_budget(window_id);
    *max_kbps = cap;
    i32::from(defer)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_set_video_unlimited_direct(
    rt: *mut OpenUURuntime,
    enabled: bool,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    let rt_ref = &*rt;
    let Some(session) = rt_ref.active_session.current.lock().ok().and_then(|g| g.clone()) else {
        return -3;
    };
    session.set_video_unlimited_direct(enabled);
    0
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_video_frame(
    rt: *mut OpenUURuntime,
    codec: u8,
    flags: u8,
    window_id: u32,
    timestamp_us: u64,
    width: u16,
    height: u16,
    data: *const u8,
    data_len: usize,
) -> i32 {
    if rt.is_null() || data.is_null() || data_len == 0 {
        return -1;
    }
    let rt = &*rt;
    let Ok(codec) = VideoCodec::try_from(codec) else {
        return -2;
    };
    let Some(session) = rt.active_session.current.lock().ok().and_then(|g| g.clone()) else {
        return -3;
    };
    if session.switching_capture.load(Ordering::Acquire) {
        return 1;
    }
    let payload = Bytes::copy_from_slice(slice::from_raw_parts(data, data_len));
    let frame = VideoFrame {
        codec,
        flags,
        window_id,
        timestamp_us,
        width,
        height,
        payload,
    };
    session.submit_video_frame_realtime(&frame)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_set_audio_callback(
    rt: *mut OpenUURuntime,
    on_audio: Option<OpenUUAudioCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    let rt = &*rt;
    if let Ok(mut guard) = rt.audio_cb.lock() {
        *guard = on_audio.map(|cb| (cb, SendPtr::new(user_ctx)));
        0
    } else {
        -2
    }
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_audio_frame(
    rt: *mut OpenUURuntime,
    codec: u8,
    flags: u8,
    channels: u8,
    sample_rate: u32,
    timestamp_us: u64,
    data: *const u8,
    data_len: usize,
) -> i32 {
    if rt.is_null() || data.is_null() || data_len == 0 || data_len > MAX_AUDIO_FRAME_LEN {
        return -1;
    }
    let rt = &*rt;
    let Ok(codec) = AudioCodec::try_from(codec) else {
        return -2;
    };
    let Some(session) = rt.active_session.current.lock().ok().and_then(|g| g.clone()) else {
        return -3;
    };
    if session.switching_capture.load(Ordering::Acquire) {
        return 1;
    }
    let payload = Bytes::copy_from_slice(slice::from_raw_parts(data, data_len));
    let frame = AudioFrame {
        codec,
        flags,
        channels,
        sample_rate,
        timestamp_us,
        payload,
    };
    if session.try_send_audio_frame(&frame).is_err() {
        rt.tokio_rt.spawn(async move {
            let _ = session.send_audio_frame(&frame).await;
        });
    }
    0
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_audio_control(
    rt: *mut OpenUURuntime,
    enabled: bool,
    mute_host: bool,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::AudioControl(pb::AudioControlRequest {
            enabled,
            mute_host,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_stream_quality(
    rt: *mut OpenUURuntime,
    quality_mode: u32,
    max_long_edge: u32,
    max_fps: u32,
    max_bitrate_kbps: u32,
    prefer_hevc: bool,
    hevc_unsupported: bool,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::StreamQuality(pb::StreamQualityRequest {
            quality_mode,
            max_long_edge,
            max_fps,
            max_bitrate_kbps,
            prefer_hevc: prefer_hevc && !hevc_unsupported,
            hevc_unsupported,
        }),
    )
}

fn send_control_async(rt: &OpenUURuntime, payload: pb::control_envelope::Payload) -> i32 {
    let Some(session) = rt.active_session.current.lock().ok().and_then(|g| g.clone()) else {
        return -3;
    };
    if matches!(&payload, pb::control_envelope::Payload::WindowTopology(_))
        && session.switching_capture.load(Ordering::Acquire)
    {
        return 1;
    }
    let env = pb::ControlEnvelope {
        seq: rt.next_seq(),
        payload: Some(payload),
    };
    if session.queue_control(env) { 0 } else { -4 }
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_mouse_event(
    rt: *mut OpenUURuntime,
    window_id: u32,
    x: f32,
    y: f32,
    event_type: u8,
    button: u32,
    click_count: u32,
    modifiers: u32,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::MouseEvent(pb::MouseEvent {
            window_id,
            x,
            y,
            r#type: event_type as i32,
            button,
            click_count,
            modifiers,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_scroll_event(
    rt: *mut OpenUURuntime,
    window_id: u32,
    x: f32,
    y: f32,
    delta_x: f32,
    delta_y: f32,
    is_continuous: bool,
    modifiers: u32,
) -> i32 {
    openuu_send_scroll_event_phased(
        rt,
        window_id,
        x,
        y,
        delta_x,
        delta_y,
        is_continuous,
        modifiers,
        0,
        0,
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_scroll_event_phased(
    rt: *mut OpenUURuntime,
    window_id: u32,
    x: f32,
    y: f32,
    delta_x: f32,
    delta_y: f32,
    is_continuous: bool,
    modifiers: u32,
    scroll_phase: u32,
    momentum_phase: u32,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::ScrollEvent(pb::ScrollEvent {
            window_id,
            x,
            y,
            delta_x,
            delta_y,
            is_continuous,
            modifiers,
            scroll_phase,
            momentum_phase,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_key_event(
    rt: *mut OpenUURuntime,
    window_id: u32,
    key_code: u32,
    is_down: bool,
    is_repeat: bool,
    modifiers: u32,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::KeyEvent(pb::KeyEvent {
            window_id,
            key_code,
            is_down,
            is_repeat,
            modifiers,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_text_commit(
    rt: *mut OpenUURuntime,
    window_id: u32,
    utf8_text: *const c_char,
) -> i32 {
    if rt.is_null() || utf8_text.is_null() {
        return -1;
    }
    let Ok(text) = CStr::from_ptr(utf8_text).to_str() else {
        return -2;
    };
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::TextCommit(pb::TextCommitEvent {
            window_id,
            text: text.to_string(),
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_request_keyframe(rt: *mut OpenUURuntime, window_id: u32) -> i32 {
    if rt.is_null() {
        return -1;
    }
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::RequestKeyframe(pb::RequestKeyframe { window_id }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_cursor_update(
    rt: *mut OpenUURuntime,
    kind: *const c_char,
    png_data: *const u8,
    png_len: usize,
    hotspot_x: f32,
    hotspot_y: f32,
) -> i32 {
    if rt.is_null() || kind.is_null() {
        return -1;
    }
    let Ok(kind_str) = CStr::from_ptr(kind).to_str() else {
        return -2;
    };
    let png = if !png_data.is_null() && png_len > 0 {
        slice::from_raw_parts(png_data, png_len).to_vec()
    } else {
        Vec::new()
    };
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::CursorUpdate(pb::CursorUpdate {
            kind: kind_str.to_string(),
            png_data: png,
            hotspot_x,
            hotspot_y,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_window_topology_json(
    rt: *mut OpenUURuntime,
    windows_json: *const c_char,
) -> i32 {
    if rt.is_null() || windows_json.is_null() {
        return -1;
    }
    let Ok(json_str) = CStr::from_ptr(windows_json).to_str() else {
        return -2;
    };
    let Ok(items) = serde_json::from_str::<Vec<WindowSummaryJson>>(json_str) else {
        return -3;
    };
    let windows = items
        .into_iter()
        .enumerate()
        .map(|(idx, w)| pb::WindowInfo {
            window_id: w.window_id,
            bundle_id: w.bundle_id,
            parent_window_id: w.parent_window_id,
            kind: w.kind,
            rel_x: w.rel_x,
            rel_y: w.rel_y,
            width: w.width,
            height: w.height,
            scale_factor: 2.0,
            title: w.title,
            z_order: idx as u32,
            icon_png_b64: w.icon_png_b64,
        })
        .collect();
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::WindowTopology(pb::WindowTopologyUpdate { windows }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_request_app_list(rt: *mut OpenUURuntime) -> i32 {
    openuu_request_app_list_ex(rt, false)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_request_app_list_ex(
    rt: *mut OpenUURuntime,
    include_installed: bool,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::ListAppsReq(pb::ListAppsRequest { include_installed }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_mobile_viewport(
    rt: *mut OpenUURuntime,
    enabled: bool,
    canvas_width_pt: f32,
    canvas_height_pt: f32,
    device_pixel_ratio: f32,
    preferred_base_width: u32,
    device_kind: *const c_char,
    target_window_id: u32,
    font_zoom_delta: i32,
    has_default_zoom_override: bool,
    default_zoom_steps: i32,
    height_overflow_policy: u32,
    defer_restore_until_disconnect: bool,
    has_disconnect_grace_override: bool,
    disconnect_grace_secs: u32,
    force_restore_all: bool,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    let kind_str = if device_kind.is_null() {
        "phone".to_string()
    } else {
        CStr::from_ptr(device_kind)
            .to_str()
            .unwrap_or("phone")
            .to_string()
    };
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::MobileViewport(pb::MobileViewportRequest {
            enabled,
            canvas_width_pt,
            canvas_height_pt,
            device_pixel_ratio,
            preferred_base_width,
            device_kind: kind_str,
            target_window_id,
            font_zoom_delta,
            has_default_zoom_override,
            default_zoom_steps,
            height_overflow_policy,
            defer_restore_until_disconnect,
            has_disconnect_grace_override,
            disconnect_grace_secs,
            force_restore_all,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_app_action(
    rt: *mut OpenUURuntime,
    action: i32,
    bundle_id: *const c_char,
    pid: u32,
    window_id: u32,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    let bid = if bundle_id.is_null() {
        String::new()
    } else {
        CStr::from_ptr(bundle_id)
            .to_str()
            .unwrap_or_default()
            .to_string()
    };
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::AppAction(pb::AppActionRequest {
            action,
            bundle_id: bid,
            pid,
            window_id,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_resize_window(
    rt: *mut OpenUURuntime,
    window_id: u32,
    width: f32,
    height: f32,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::ResizeWindow(pb::ResizeWindowRequest {
            window_id,
            width,
            height,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_clipboard_text(
    rt: *mut OpenUURuntime,
    content_hash: *const c_char,
    utf8_text: *const c_char,
) -> i32 {
    if rt.is_null() || content_hash.is_null() || utf8_text.is_null() {
        return -1;
    }
    let Ok(hash) = CStr::from_ptr(content_hash).to_str() else {
        return -2;
    };
    let Ok(text) = CStr::from_ptr(utf8_text).to_str() else {
        return -3;
    };
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::ClipboardSync(pb::ClipboardSync {
            content_hash: hash.to_string(),
            kind: pb::clipboard_sync::Kind::Text as i32,
            text: text.to_string(),
            blob_id: String::new(),
            mime_type: "text/plain".to_string(),
            image_data: Vec::new(),
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_clipboard_image(
    rt: *mut OpenUURuntime,
    content_hash: *const c_char,
    mime_type: *const c_char,
    image_data: *const u8,
    image_len: usize,
) -> i32 {
    if rt.is_null() || content_hash.is_null() || image_data.is_null() || image_len == 0 {
        return -1;
    }
    let Ok(hash) = CStr::from_ptr(content_hash).to_str() else {
        return -2;
    };
    let mime = if mime_type.is_null() {
        "image/png".to_string()
    } else {
        CStr::from_ptr(mime_type)
            .to_str()
            .unwrap_or("image/png")
            .to_string()
    };
    let bytes = std::slice::from_raw_parts(image_data, image_len).to_vec();
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::ClipboardSync(pb::ClipboardSync {
            content_hash: hash.to_string(),
            kind: pb::clipboard_sync::Kind::Image as i32,
            text: String::new(),
            blob_id: String::new(),
            mime_type: mime,
            image_data: bytes,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_notification(
    rt: *mut OpenUURuntime,
    app_bundle_id: *const c_char,
    title: *const c_char,
    subtitle: *const c_char,
    body: *const c_char,
    timestamp_ms: u64,
) -> i32 {
    if rt.is_null() || app_bundle_id.is_null() {
        return -1;
    }
    let bundle = CStr::from_ptr(app_bundle_id)
        .to_str()
        .unwrap_or_default()
        .to_string();
    let title_str = if title.is_null() {
        String::new()
    } else {
        CStr::from_ptr(title).to_str().unwrap_or_default().to_string()
    };
    let subtitle_str = if subtitle.is_null() {
        String::new()
    } else {
        CStr::from_ptr(subtitle)
            .to_str()
            .unwrap_or_default()
            .to_string()
    };
    let body_str = if body.is_null() {
        String::new()
    } else {
        CStr::from_ptr(body).to_str().unwrap_or_default().to_string()
    };
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::Notification(pb::NotificationEvent {
            app_bundle_id: bundle,
            title: title_str,
            subtitle: subtitle_str,
            body: body_str,
            timestamp_ms,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_badge_update(
    rt: *mut OpenUURuntime,
    app_bundle_id: *const c_char,
    badge_text: *const c_char,
) -> i32 {
    if rt.is_null() || app_bundle_id.is_null() {
        return -1;
    }
    let bundle = CStr::from_ptr(app_bundle_id)
        .to_str()
        .unwrap_or_default()
        .to_string();
    let badge = if badge_text.is_null() {
        String::new()
    } else {
        CStr::from_ptr(badge_text)
            .to_str()
            .unwrap_or_default()
            .to_string()
    };
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::BadgeUpdate(pb::BadgeUpdate {
            app_bundle_id: bundle,
            badge_text: badge,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_dingpin_ext(
    rt: *mut OpenUURuntime,
    kind: *const c_char,
    payload_json: *const c_char,
) -> i32 {
    if rt.is_null() || kind.is_null() {
        return -1;
    }
    let kind_str = CStr::from_ptr(kind)
        .to_str()
        .unwrap_or_default()
        .to_string();
    let payload_str = if payload_json.is_null() {
        "{}".to_string()
    } else {
        CStr::from_ptr(payload_json)
            .to_str()
            .unwrap_or("{}")
            .to_string()
    };
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::DingpinExt(pb::DingPinExtension {
            kind: kind_str,
            payload_json: payload_str,
        }),
    )
}

#[derive(Deserialize)]
struct FsRequestInputJson {
    #[serde(default)]
    request_id: String,
    op: String,
    #[serde(default)]
    path: String,
    #[serde(default)]
    dest_path: String,
    #[serde(default)]
    offset: u64,
    #[serde(default)]
    length: u32,
    #[serde(default)]
    data_b64: String,
    #[serde(default)]
    truncate: bool,
}

#[derive(Deserialize)]
struct TermCommandInputJson {
    cmd: String,
    #[serde(default)]
    session_id: String,
    #[serde(default)]
    cwd: String,
    #[serde(default)]
    cols: u32,
    #[serde(default)]
    rows: u32,
    #[serde(default)]
    shell: String,
    #[serde(default)]
    data_b64: String,
    #[serde(default)]
    add_bytes: u32,
}

/// Host-only policy gate for Remote File Manager and Remote Terminal (PTY / ConPTY).
/// Disabling `allow_terminal` immediately terminates any active PTY sessions.
#[no_mangle]
pub unsafe extern "C" fn openuu_set_remote_tools_policy(
    rt: *mut OpenUURuntime,
    allow_files: bool,
    allow_terminal: bool,
    restricted_root: *const c_char,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    let rt_ref = &*rt;
    let root_opt = if restricted_root.is_null() {
        None
    } else {
        CStr::from_ptr(restricted_root)
            .to_str()
            .ok()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(PathBuf::from)
    };
    if let Ok(mut guard) = rt_ref.active_session.remote_tools_policy.write() {
        guard.host_enabled = true;
        guard.allow_files = allow_files;
        guard.allow_terminal = allow_terminal;
        guard.restricted_root = root_opt;
    }
    if !allow_terminal {
        if let Ok(guard) = rt_ref.active_session.active_pty_mgr.lock() {
            if let Some(mgr) = guard.as_ref() {
                mgr.close_all();
            }
        }
    }
    0
}

/// Client -> Host: send a Remote File Manager request encoded as JSON (converted to protobuf `FsRequest`).
#[no_mangle]
pub unsafe extern "C" fn openuu_send_fs_request_json(
    rt: *mut OpenUURuntime,
    req_json: *const c_char,
) -> i32 {
    if rt.is_null() || req_json.is_null() {
        return -1;
    }
    let Ok(raw) = CStr::from_ptr(req_json).to_str() else {
        return -2;
    };
    let Ok(parsed) = serde_json::from_str::<FsRequestInputJson>(raw) else {
        return -3;
    };
    let op = match parsed.op.as_str() {
        "list_dir" => pb::fs_request::Op::ListDir,
        "stat" => pb::fs_request::Op::Stat,
        "mkdir" => pb::fs_request::Op::Mkdir,
        "delete" => pb::fs_request::Op::Delete,
        "rename" => pb::fs_request::Op::Rename,
        "read_chunk" => pb::fs_request::Op::ReadChunk,
        "write_chunk" => pb::fs_request::Op::WriteChunk,
        _ => return -4,
    };
    let data = if parsed.data_b64.is_empty() {
        Vec::new()
    } else {
        match base64::engine::general_purpose::STANDARD.decode(&parsed.data_b64) {
            Ok(bytes) => bytes,
            Err(_) => return -5,
        }
    };
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::FsReq(pb::FsRequest {
            request_id: parsed.request_id,
            op: op as i32,
            path: parsed.path,
            dest_path: parsed.dest_path,
            offset: parsed.offset,
            length: parsed.length,
            data,
            truncate: parsed.truncate,
        }),
    )
}

/// Client -> Host: send a Remote Terminal command encoded as JSON (`open`, `data`, `resize`, `close`, `credit`).
#[no_mangle]
pub unsafe extern "C" fn openuu_send_term_command_json(
    rt: *mut OpenUURuntime,
    cmd_json: *const c_char,
) -> i32 {
    if rt.is_null() || cmd_json.is_null() {
        return -1;
    }
    let Ok(raw) = CStr::from_ptr(cmd_json).to_str() else {
        return -2;
    };
    let Ok(parsed) = serde_json::from_str::<TermCommandInputJson>(raw) else {
        return -3;
    };
    let payload = match parsed.cmd.as_str() {
        "open" => pb::control_envelope::Payload::TermOpen(pb::TermOpen {
            session_id: parsed.session_id,
            cwd: parsed.cwd,
            cols: if parsed.cols == 0 { 80 } else { parsed.cols },
            rows: if parsed.rows == 0 { 24 } else { parsed.rows },
            shell: parsed.shell,
        }),
        "data" => {
            let data = if parsed.data_b64.is_empty() {
                Vec::new()
            } else {
                match base64::engine::general_purpose::STANDARD.decode(&parsed.data_b64) {
                    Ok(bytes) => bytes,
                    Err(_) => return -5,
                }
            };
            pb::control_envelope::Payload::TermData(pb::TermData {
                session_id: parsed.session_id,
                data,
            })
        }
        "resize" => pb::control_envelope::Payload::TermResize(pb::TermResize {
            session_id: parsed.session_id,
            cols: parsed.cols,
            rows: parsed.rows,
        }),
        "close" => pb::control_envelope::Payload::TermClose(pb::TermClose {
            session_id: parsed.session_id,
        }),
        "credit" => pb::control_envelope::Payload::TermCredit(pb::TermFlowCredit {
            session_id: parsed.session_id,
            add_bytes: parsed.add_bytes,
        }),
        _ => return -4,
    };
    send_control_async(&*rt, payload)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_file_blob(
    rt: *mut OpenUURuntime,
    window_id: u32,
    x: f32,
    y: f32,
    blob_id: *const c_char,
    filename: *const c_char,
    local_path: *const c_char,
) -> i32 {
    if rt.is_null() || blob_id.is_null() || filename.is_null() || local_path.is_null() {
        return -1;
    }
    let Ok(blob_str) = CStr::from_ptr(blob_id).to_str() else {
        return -2;
    };
    let Ok(name_str) = CStr::from_ptr(filename).to_str() else {
        return -3;
    };
    let Ok(path_str) = CStr::from_ptr(local_path).to_str() else {
        return -4;
    };
    let rt_ref = &*rt;
    let session = match rt_ref.active_session.current.lock().ok().and_then(|g| g.clone()) {
        Some(s) => s,
        None => return -5,
    };
    let blob = blob_str.to_string();
    let name = name_str.to_string();
    let path = std::path::PathBuf::from(path_str);
    rt_ref.tokio_rt.spawn(async move {
        if let Err(e) = session
            .send_file_blob(window_id, x, y, blob, name, path)
            .await
        {
            tracing::warn!("send_file_blob failed: {e}");
        }
    });
    0
}

#[no_mangle]
pub unsafe extern "C" fn openuu_cancel_file_blob(blob_id: *const c_char) -> i32 {
    if blob_id.is_null() {
        return -1;
    }
    let Ok(blob_str) = CStr::from_ptr(blob_id).to_str() else {
        return -2;
    };
    crate::transport::cancel_incoming_blob(blob_str);
    0
}

#[no_mangle]
pub unsafe extern "C" fn openuu_send_app_list_json(
    rt: *mut OpenUURuntime,
    apps_json: *const c_char,
) -> i32 {
    if rt.is_null() || apps_json.is_null() {
        return -1;
    }
    let Ok(json_str) = CStr::from_ptr(apps_json).to_str() else {
        return -2;
    };
    let Ok(items) = serde_json::from_str::<Vec<AppSummaryJson>>(json_str) else {
        return -3;
    };
    let apps = items
        .into_iter()
        .map(|a| pb::AppInfo {
            bundle_id: a.bundle_id,
            name: a.name,
            pid: a.pid,
            window_count: a.window_count,
            icon_png_b64: a.icon_png_b64,
            is_installed_only: a.is_installed_only,
            mru_rank: a.mru_rank,
            windows: a
                .windows
                .into_iter()
                .map(|w| pb::AppWindowBrief {
                    window_id: w.window_id,
                    title: w.title,
                    is_minimized: w.is_minimized,
                    is_fullscreen: w.is_fullscreen,
                    location_hint: w.location_hint,
                })
                .collect(),
            english_name: a.english_name,
            cannot_quit: a.cannot_quit,
            zoom_steps: a.zoom_steps,
            is_zoomable: a.is_zoomable,
        })
        .collect();
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::ListAppsResp(pb::ListAppsResponse { apps }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_start_remote_session(
    rt: *mut OpenUURuntime,
    bundle_id: *const c_char,
    window_id: u32,
) -> i32 {
    if rt.is_null() || bundle_id.is_null() {
        return -1;
    }
    let Ok(bid) = CStr::from_ptr(bundle_id).to_str() else {
        return -2;
    };
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::StartSession(pb::StartSessionRequest {
            bundle_id: bid.to_string(),
            window_id,
            max_fps: 60,
            codec: 2,
        }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_stop_remote_session(
    rt: *mut OpenUURuntime,
    window_id: u32,
) -> i32 {
    if rt.is_null() {
        return -1;
    }
    send_control_async(
        &*rt,
        pb::control_envelope::Payload::StopSession(pb::StopSessionRequest { window_id }),
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_check_app_update_json(request: *const c_char) -> *mut c_char {
    let check = || -> Option<CString> {
        if request.is_null() {
            return None;
        }
        let request = serde_json::from_slice(CStr::from_ptr(request).to_bytes()).ok()?;
        let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().ok()?;
        let result = runtime.block_on(crate::app_update::check(&request));
        runtime.shutdown_background();
        CString::new(serde_json::to_vec(&result).ok()?).ok()
    };
    std::panic::catch_unwind(check).ok().flatten()
        .map(CString::into_raw).unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn openuu_get_core_version() -> *mut c_char {
    CString::new(crate::updater::CORE_VERSION)
        .map(|s| s.into_raw())
        .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn openuu_check_update(
    rt: *mut OpenUURuntime,
    current_version: *const c_char,
    platform: *const c_char,
    arch: *const c_char,
    on_result: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    openuu_check_update_channel(
        rt,
        current_version,
        platform,
        arch,
        std::ptr::null(),
        on_result,
        user_ctx,
    )
}

#[no_mangle]
pub unsafe extern "C" fn openuu_check_update_channel(
    rt: *mut OpenUURuntime,
    current_version: *const c_char,
    platform: *const c_char,
    arch: *const c_char,
    channel: *const c_char,
    on_result: Option<OpenUUStatusCallback>,
    user_ctx: *mut c_void,
) -> i32 {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        if rt.is_null() {
            return -1;
        }
        let rt_ref = &*rt;
        let cur_ver = if current_version.is_null() {
            String::new()
        } else {
            CStr::from_ptr(current_version)
                .to_string_lossy()
                .into_owned()
        };
        let plat = if platform.is_null() {
            std::env::consts::OS.to_string()
        } else {
            CStr::from_ptr(platform).to_string_lossy().into_owned()
        };
        let arch_str = if arch.is_null() {
            std::env::consts::ARCH.to_string()
        } else {
            CStr::from_ptr(arch).to_string_lossy().into_owned()
        };
        let chan = if channel.is_null() {
            crate::updater::UpdateChannel::Stable
        } else {
            crate::updater::UpdateChannel::from_str_lossy(&CStr::from_ptr(channel).to_string_lossy())
        };
        let id = rt_ref.snapshot_identity();
        let coord_url = id.wan_config.coord_url.clone();
        let allow_insecure = id.wan_config.allow_insecure_tls;
        let ctx = SendPtr::new(user_ctx);

        rt_ref.tokio_rt.spawn(async move {
            let res = crate::updater::check_latest_release_for_channel(
                &coord_url,
                allow_insecure,
                &cur_ver,
                &plat,
                &arch_str,
                chan,
            )
            .await;
            if let Ok(json) = serde_json::to_string(&res) {
                emit_status(on_result, ctx, &json);
            }
        });
        0
    }))
    .unwrap_or(-99)
}

#[no_mangle]
pub unsafe extern "C" fn openuu_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}

#[no_mangle]
pub unsafe extern "C" fn openuu_adb_pair_json(
    host: *const c_char,
    pairing_port: u16,
    pairing_code: *const c_char,
) -> *mut c_char {
    #[cfg(not(feature = "adb"))]
    {
        let _ = (host, pairing_port, pairing_code);
        return CString::new(r#"{"ok":false,"guid":"","error":"adb disabled in native build"}"#)
            .map(|s| s.into_raw())
            .unwrap_or(std::ptr::null_mut());
    }
    #[cfg(feature = "adb")]
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let host_str = if host.is_null() {
            "127.0.0.1".to_string()
        } else {
            CStr::from_ptr(host).to_string_lossy().into_owned()
        };
        let code_str = if pairing_code.is_null() {
            String::new()
        } else {
            CStr::from_ptr(pairing_code).to_string_lossy().into_owned()
        };
        let res = match tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
        {
            Ok(rt) => rt.block_on(crate::local_adb::pair_wireless_adb(
                &host_str,
                pairing_port,
                &code_str,
            )),
            Err(e) => crate::local_adb::AdbPairResultJson {
                ok: false,
                guid: String::new(),
                error: format!("tokio runtime init failed: {e}"),
            },
        };
        let json = serde_json::to_string(&res).unwrap_or_else(|_| {
            r#"{"ok":false,"guid":"","error":"json serialize failed"}"#.to_string()
        });
        CString::new(json)
            .map(|s| s.into_raw())
            .unwrap_or(std::ptr::null_mut())
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn openuu_adb_exec_shell_json(
    host: *const c_char,
    connect_port: u16,
    shell_cmd: *const c_char,
) -> *mut c_char {
    #[cfg(not(feature = "adb"))]
    {
        let _ = (host, connect_port, shell_cmd);
        return CString::new(r#"{"ok":false,"output":"","error":"adb disabled in native build"}"#)
            .map(|s| s.into_raw())
            .unwrap_or(std::ptr::null_mut());
    }
    #[cfg(feature = "adb")]
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let host_str = if host.is_null() {
            "127.0.0.1".to_string()
        } else {
            CStr::from_ptr(host).to_string_lossy().into_owned()
        };
        let cmd_str = if shell_cmd.is_null() {
            String::new()
        } else {
            CStr::from_ptr(shell_cmd).to_string_lossy().into_owned()
        };
        let res = match tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
        {
            Ok(rt) => rt.block_on(crate::local_adb::exec_wireless_adb_shell(
                &host_str,
                connect_port,
                &cmd_str,
            )),
            Err(e) => crate::local_adb::AdbShellResultJson {
                ok: false,
                output: String::new(),
                error: format!("tokio runtime init failed: {e}"),
            },
        };
        let json = serde_json::to_string(&res).unwrap_or_else(|_| {
            r#"{"ok":false,"output":"","error":"json serialize failed"}"#.to_string()
        });
        CString::new(json)
            .map(|s| s.into_raw())
            .unwrap_or(std::ptr::null_mut())
    }))
    .unwrap_or(std::ptr::null_mut())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc as std_mpsc;
    use std::time::Duration;

    static FFI_ENV_LOCK: Mutex<()> = Mutex::new(());

    extern "C" fn test_ctrl_cb(ctx: *mut c_void, json_ptr: *const c_char) {
        unsafe {
            let tx = &*(ctx as *const std_mpsc::Sender<String>);
            let s = CStr::from_ptr(json_ptr).to_string_lossy().into_owned();
            let _ = tx.send(s);
        }
    }

    extern "C" fn test_audio_cb(
        ctx: *mut c_void,
        codec: u8,
        _flags: u8,
        channels: u8,
        sample_rate: u32,
        timestamp_us: u64,
        data: *const u8,
        data_len: usize,
    ) {
        unsafe {
            let tx = &*(ctx as *const std_mpsc::Sender<(u8, u8, u32, u64, Vec<u8>)>);
            let bytes = slice::from_raw_parts(data, data_len).to_vec();
            let _ = tx.send((codec, channels, sample_rate, timestamp_us, bytes));
        }
    }

    // Heap-backed callback contexts intentionally outlive individual FFI test frames so
    // async teardown tasks can never dereference a popped or unwound stack pointer.
    fn leak_ctrl_channel() -> (*mut c_void, std_mpsc::Receiver<String>) {
        let (tx, rx) = std_mpsc::channel::<String>();
        (Box::into_raw(Box::new(tx)) as *mut c_void, rx)
    }

    fn leak_audio_channel() -> (*mut c_void, std_mpsc::Receiver<(u8, u8, u32, u64, Vec<u8>)>) {
        let (tx, rx) = std_mpsc::channel::<(u8, u8, u32, u64, Vec<u8>)>();
        (Box::into_raw(Box::new(tx)) as *mut c_void, rx)
    }

    fn wait_until_send_ok(mut op: impl FnMut() -> i32, timeout: Duration) -> i32 {
        let deadline = std::time::Instant::now() + timeout;
        loop {
            let rc = op();
            if rc == 0 || std::time::Instant::now() >= deadline {
                return rc;
            }
            std::thread::sleep(Duration::from_millis(40));
        }
    }

    #[test]
    fn explicit_dingpin_address_book_drops_tailnet_routes() {
        let dir = tempfile::tempdir().unwrap();
        let identity =
            DeviceIdentity::load_or_create(Some(dir.path()), Some("Test".into())).unwrap();
        let lan: SocketAddr = "192.168.1.4:39481".parse().unwrap();
        let tailscale_v4: SocketAddr = "100.101.204.103:39481".parse().unwrap();
        let tailscale_v6: SocketAddr = "[fd7a:115c:a1e0::4]:39481".parse().unwrap();
        let relay = parse_custom_relay_urls("https://relay.example.org").remove(0);
        let addr = EndpointAddr::from_parts(
            identity.iroh_secret.public(),
            [
                TransportAddr::Ip(lan),
                TransportAddr::Ip(tailscale_v4),
                TransportAddr::Ip(tailscale_v6),
                TransportAddr::Relay(relay.clone()),
            ],
        );
        let filtered = ConnectionMode::Dingpin.filter_endpoint(addr);
        assert_eq!(filtered.ip_addrs().copied().collect::<Vec<_>>(), vec![lan]);
        assert_eq!(filtered.relay_urls().collect::<Vec<_>>(), vec![&relay]);
    }

    #[test]
    fn explicit_tailscale_never_resolves_a_device_code() {
        let dir = tempfile::tempdir().unwrap();
        let path = CString::new(dir.path().to_str().unwrap()).unwrap();
        let name = c"Client";
        let options = c"{\"mode\":\"tailscale\"}";
        let (ctx, status) = leak_ctrl_channel();
        unsafe {
            let client = openuu_runtime_create_with_dir(name.as_ptr(), path.as_ptr());
            assert!(!client.is_null());
            assert_eq!(
                openuu_connect_in_mode(
                    client,
                    c"866323259".as_ptr(),
                    39481,
                    c"".as_ptr(),
                    options.as_ptr(),
                    None,
                    None,
                    Some(test_ctrl_cb),
                    ctx
                ),
                0
            );
            let message = status.recv_timeout(Duration::from_secs(2)).unwrap();
            assert!(
                message.starts_with("connect failed:")
                    && message.contains("invalid tailscale address"),
                "{message}"
            );
            assert_eq!(
                openuu_diagnose_target_in_mode(
                    client,
                    c"866323259".as_ptr(),
                    39481,
                    c"".as_ptr(),
                    options.as_ptr(),
                    None,
                    Some(test_ctrl_cb),
                    ctx
                ),
                0
            );
            let diagnostic: serde_json::Value =
                serde_json::from_str(&status.recv_timeout(Duration::from_secs(2)).unwrap())
                    .unwrap();
            assert_eq!(diagnostic["link_mode"], "tailscale");
            assert!(diagnostic["error"]
                .as_str()
                .unwrap()
                .contains("invalid tailscale address"));
            openuu_runtime_destroy(client);
        }
    }

    #[test]
    fn tailscale_only_host_refuses_ordinary_lan() {
        let dir = tempfile::tempdir().unwrap();
        let path = CString::new(dir.path().to_str().unwrap()).unwrap();
        let mut pin = [0 as c_char; 16];
        unsafe {
            let host = openuu_runtime_create_with_dir(c"Host".as_ptr(), path.as_ptr());
            assert!(!host.is_null());
            let disabled_port = openuu_start_host_with_modes(
                host,
                0,
                false,
                false,
                pin.as_mut_ptr(),
                pin.len(),
                None,
                None,
                None,
                std::ptr::null_mut(),
            );
            assert_eq!(disabled_port, 0);
            let port = openuu_start_host_with_modes(
                host,
                0,
                false,
                true,
                pin.as_mut_ptr(),
                pin.len(),
                None,
                None,
                None,
                std::ptr::null_mut(),
            );
            assert_ne!(port, 0);
            let runtime = &*host;
            assert!(runtime.discovery.lock().unwrap().is_none());
            assert!(runtime.host_iroh_lease.lock().unwrap().is_none());
            let addr = SocketAddr::from(([127, 0, 0, 1], port));
            let result = runtime.tokio_rt.block_on(async {
                tokio::time::timeout(Duration::from_secs(2), dial_host_pinned(addr, None)).await
            });
            assert!(
                matches!(result, Ok(Err(_))),
                "The LAN handshake should be refused"
            );
            openuu_stop_host(host);
            openuu_runtime_destroy(host);
        }
    }

    #[test]
    fn explicit_dingpin_connects_over_lan_and_records_the_connected_device() {
        let host_dir = tempfile::tempdir().unwrap();
        let client_dir = tempfile::tempdir().unwrap();
        let host_path = CString::new(host_dir.path().to_str().unwrap()).unwrap();
        let client_path = CString::new(client_dir.path().to_str().unwrap()).unwrap();
        let (ctx, status) = leak_ctrl_channel();
        let mut pin = [0 as c_char; 16];
        unsafe {
            let host = openuu_runtime_create_with_dir(c"Host".as_ptr(), host_path.as_ptr());
            let client = openuu_runtime_create_with_dir(c"Client".as_ptr(), client_path.as_ptr());
            assert!(!host.is_null() && !client.is_null());
            let port = openuu_start_host(
                host,
                0,
                pin.as_mut_ptr(),
                pin.len(),
                None,
                None,
                None,
                std::ptr::null_mut(),
            );
            assert_ne!(port, 0);
            let host_identity = (&*host).snapshot_identity();
            let options = CString::new(
                serde_json::json!({
                    "mode": "dingpin",
                    "peer_hint": host_identity.device_id,
                    "cert_fingerprint": host_identity.cert_fingerprint,
                })
                .to_string(),
            )
            .unwrap();
            assert_eq!(
                openuu_connect_in_mode(
                    client,
                    c"127.0.0.1".as_ptr(),
                    port,
                    pin.as_ptr(),
                    options.as_ptr(),
                    None,
                    None,
                    Some(test_ctrl_cb),
                    ctx
                ),
                0
            );
            loop {
                let message = status.recv_timeout(Duration::from_secs(3)).unwrap();
                if message.starts_with("connected to host:") {
                    break;
                }
                assert!(!message.starts_with("connect failed:"), "{message}");
            }
            let json = openuu_get_identity_json(client);
            let snapshot: serde_json::Value =
                serde_json::from_slice(CStr::from_ptr(json).to_bytes()).unwrap();
            openuu_free_string(json);
            assert_eq!(snapshot["last_connected_peer"], host_identity.device_id);
            openuu_disconnect(client);
            openuu_stop_host(host);
            openuu_runtime_destroy(client);
            openuu_runtime_destroy(host);
        }
    }

    #[test]
    fn ffi_app_dirs_and_runtime_create_with_dir() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        struct ResetGuard;
        impl Drop for ResetGuard {
            fn drop(&mut self) {
                crate::identity::set_global_app_dirs(None, None);
            }
        }
        let _reset = ResetGuard;

        let unique = uuid::Uuid::new_v4().to_string();
        let base_tmp = std::env::temp_dir().join(format!("openuu-appdirs-test-{unique}"));
        let global_cfg_dir = base_tmp.join("global-cfg");
        let global_cache_dir = base_tmp.join("global-cache");
        let explicit_cfg_dir = base_tmp.join("explicit-cfg");

        unsafe {
            let cfg_c = CString::new(global_cfg_dir.to_string_lossy().as_ref()).unwrap();
            let cache_c = CString::new(global_cache_dir.to_string_lossy().as_ref()).unwrap();
            assert_eq!(openuu_set_app_dirs(cfg_c.as_ptr(), cache_c.as_ptr()), 0);

            // Global overrides take precedence over env/default dirs
            assert_eq!(DeviceIdentity::default_config_dir(), global_cfg_dir);
            assert_eq!(crate::identity::default_cache_dir(), global_cache_dir);

            let name_global = CString::new("Mobile-Global-Test").unwrap();
            let rt_global = openuu_runtime_create(name_global.as_ptr());
            assert!(!rt_global.is_null());
            assert!(
                global_cfg_dir.join("identity.json").exists(),
                "identity.json must be created inside global config_dir"
            );

            let json_ptr1 = openuu_get_identity_json(rt_global);
            assert!(!json_ptr1.is_null());
            let json_str1 = CStr::from_ptr(json_ptr1).to_str().unwrap().to_string();
            openuu_free_string(json_ptr1);
            let parsed1: serde_json::Value = serde_json::from_str(&json_str1).unwrap();
            assert_eq!(parsed1["device_name"], "Mobile-Global-Test");
            assert_eq!(parsed1["device_code"].as_str().unwrap().len(), 9);
            assert!(!parsed1["device_id"].as_str().unwrap().is_empty());
            assert!(!parsed1["endpoint_id"].as_str().unwrap().is_empty());

            // Explicit config_dir via openuu_runtime_create_with_dir
            let name_explicit = CString::new("Mobile-Explicit-Dir").unwrap();
            let exp_dir_c = CString::new(explicit_cfg_dir.to_string_lossy().as_ref()).unwrap();
            let rt_explicit =
                openuu_runtime_create_with_dir(name_explicit.as_ptr(), exp_dir_c.as_ptr());
            assert!(!rt_explicit.is_null());
            assert!(
                explicit_cfg_dir.join("identity.json").exists(),
                "identity.json must be created inside explicit config_dir"
            );

            let json_ptr2 = openuu_get_identity_json(rt_explicit);
            assert!(!json_ptr2.is_null());
            let json_str2 = CStr::from_ptr(json_ptr2).to_str().unwrap().to_string();
            openuu_free_string(json_ptr2);
            let parsed2: serde_json::Value = serde_json::from_str(&json_str2).unwrap();
            assert_eq!(parsed2["device_name"], "Mobile-Explicit-Dir");
            assert_eq!(parsed2["device_code"].as_str().unwrap().len(), 9);
            assert_ne!(parsed1["device_id"], parsed2["device_id"]);

            openuu_runtime_destroy(rt_explicit);
            openuu_runtime_destroy(rt_global);

            // Clearing overrides restores temp_dir fallback
            assert_eq!(openuu_set_app_dirs(std::ptr::null(), std::ptr::null()), 0);
            assert_eq!(crate::identity::default_cache_dir(), std::env::temp_dir());
        }

        let _ = std::fs::remove_dir_all(&base_tmp);
    }

    #[test]
    fn ffi_mouse_event_loopback() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let suffix = uuid::Uuid::new_v4().to_string();
        let tmp_cfg = std::env::temp_dir().join(format!("openuu-ffi-test-cfg-{suffix}"));
        unsafe {
            let cfg_c = CString::new(tmp_cfg.to_string_lossy().as_ref()).unwrap();
            let host_name = CString::new("FFI-Host").unwrap();
            let client_name = CString::new("FFI-Client").unwrap();
            let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), cfg_c.as_ptr());
            let client_rt = openuu_runtime_create_with_dir(client_name.as_ptr(), cfg_c.as_ptr());
            assert!(!host_rt.is_null() && !client_rt.is_null());

            let (tx_ptr, rx) = leak_ctrl_channel();

            let mut pin_buf = [0 as c_char; 16];
            let port = openuu_start_host(
                host_rt,
                0,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                Some(test_ctrl_cb),
                None,
                None,
                tx_ptr,
            );
            assert!(port > 0);
            let pin = CStr::from_ptr(pin_buf.as_ptr())
                .to_str()
                .unwrap()
                .to_string();

            let ip = CString::new("127.0.0.1").unwrap();
            let pin_c = CString::new(pin).unwrap();
            let rc = openuu_connect_client(
                client_rt,
                ip.as_ptr(),
                port,
                pin_c.as_ptr(),
                None,
                None,
                None,
                std::ptr::null_mut(),
            );
            assert_eq!(rc, 0);

            let send_rc = wait_until_send_ok(
                || openuu_send_mouse_event(client_rt, 777, 123.5, 456.25, 1, 0, 1, 0),
                Duration::from_secs(5),
            );
            assert_eq!(send_rc, 0);

            // Drain initial `link_quality` event and find `mouse` event
            let mut found_mouse = false;
            for _ in 0..4 {
                if let Ok(received) = rx.recv_timeout(Duration::from_secs(2)) {
                    if received.contains("\"type\":\"mouse\"") {
                        assert!(received.contains("\"window_id\":777"), "got: {received}");
                        assert!(received.contains("\"event_type\":1"), "got: {received}");
                        found_mouse = true;
                        break;
                    }
                }
            }
            assert!(found_mouse, "host should receive mouse JSON");

            let (aud_tx_ptr, aud_rx) = leak_audio_channel();
            assert_eq!(
                openuu_set_audio_callback(client_rt, Some(test_audio_cb), aud_tx_ptr),
                0
            );
            assert_eq!(openuu_send_audio_control(client_rt, true, true), 0);

            let mut found_audio_ctrl = false;
            for _ in 0..4 {
                if let Ok(received) = rx.recv_timeout(Duration::from_secs(2)) {
                    if received.contains("\"type\":\"audio_control\"") {
                        assert!(received.contains("\"audio_enabled\":true"), "got: {received}");
                        assert!(received.contains("\"mute_host\":true"), "got: {received}");
                        found_audio_ctrl = true;
                        break;
                    }
                }
            }
            assert!(found_audio_ctrl, "host should receive audio_control JSON");

            let sample_aac = [0x21u8, 0x10, 0x04, 0x60, 0xAA, 0x55];
            assert_eq!(
                openuu_send_audio_frame(
                    host_rt,
                    3,
                    0,
                    2,
                    48_000,
                    321_000,
                    sample_aac.as_ptr(),
                    sample_aac.len(),
                ),
                0
            );
            let (got_codec, got_ch, got_sr, got_ts, got_bytes) =
                aud_rx.recv_timeout(Duration::from_secs(2)).expect("client should receive audio frame");
            assert_eq!(got_codec, 3);
            assert_eq!(got_ch, 2);
            assert_eq!(got_sr, 48_000);
            assert_eq!(got_ts, 321_000);
            assert_eq!(got_bytes, sample_aac);

            openuu_disconnect(client_rt);
            openuu_stop_host(host_rt);
            openuu_runtime_destroy(client_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_cfg);
        }
    }

    #[test]
    fn ffi_concurrent_multi_host_control() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let suffix = uuid::Uuid::new_v4().to_string();
        let tmp_a = std::env::temp_dir().join(format!("openuu-multi-host-a-{suffix}"));
        let tmp_b = std::env::temp_dir().join(format!("openuu-multi-host-b-{suffix}"));
        let tmp_c = std::env::temp_dir().join(format!("openuu-multi-client-{suffix}"));
        unsafe {
            let dir_a = CString::new(tmp_a.to_string_lossy().as_ref()).unwrap();
            let dir_b = CString::new(tmp_b.to_string_lossy().as_ref()).unwrap();
            let dir_c = CString::new(tmp_c.to_string_lossy().as_ref()).unwrap();
            let name_a = CString::new("Home-Mac").unwrap();
            let host_a = openuu_runtime_create_with_dir(name_a.as_ptr(), dir_a.as_ptr());

            let name_b = CString::new("Office-Mac").unwrap();
            let host_b = openuu_runtime_create_with_dir(name_b.as_ptr(), dir_b.as_ptr());

            let cname = CString::new("Controller-Mac").unwrap();
            let sess_a = openuu_runtime_create_with_dir(cname.as_ptr(), dir_c.as_ptr());
            let sess_b = openuu_runtime_create_with_dir(cname.as_ptr(), dir_c.as_ptr());

            let (tx_a_ptr, rx_a) = leak_ctrl_channel();
            let (tx_b_ptr, rx_b) = leak_ctrl_channel();

            let mut pin_a_buf = [0 as c_char; 16];
            let port_a = openuu_start_host(
                host_a,
                0,
                pin_a_buf.as_mut_ptr(),
                pin_a_buf.len(),
                Some(test_ctrl_cb),
                None,
                None,
                tx_a_ptr,
            );
            let pin_a = CStr::from_ptr(pin_a_buf.as_ptr()).to_str().unwrap().to_string();

            let mut pin_b_buf = [0 as c_char; 16];
            let port_b = openuu_start_host(
                host_b,
                0,
                pin_b_buf.as_mut_ptr(),
                pin_b_buf.len(),
                Some(test_ctrl_cb),
                None,
                None,
                tx_b_ptr,
            );
            let pin_b = CStr::from_ptr(pin_b_buf.as_ptr()).to_str().unwrap().to_string();

            // Simultaneously connect to BOTH Host A and Host B!
            let target_a = CString::new(format!("127.0.0.1:{port_a}")).unwrap();
            let target_b = CString::new(format!("127.0.0.1:{port_b}")).unwrap();
            let pin_a_c = CString::new(pin_a).unwrap();
            let pin_b_c = CString::new(pin_b).unwrap();

            assert_eq!(
                openuu_connect_smart(sess_a, target_a.as_ptr(), port_a, pin_a_c.as_ptr(), None, None, None, std::ptr::null_mut()),
                0
            );
            assert_eq!(
                openuu_connect_smart(sess_b, target_b.as_ptr(), port_b, pin_b_c.as_ptr(), None, None, None, std::ptr::null_mut()),
                0
            );

            // Send text input simultaneously to SAME window_id (101) on Host A vs Host B — zero crosstalk!
            let txt_a = CString::new("发给家里电脑").unwrap();
            let txt_b = CString::new("发给公司电脑").unwrap();
            assert_eq!(
                wait_until_send_ok(|| openuu_send_text_commit(sess_a, 101, txt_a.as_ptr()), Duration::from_secs(5)),
                0
            );
            assert_eq!(
                wait_until_send_ok(|| openuu_send_text_commit(sess_b, 101, txt_b.as_ptr()), Duration::from_secs(5)),
                0
            );

            let mut got_a = false;
            for _ in 0..4 {
                if let Ok(ev) = rx_a.recv_timeout(Duration::from_secs(2)) {
                    if ev.contains("发给家里电脑") {
                        got_a = true;
                        break;
                    }
                }
            }
            let mut got_b = false;
            for _ in 0..4 {
                if let Ok(ev) = rx_b.recv_timeout(Duration::from_secs(2)) {
                    if ev.contains("发给公司电脑") {
                        got_b = true;
                        break;
                    }
                }
            }
            assert!(got_a && got_b, "both hosts must receive their own independent events simultaneously");

            openuu_disconnect(sess_a);
            openuu_disconnect(sess_b);
            openuu_stop_host(host_a);
            openuu_stop_host(host_b);
            openuu_runtime_destroy(sess_a);
            openuu_runtime_destroy(sess_b);
            openuu_runtime_destroy(host_a);
            openuu_runtime_destroy(host_b);
            let _ = std::fs::remove_dir_all(&tmp_a);
            let _ = std::fs::remove_dir_all(&tmp_b);
            let _ = std::fs::remove_dir_all(&tmp_c);
        }
    }

    #[test]
    fn ffi_same_subnet_lan_fast_path_without_mdns() {
        let my_lan_v4s = crate::wan::local_private_ipv4s();
        let Some(&lan_v4) = my_lan_v4s.first() else {
            return;
        };

        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        unsafe {
            let tmp_h = std::env::temp_dir().join("openuu-nomdns-host");
            let tmp_c = std::env::temp_dir().join("openuu-nomdns-client");
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c);

            let h_dir = CString::new(tmp_h.to_string_lossy().as_ref()).unwrap();
            let c_dir = CString::new(tmp_c.to_string_lossy().as_ref()).unwrap();
            let h_name = CString::new("Campus-Host").unwrap();
            let c_name = CString::new("Campus-Client").unwrap();

            let host_rt = openuu_runtime_create_with_dir(h_name.as_ptr(), h_dir.as_ptr());
            let client_rt = openuu_runtime_create_with_dir(c_name.as_ptr(), c_dir.as_ptr());
            assert!(!host_rt.is_null() && !client_rt.is_null());

            let (tx_ptr, rx) = leak_ctrl_channel();
            let mut pin_buf = [0 as c_char; 16];
            let host_port = openuu_start_host(
                host_rt,
                0,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                Some(test_ctrl_cb),
                None,
                None,
                tx_ptr,
            );
            assert!(host_port > 0);
            let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();

            // Build a ticket with ZERO relays, unreachable dummy iroh port, and NO mDNS started on client —
            // ONLY Layer 1.5 (`ticket.lan_quic_port` + pinned `cert_fingerprint`) can succeed!
            let host_id = (&*host_rt).snapshot_identity();
            let ticket = OpenUUTicket {
                v: 1,
                endpoint_id: host_id.endpoint_id_str(),
                device_id: host_id.device_id.clone(),
                device_name: host_id.device_name.clone(),
                device_code: host_id.device_code.clone(),
                relay_urls: Vec::new(),
                direct_addrs: vec![SocketAddr::new(std::net::IpAddr::V4(lan_v4), 59999)],
                lan_quic_port: host_port,
                cert_fingerprint: host_id.cert_fingerprint.clone(),
            };
            let encoded = CString::new(ticket.encode().unwrap()).unwrap();
            let pin_c = CString::new(pin).unwrap();

            assert_eq!(
                openuu_connect_smart(
                    client_rt,
                    encoded.as_ptr(),
                    host_port,
                    pin_c.as_ptr(),
                    None,
                    None,
                    None,
                    std::ptr::null_mut(),
                ),
                0
            );

            let msg_c = CString::new("AP隔离无mDNS同网段秒连").unwrap();
            assert_eq!(
                wait_until_send_ok(|| openuu_send_text_commit(client_rt, 42, msg_c.as_ptr()), Duration::from_secs(5)),
                0
            );

            let mut received_ok = false;
            for _ in 0..4 {
                if let Ok(ev) = rx.recv_timeout(Duration::from_secs(2)) {
                    if ev.contains("AP隔离无mDNS同网段秒连") {
                        received_ok = true;
                        break;
                    }
                }
            }
            assert!(
                received_ok,
                "Layer 1.5 same-subnet lan_quic_port fast-path must connect even without mDNS or Relays"
            );

            openuu_disconnect(client_rt);
            openuu_stop_host(host_rt);
            openuu_runtime_destroy(client_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c);
        }
    }

    extern "C" fn test_status_cb(ctx: *mut c_void, status: *const c_char) {
        unsafe {
            let tx = &*(ctx as *const std_mpsc::Sender<String>);
            if let Ok(s) = CStr::from_ptr(status).to_str() {
                let _ = tx.send(s.to_string());
            }
        }
    }

    #[test]
    fn ffi_connect_emits_step_progress_and_supports_cancel() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        unsafe {
            let tmp_h = std::env::temp_dir().join("openuu-step-host");
            let tmp_c = std::env::temp_dir().join("openuu-step-client");
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c);

            let h_dir = CString::new(tmp_h.to_string_lossy().as_ref()).unwrap();
            let c_dir = CString::new(tmp_c.to_string_lossy().as_ref()).unwrap();
            let h_name = CString::new("Step-Host").unwrap();
            let c_name = CString::new("Step-Client").unwrap();

            let host_rt = openuu_runtime_create_with_dir(h_name.as_ptr(), h_dir.as_ptr());
            let client_rt = openuu_runtime_create_with_dir(c_name.as_ptr(), c_dir.as_ptr());
            assert!(!host_rt.is_null() && !client_rt.is_null());

            let mut pin_buf = [0 as c_char; 16];
            let host_port = openuu_start_host(
                host_rt,
                0,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                None,
                None,
                None,
                std::ptr::null_mut(),
            );
            assert!(host_port > 0);
            let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();

            let (status_tx_ptr, status_rx) = leak_ctrl_channel();
            let ip_c = CString::new("127.0.0.1").unwrap();
            let pin_c = CString::new(pin).unwrap();
            assert_eq!(
                openuu_connect_client(
                    client_rt,
                    ip_c.as_ptr(),
                    host_port,
                    pin_c.as_ptr(),
                    None,
                    None,
                    Some(test_status_cb),
                    status_tx_ptr,
                ),
                0
            );

            let mut steps = Vec::new();
            while let Ok(msg) = status_rx.recv_timeout(Duration::from_secs(2)) {
                let done = msg.starts_with("connected to host:");
                steps.push(msg);
                if done {
                    break;
                }
            }
            assert!(
                steps.iter().any(|s| s.contains("正在解析目标地址")),
                "expected DNS/address step, got {steps:?}"
            );
            assert!(
                steps.iter().any(|s| s.contains("发起 QUIC 加密握手")),
                "expected QUIC handshake step, got {steps:?}"
            );
            assert!(
                steps.last().map(|s| s.starts_with("connected to host:")).unwrap_or(false),
                "expected final connected status, got {steps:?}"
            );

            openuu_disconnect(client_rt);
            // Drain disconnect event if any
            while status_rx.recv_timeout(Duration::from_millis(80)).is_ok() {}

            // Verify in-flight cancel (`openuu_disconnect` aborts pending blackhole connect immediately)
            let blackhole = CString::new("192.0.2.1").unwrap(); // TEST-NET-1 unreachable
            assert_eq!(
                openuu_connect_client(
                    client_rt,
                    blackhole.as_ptr(),
                    39481,
                    pin_c.as_ptr(),
                    None,
                    None,
                    Some(test_status_cb),
                    status_tx_ptr,
                ),
                0
            );
            std::thread::sleep(Duration::from_millis(30));
            openuu_disconnect(client_rt);
            // Drain any pre-cancel step message, then verify NO late `connect failed:` arrives after cancel
            while status_rx.recv_timeout(Duration::from_millis(30)).is_ok() {}
            assert!(
                status_rx.recv_timeout(Duration::from_millis(200)).is_err(),
                "cancelled connect attempt must not emit late callbacks"
            );

            openuu_stop_host(host_rt);
            openuu_runtime_destroy(client_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c);
        }
    }

    #[test]
    fn ffi_null_icon_app_list_and_window_topology_roundtrip() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        unsafe {
            let tmp_h = std::env::temp_dir().join("openuu-null-icon-host");
            let tmp_c = std::env::temp_dir().join("openuu-null-icon-client");
            let h_dir = CString::new(tmp_h.to_string_lossy().as_ref()).unwrap();
            let c_dir = CString::new(tmp_c.to_string_lossy().as_ref()).unwrap();
            let h_name = CString::new("WinAdminHost").unwrap();
            let c_name = CString::new("MacClient").unwrap();

            let host_rt = openuu_runtime_create_with_dir(h_name.as_ptr(), h_dir.as_ptr());
            let client_rt = openuu_runtime_create_with_dir(c_name.as_ptr(), c_dir.as_ptr());
            assert!(!host_rt.is_null() && !client_rt.is_null());

            let (ctrl_tx_ptr, ctrl_rx) = leak_ctrl_channel();

            let mut pin_buf = [0 as c_char; 16];
            let port = openuu_start_host(
                host_rt,
                0,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                None,
                None,
                None,
                std::ptr::null_mut(),
            );
            assert!(port > 0);
            let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();

            let ip = CString::new("127.0.0.1").unwrap();
            let pin_c = CString::new(pin).unwrap();
            assert_eq!(
                openuu_connect_client(
                    client_rt,
                    ip.as_ptr(),
                    port,
                    pin_c.as_ptr(),
                    Some(test_ctrl_cb),
                    None,
                    None,
                    ctrl_tx_ptr,
                ),
                0
            );

            // Simulate C# System.Text.Json output containing explicit `"icon_png_b64":null`
            let apps_json = CString::new(
                r#"[{"bundle_id":"win.app.taskmgr","name":"任务管理器","pid":4200,"window_count":1,"icon_png_b64":null}]"#,
            )
            .unwrap();
            assert_eq!(
                wait_until_send_ok(|| openuu_send_app_list_json(host_rt, apps_json.as_ptr()), Duration::from_secs(5)),
                0
            );

            let topo_json = CString::new(
                r#"[{"window_id":2147483392,"bundle_id":"__openuu_full_desktop__","parent_window_id":0,"kind":0,"rel_x":0.0,"rel_y":0.0,"width":1920.0,"height":1080.0,"title":"远程桌面 - PC","icon_png_b64":null}]"#,
            )
            .unwrap();
            assert_eq!(openuu_send_window_topology_json(host_rt, topo_json.as_ptr()), 0);

            let mut got_apps = false;
            let mut got_topo = false;
            for _ in 0..8 {
                if let Ok(ev) = ctrl_rx.recv_timeout(Duration::from_secs(2)) {
                    if ev.contains("\"type\":\"list_apps_resp\"") && ev.contains("win.app.taskmgr") {
                        got_apps = true;
                    }
                    if ev.contains("\"type\":\"window_topology\"") && ev.contains("2147483392")
                        && ev.contains("\"bundle_id\":\"__openuu_full_desktop__\"")
                    {
                        got_topo = true;
                    }
                    if got_apps && got_topo {
                        break;
                    }
                }
            }
            assert!(got_apps, "client must receive list_apps_resp even when icon_png_b64 is null");
            assert!(got_topo, "client must receive topology with its owning bundle even when icon_png_b64 is null");

            openuu_disconnect(client_rt);
            openuu_stop_host(host_rt);
            openuu_runtime_destroy(client_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c);
        }
    }

    unsafe fn set_test_wan_config(rt: *mut OpenUURuntime, json: *const c_char) -> i32 {
        let config = serde_json::from_str(CStr::from_ptr(json).to_str().unwrap()).unwrap();
        apply_wan_config(&*rt, config)
    }

    #[test]
    fn ffi_shared_iroh_endpoint_across_host_probe_and_client_runtimes() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let suffix = now_epoch_ms();
        let tmp_dir = std::env::temp_dir().join(format!("openuu-shared-iroh-{suffix}"));
        let _ = std::fs::remove_dir_all(&tmp_dir);

        unsafe {
            let dir_c = CString::new(tmp_dir.to_string_lossy().as_ref()).unwrap();
            let host_name = CString::new("Host-Bridge").unwrap();
            let probe_name = CString::new("Probe-Bridge").unwrap();
            let sess_name = CString::new("Session-Bridge").unwrap();

            let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), dir_c.as_ptr());
            let probe_rt = openuu_runtime_create_with_dir(probe_name.as_ptr(), dir_c.as_ptr());
            let sess_rt = openuu_runtime_create_with_dir(sess_name.as_ptr(), dir_c.as_ptr());
            assert!(!host_rt.is_null() && !probe_rt.is_null() && !sess_rt.is_null());

            // All sibling runtimes for the same config_dir must share one SharedIrohState
            let host_shared = Arc::clone(&(*host_rt).shared_iroh);
            assert!(Arc::ptr_eq(&host_shared, &(*probe_rt).shared_iroh));
            assert!(Arc::ptr_eq(&host_shared, &(*sess_rt).shared_iroh));
            assert_eq!(host_shared.runtime_refs.load(Ordering::SeqCst), 3);

            // Configure offline custom relay so the test never hits external servers
            let wan_json_1 = CString::new(
                r#"{"coord_url":"","relay_url":"https://127.0.0.1:1","relay_auth_token":"tok1","enable_public_fallback":false,"allow_insecure_tls":false}"#,
            )
            .unwrap();
            assert_eq!(set_test_wan_config(host_rt, wan_json_1.as_ptr()), 0);

            // Simulate Host holding its shared iroh endpoint
            let host_lease = SharedIrohHostLease::new(Arc::clone(&(*host_rt).shared_iroh));
            if let Ok(mut guard) = (*host_rt).host_iroh_lease.lock() {
                *guard = Some(host_lease);
            }
            let (host_ep, _) = (*host_rt)
                .tokio_rt
                .block_on(acquire_shared_iroh_for_host(
                    &(*host_rt).shared_iroh,
                    &(*host_rt).identity,
                    0,
                ))
                .expect("host shared iroh endpoint should bind");
            let host_sockets = host_ep.bound_sockets();
            assert!(!host_ep.is_closed());

            // Sibling probeBridge operations (unchanged setWanConfig, discovery prewarm, online probe)
            // must NEVER replace or close the active host endpoint
            assert_eq!(set_test_wan_config(probe_rt, wan_json_1.as_ptr()), 0);
            assert_eq!(openuu_start_discovery(probe_rt), 0);
            let empty_queries = CString::new("[]").unwrap();
            assert_eq!(
                openuu_probe_devices_online(probe_rt, empty_queries.as_ptr(), None, std::ptr::null_mut()),
                0
            );
            std::thread::sleep(Duration::from_millis(80));
            assert!(!host_ep.is_closed(), "probe operations must not close host endpoint");

            // Even changing relay_url while host is active must not kill the live host endpoint
            let wan_json_2 = CString::new(
                r#"{"coord_url":"","relay_url":"https://127.0.0.1:2","relay_auth_token":"tok2","enable_public_fallback":false,"allow_insecure_tls":false}"#,
            )
            .unwrap();
            assert_eq!(set_test_wan_config(probe_rt, wan_json_2.as_ptr()), 0);
            std::thread::sleep(Duration::from_millis(80));
            assert!(!host_ep.is_closed(), "setWanConfig while host is active must not close host endpoint");

            // Outbound client runtime must reuse the EXACT same underlying iroh::Endpoint
            let (client_ep, client_lease) = (*sess_rt)
                .tokio_rt
                .block_on(acquire_shared_iroh_for_client(
                    &(*sess_rt).shared_iroh,
                    &(*sess_rt).identity,
                ))
                .expect("client must reuse shared iroh endpoint");
            assert_eq!(
                client_ep.bound_sockets(),
                host_sockets,
                "client and host must share one underlying iroh::Endpoint to prevent relay eviction"
            );
            assert_eq!(host_shared.client_leases.load(Ordering::SeqCst), 1);

            // A failed client dial refreshing after error must NOT close the shared endpoint while active
            (*sess_rt)
                .tokio_rt
                .block_on(refresh_or_reset_shared_iroh_after_error(&(*sess_rt).shared_iroh));
            assert!(!host_ep.is_closed());

            // Destroying sibling sess_rt while host_rt is alive must NOT close the shared endpoint
            openuu_runtime_destroy(sess_rt);
            std::thread::sleep(Duration::from_millis(80));
            assert!(!host_ep.is_closed());

            // Stopping host while client_lease is still held must keep the shared endpoint alive
            openuu_stop_host(host_rt);
            std::thread::sleep(Duration::from_millis(80));
            assert_eq!(host_shared.host_leases.load(Ordering::SeqCst), 0);
            assert!(
                !host_ep.is_closed(),
                "stopping host while an outbound client session holds a lease must not drop it"
            );

            // Once all leases drop and idle cleanup runs, the shared endpoint closes cleanly
            drop(client_lease);
            (*host_rt)
                .tokio_rt
                .block_on(close_shared_iroh_if_idle(&(*host_rt).shared_iroh));
            assert!(host_ep.is_closed());

            openuu_runtime_destroy(probe_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_dir);
        }
    }

    #[test]
    fn ffi_shared_iroh_host_accepts_wan_after_sibling_probe_and_client_activity() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let suffix = now_epoch_ms();
        let tmp_h = std::env::temp_dir().join(format!("openuu-shared-e2e-host-{suffix}"));
        let tmp_c = std::env::temp_dir().join(format!("openuu-shared-e2e-phone-{suffix}"));
        let _ = std::fs::remove_dir_all(&tmp_h);
        let _ = std::fs::remove_dir_all(&tmp_c);

        // Pick a free non-zero UDP port so openuu_start_host initializes its WAN iroh accept loop
        let free_port = {
            let sock = std::net::UdpSocket::bind("0.0.0.0:0").unwrap();
            let p = sock.local_addr().unwrap().port();
            if p < u16::MAX - 2 { p } else { 41234 }
        };

        unsafe {
            let h_dir = CString::new(tmp_h.to_string_lossy().as_ref()).unwrap();
            let c_dir = CString::new(tmp_c.to_string_lossy().as_ref()).unwrap();
            let h_name = CString::new("Mac-Host").unwrap();
            let p_name = CString::new("Mac-Probe").unwrap();
            let c_name = CString::new("Phone-Client").unwrap();

            let host_rt = openuu_runtime_create_with_dir(h_name.as_ptr(), h_dir.as_ptr());
            let probe_rt = openuu_runtime_create_with_dir(p_name.as_ptr(), h_dir.as_ptr());
            let phone_rt = openuu_runtime_create_with_dir(c_name.as_ptr(), c_dir.as_ptr());
            assert!(!host_rt.is_null() && !probe_rt.is_null() && !phone_rt.is_null());

            let offline_wan = CString::new(
                r#"{"coord_url":"","relay_url":"https://127.0.0.1:1","relay_auth_token":"test","enable_public_fallback":false,"allow_insecure_tls":false}"#,
            )
            .unwrap();
            assert_eq!(set_test_wan_config(host_rt, offline_wan.as_ptr()), 0);
            assert_eq!(set_test_wan_config(phone_rt, offline_wan.as_ptr()), 0);

            let (ctrl_tx_ptr, ctrl_rx) = leak_ctrl_channel();
            let mut pin_buf = [0 as c_char; 16];
            let bound_port = openuu_start_host(
                host_rt,
                free_port,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                Some(test_ctrl_cb),
                None,
                None,
                ctrl_tx_ptr,
            );
            assert!(bound_port > 0);
            let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();

            // Wait for Host's shared iroh endpoint to finish binding
            let mut host_ep = None;
            for _ in 0..80 {
                if let Some(ep) = (*host_rt).shared_iroh.current_live_endpoint() {
                    host_ep = Some(ep);
                    break;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            let host_ep = host_ep.expect("host shared iroh endpoint should come online");
            let host_sockets = host_ep.bound_sockets();

            // Hammer sibling probe_rt (mirroring macOS 120s timer + discovery + client borrow)
            assert_eq!(openuu_start_discovery(probe_rt), 0);
            assert_eq!(set_test_wan_config(probe_rt, offline_wan.as_ptr()), 0);
            let empty_queries = CString::new("[]").unwrap();
            assert_eq!(
                openuu_probe_devices_online(probe_rt, empty_queries.as_ptr(), None, std::ptr::null_mut()),
                0
            );
            let (borrowed_ep, borrowed_lease) = (*probe_rt)
                .tokio_rt
                .block_on(acquire_shared_iroh_for_client(
                    &(*probe_rt).shared_iroh,
                    &(*probe_rt).identity,
                ))
                .expect("sibling runtime should borrow host's shared endpoint");
            assert_eq!(borrowed_ep.bound_sockets(), host_sockets);

            // Build an iroh-only ticket (lan_quic_port = 0 so phone MUST connect via iroh!)
            let host_id = (&*host_rt).snapshot_identity();
            let direct_addrs: Vec<SocketAddr> = host_sockets
                .iter()
                .map(|sa| {
                    if sa.ip().is_unspecified() {
                        match sa {
                            SocketAddr::V4(v4) => {
                                SocketAddr::new(std::net::IpAddr::V4(std::net::Ipv4Addr::LOCALHOST), v4.port())
                            }
                            SocketAddr::V6(v6) => {
                                SocketAddr::new(std::net::IpAddr::V6(std::net::Ipv6Addr::LOCALHOST), v6.port())
                            }
                        }
                    } else {
                        *sa
                    }
                })
                .collect();
            let iroh_only_ticket = OpenUUTicket {
                v: 1,
                endpoint_id: host_id.endpoint_id_str(),
                device_id: host_id.device_id.clone(),
                device_name: host_id.device_name.clone(),
                device_code: host_id.device_code.clone(),
                relay_urls: Vec::new(),
                direct_addrs,
                lan_quic_port: 0,
                cert_fingerprint: host_id.cert_fingerprint.clone(),
            };
            let ticket_c = CString::new(iroh_only_ticket.encode().unwrap()).unwrap();
            let pin_c = CString::new(pin).unwrap();

            assert_eq!(
                openuu_connect_smart(
                    phone_rt,
                    ticket_c.as_ptr(),
                    0,
                    pin_c.as_ptr(),
                    None,
                    None,
                    None,
                    std::ptr::null_mut(),
                ),
                0
            );

            // Wait for iroh handshake & verify control roundtrip into Host's accept_iroh_session loop
            let msg_c = CString::new("shared-iroh-ok").unwrap();
            let mut sent_ok = false;
            for _ in 0..40 {
                if openuu_send_text_commit(phone_rt, 88, msg_c.as_ptr()) == 0 {
                    sent_ok = true;
                    break;
                }
                std::thread::sleep(Duration::from_millis(100));
            }
            assert!(sent_ok, "phone must connect to host over iroh while sibling probe/client are active");

            let mut received = false;
            for _ in 0..8 {
                if let Ok(ev) = ctrl_rx.recv_timeout(Duration::from_secs(2)) {
                    if ev.contains("shared-iroh-ok") {
                        received = true;
                        break;
                    }
                }
            }
            assert!(received, "host accept_iroh_session must receive message from remote phone");

            drop(borrowed_lease);
            openuu_disconnect(phone_rt);
            openuu_stop_host(host_rt);
            openuu_runtime_destroy(phone_rt);
            openuu_runtime_destroy(probe_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c);
        }
    }

    struct TestEventCtx {
        ctrl_tx: std_mpsc::Sender<String>,
        status_tx: std_mpsc::Sender<String>,
    }

    fn leak_event_ctx() -> (
        *mut c_void,
        std_mpsc::Receiver<String>,
        std_mpsc::Receiver<String>,
    ) {
        let (ctrl_tx, ctrl_rx) = std_mpsc::channel::<String>();
        let (status_tx, status_rx) = std_mpsc::channel::<String>();
        let ctx = Box::into_raw(Box::new(TestEventCtx { ctrl_tx, status_tx })) as *mut c_void;
        (ctx, ctrl_rx, status_rx)
    }

    extern "C" fn test_ctx_ctrl_cb(ctx: *mut c_void, json_ptr: *const c_char) {
        unsafe {
            let ev_ctx = &*(ctx as *const TestEventCtx);
            let s = CStr::from_ptr(json_ptr).to_string_lossy().into_owned();
            let _ = ev_ctx.ctrl_tx.send(s);
        }
    }

    extern "C" fn test_ctx_status_cb(ctx: *mut c_void, msg_ptr: *const c_char) {
        unsafe {
            let ev_ctx = &*(ctx as *const TestEventCtx);
            let s = CStr::from_ptr(msg_ptr).to_string_lossy().into_owned();
            let _ = ev_ctx.status_tx.send(s);
        }
    }

    #[test]
    fn ffi_smart_connect_multipath_race_keeps_single_stable_session() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let suffix = uuid::Uuid::new_v4().to_string();
        let tmp_h = std::env::temp_dir().join(format!("openuu-race-host-{suffix}"));
        let tmp_c = std::env::temp_dir().join(format!("openuu-race-client-{suffix}"));
        let _ = std::fs::remove_dir_all(&tmp_h);
        let _ = std::fs::remove_dir_all(&tmp_c);

        let free_port = {
            let sock = std::net::UdpSocket::bind("0.0.0.0:0").unwrap();
            let p = sock.local_addr().unwrap().port();
            if p < u16::MAX - 2 { p } else { 42111 }
        };

        unsafe {
            let h_dir = CString::new(tmp_h.to_string_lossy().as_ref()).unwrap();
            let c_dir = CString::new(tmp_c.to_string_lossy().as_ref()).unwrap();
            let h_name = CString::new("Race-Host").unwrap();
            let c_name = CString::new("Race-Client").unwrap();

            let host_rt = openuu_runtime_create_with_dir(h_name.as_ptr(), h_dir.as_ptr());
            let client_rt = openuu_runtime_create_with_dir(c_name.as_ptr(), c_dir.as_ptr());
            assert!(!host_rt.is_null() && !client_rt.is_null());

            let offline_wan = CString::new(
                r#"{"coord_url":"","relay_url":"https://127.0.0.1:1","relay_auth_token":"test","enable_public_fallback":false,"allow_insecure_tls":false}"#,
            )
            .unwrap();
            assert_eq!(set_test_wan_config(host_rt, offline_wan.as_ptr()), 0);
            assert_eq!(set_test_wan_config(client_rt, offline_wan.as_ptr()), 0);

            let (host_ctx_ptr, h_ctrl_rx, h_stat_rx) = leak_event_ctx();
            let (client_ctx_ptr, _c_ctrl_rx, c_stat_rx) = leak_event_ctx();

            let mut pin_buf = [0 as c_char; 16];
            let bound_port = openuu_start_host(
                host_rt,
                free_port,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                Some(test_ctx_ctrl_cb),
                None,
                Some(test_ctx_status_cb),
                host_ctx_ptr,
            );
            assert!(bound_port > 0);
            let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();

            // Wait for Host's Iroh endpoint to bind so BOTH LAN Quinn AND Iroh are reachable simultaneously
            let mut host_ep = None;
            for _ in 0..80 {
                if let Some(ep) = (&*host_rt).shared_iroh.current_live_endpoint() {
                    host_ep = Some(ep);
                    break;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            let host_ep = host_ep.expect("host iroh endpoint must bind");
            let host_id = (&*host_rt).snapshot_identity();

            // Build ticket with BOTH a same-subnet private LAN address (if present) AND Iroh direct sockets
            let mut direct_addrs: Vec<SocketAddr> = Vec::new();
            for priv_ip in local_private_ipv4s() {
                direct_addrs.push(SocketAddr::new(std::net::IpAddr::V4(priv_ip), bound_port));
            }
            for sa in host_ep.bound_sockets() {
                let mapped = if sa.ip().is_unspecified() {
                    match sa {
                        SocketAddr::V4(v4) => SocketAddr::new(
                            std::net::IpAddr::V4(std::net::Ipv4Addr::LOCALHOST),
                            v4.port(),
                        ),
                        SocketAddr::V6(v6) => SocketAddr::new(
                            std::net::IpAddr::V6(std::net::Ipv6Addr::LOCALHOST),
                            v6.port(),
                        ),
                    }
                } else {
                    sa
                };
                if !direct_addrs.contains(&mapped) {
                    direct_addrs.push(mapped);
                }
            }

            let race_ticket = OpenUUTicket {
                v: 1,
                endpoint_id: host_id.endpoint_id_str(),
                device_id: host_id.device_id.clone(),
                device_name: host_id.device_name.clone(),
                device_code: host_id.device_code.clone(),
                relay_urls: Vec::new(),
                direct_addrs,
                lan_quic_port: bound_port,
                cert_fingerprint: host_id.cert_fingerprint.clone(),
            };
            let ticket_c = CString::new(race_ticket.encode().unwrap()).unwrap();
            let pin_c = CString::new(pin).unwrap();

            assert_eq!(
                openuu_connect_smart(
                    client_rt,
                    ticket_c.as_ptr(),
                    bound_port,
                    pin_c.as_ptr(),
                    Some(test_ctx_ctrl_cb),
                    None,
                    Some(test_ctx_status_cb),
                    client_ctx_ptr,
                ),
                0
            );

            // Wait for Client to report connected
            let mut client_statuses = Vec::new();
            let mut client_connected = false;
            let deadline = Instant::now() + Duration::from_secs(5);
            while Instant::now() < deadline {
                if let Ok(msg) = c_stat_rx.recv_timeout(Duration::from_millis(100)) {
                    if msg.starts_with("connected to host:") {
                        client_connected = true;
                        client_statuses.push(msg);
                        break;
                    }
                    client_statuses.push(msg);
                }
            }
            assert!(
                client_connected,
                "client must connect via smart race; statuses={client_statuses:?}"
            );

            // Wait past the 60ms-350ms window where Issue #4 used to mutually kill both sessions
            std::thread::sleep(Duration::from_millis(450));
            while let Ok(msg) = c_stat_rx.try_recv() {
                client_statuses.push(msg);
            }
            let mut host_statuses = Vec::new();
            while let Ok(msg) = h_stat_rx.try_recv() {
                host_statuses.push(msg);
            }

            let host_connect_count = host_statuses
                .iter()
                .filter(|m| m.starts_with("client connected:"))
                .count();
            assert_eq!(
                host_connect_count, 1,
                "host must accept exactly ONE session from smart race; host_statuses={host_statuses:?}"
            );
            assert!(
                !host_statuses
                    .iter()
                    .any(|m| m.contains("disconnected") || m.contains("accept error")),
                "host must not emit disconnect or spurious accept error during race; host_statuses={host_statuses:?}"
            );
            assert!(
                !client_statuses.iter().any(|m| m.contains("disconnected")),
                "client must stay connected without 23ms drop; client_statuses={client_statuses:?}"
            );

            // Confirm control traffic still works after settle window
            let payload_c = CString::new("issue4-stable-after-race").unwrap();
            assert_eq!(openuu_send_text_commit(client_rt, 42, payload_c.as_ptr()), 0);
            let mut got_payload = false;
            for _ in 0..8 {
                if let Ok(ev) = h_ctrl_rx.recv_timeout(Duration::from_millis(400)) {
                    if ev.contains("issue4-stable-after-race") {
                        got_payload = true;
                        break;
                    }
                }
            }
            assert!(got_payload, "winning session must carry control messages after race");

            openuu_disconnect(client_rt);
            openuu_stop_host(host_rt);
            openuu_runtime_destroy(client_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c);
        }
    }

    #[test]
    fn ffi_replaced_host_session_does_not_emit_false_client_disconnected() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let suffix = uuid::Uuid::new_v4().to_string();
        let tmp_h = std::env::temp_dir().join(format!("openuu-replace-host-{suffix}"));
        let tmp_c1 = std::env::temp_dir().join(format!("openuu-replace-c1-{suffix}"));
        let tmp_c2 = std::env::temp_dir().join(format!("openuu-replace-c2-{suffix}"));
        let _ = std::fs::remove_dir_all(&tmp_h);
        let _ = std::fs::remove_dir_all(&tmp_c1);
        let _ = std::fs::remove_dir_all(&tmp_c2);

        unsafe {
            let h_dir = CString::new(tmp_h.to_string_lossy().as_ref()).unwrap();
            let c1_dir = CString::new(tmp_c1.to_string_lossy().as_ref()).unwrap();
            let c2_dir = CString::new(tmp_c2.to_string_lossy().as_ref()).unwrap();
            let h_name = CString::new("Replace-Host").unwrap();
            let c1_name = CString::new("Client-One").unwrap();
            let c2_name = CString::new("Client-Two").unwrap();

            let host_rt = openuu_runtime_create_with_dir(h_name.as_ptr(), h_dir.as_ptr());
            let c1_rt = openuu_runtime_create_with_dir(c1_name.as_ptr(), c1_dir.as_ptr());
            let c2_rt = openuu_runtime_create_with_dir(c2_name.as_ptr(), c2_dir.as_ptr());

            let (host_ctx_ptr, h_ctrl_rx, h_stat_rx) = leak_event_ctx();

            let mut pin_buf = [0 as c_char; 16];
            let port = openuu_start_host(
                host_rt,
                0,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                Some(test_ctx_ctrl_cb),
                None,
                Some(test_ctx_status_cb),
                host_ctx_ptr,
            );
            assert!(port > 0);
            let host_ip = CString::new("127.0.0.1").unwrap();
            let pin_c = CString::new(CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap()).unwrap();

            // 1. Connect Client-One
            assert_eq!(
                openuu_connect_client(c1_rt, host_ip.as_ptr(), port, pin_c.as_ptr(), None, None, None, std::ptr::null_mut()),
                0
            );
            let mut host_statuses = Vec::new();
            let deadline = Instant::now() + Duration::from_secs(3);
            while Instant::now() < deadline {
                if let Ok(m) = h_stat_rx.recv_timeout(Duration::from_millis(100)) {
                    let done = m.contains("client connected: Client-One");
                    host_statuses.push(m);
                    if done {
                        break;
                    }
                }
            }
            assert!(
                host_statuses.iter().any(|m| m.contains("client connected: Client-One")),
                "Client-One must connect; got {host_statuses:?}"
            );

            // 2. Connect Client-Two, superseding Client-One in Host's active_session
            assert_eq!(
                openuu_connect_client(c2_rt, host_ip.as_ptr(), port, pin_c.as_ptr(), None, None, None, std::ptr::null_mut()),
                0
            );
            let deadline = Instant::now() + Duration::from_secs(3);
            while Instant::now() < deadline {
                if let Ok(m) = h_stat_rx.recv_timeout(Duration::from_millis(100)) {
                    let done = m.contains("client connected: Client-Two");
                    host_statuses.push(m);
                    if done {
                        break;
                    }
                }
            }
            assert!(
                host_statuses.iter().any(|m| m.contains("client connected: Client-Two")),
                "Client-Two must connect; got {host_statuses:?}"
            );

            // Wait for Client-One's superseded reader task to finish exiting
            std::thread::sleep(Duration::from_millis(300));
            while let Ok(m) = h_stat_rx.try_recv() {
                host_statuses.push(m);
            }
            assert!(
                !host_statuses.iter().any(|m| m.contains("client disconnected")),
                "replacing Client-One with Client-Two must NOT emit false 'client disconnected'; got {host_statuses:?}"
            );

            // Verify Client-Two is live and active on Host
            let msg_c = CString::new("from-client-two").unwrap();
            assert_eq!(openuu_send_text_commit(c2_rt, 9, msg_c.as_ptr()), 0);
            let mut got_c2 = false;
            for _ in 0..8 {
                if let Ok(ev) = h_ctrl_rx.recv_timeout(Duration::from_millis(300)) {
                    if ev.contains("from-client-two") {
                        got_c2 = true;
                        break;
                    }
                }
            }
            assert!(got_c2, "Client-Two session must remain active on Host");

            // 3. Now genuinely disconnect Client-Two -> Host MUST emit 'client disconnected'
            openuu_disconnect(c2_rt);
            let mut saw_real_disconnect = false;
            let deadline = Instant::now() + Duration::from_secs(3);
            while Instant::now() < deadline {
                if let Ok(m) = h_stat_rx.recv_timeout(Duration::from_millis(100)) {
                    if m.contains("client disconnected") {
                        saw_real_disconnect = true;
                        break;
                    }
                }
            }
            assert!(
                saw_real_disconnect,
                "genuinely disconnecting active Client-Two must still emit 'client disconnected'"
            );

            openuu_disconnect(c1_rt);
            openuu_stop_host(host_rt);
            openuu_runtime_destroy(c1_rt);
            openuu_runtime_destroy(c2_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c1);
            let _ = std::fs::remove_dir_all(&tmp_c2);
        }
    }

    #[test]
    fn ffi_stalled_pre_hello_peer_does_not_block_host_accept_loop() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let suffix = uuid::Uuid::new_v4().to_string();
        let tmp_h = std::env::temp_dir().join(format!("openuu-stall-host-{suffix}"));
        let tmp_c = std::env::temp_dir().join(format!("openuu-stall-client-{suffix}"));
        let _ = std::fs::remove_dir_all(&tmp_h);
        let _ = std::fs::remove_dir_all(&tmp_c);

        let free_port = {
            let sock = std::net::UdpSocket::bind("0.0.0.0:0").unwrap();
            let p = sock.local_addr().unwrap().port();
            if p < u16::MAX - 2 { p } else { 42222 }
        };

        unsafe {
            let h_dir = CString::new(tmp_h.to_string_lossy().as_ref()).unwrap();
            let c_dir = CString::new(tmp_c.to_string_lossy().as_ref()).unwrap();
            let h_name = CString::new("Stall-Host").unwrap();
            let c_name = CString::new("Good-Client").unwrap();

            let host_rt = openuu_runtime_create_with_dir(h_name.as_ptr(), h_dir.as_ptr());
            let client_rt = openuu_runtime_create_with_dir(c_name.as_ptr(), c_dir.as_ptr());

            let offline_wan = CString::new(
                r#"{"coord_url":"","relay_url":"https://127.0.0.1:1","relay_auth_token":"test","enable_public_fallback":false,"allow_insecure_tls":false}"#,
            )
            .unwrap();
            assert_eq!(set_test_wan_config(host_rt, offline_wan.as_ptr()), 0);
            assert_eq!(set_test_wan_config(client_rt, offline_wan.as_ptr()), 0);

            let (h_ctrl_tx_ptr, h_ctrl_rx) = leak_ctrl_channel();
            let mut pin_buf = [0 as c_char; 16];
            let port = openuu_start_host(
                host_rt,
                free_port,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                Some(test_ctrl_cb),
                None,
                None,
                h_ctrl_tx_ptr,
            );
            assert!(port > 0);
            let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();

            // 1. LAN Quinn: Hold open a Phase 1 QUIC transport that NEVER sends `Hello`
            let host_sa: SocketAddr = format!("127.0.0.1:{port}").parse().unwrap();
            let _stalled_lan = (&*client_rt)
                .tokio_rt
                .block_on(dial_host_pinned(host_sa, None))
                .expect("stalled LAN peer Phase 1 dial must succeed");

            std::thread::sleep(Duration::from_millis(80));

            let host_ip = CString::new("127.0.0.1").unwrap();
            let pin_c = CString::new(pin.clone()).unwrap();
            assert_eq!(
                openuu_connect_client(
                    client_rt,
                    host_ip.as_ptr(),
                    port,
                    pin_c.as_ptr(),
                    None,
                    None,
                    None,
                    std::ptr::null_mut(),
                ),
                0
            );

            let msg_c = CString::new("unblocked-lan-peer").unwrap();
            let mut sent = false;
            for _ in 0..25 {
                if openuu_send_text_commit(client_rt, 55, msg_c.as_ptr()) == 0 {
                    sent = true;
                    break;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            assert!(
                sent,
                "LAN client must connect quickly even while a half-open LAN peer stalls before Hello"
            );

            let mut received = false;
            for _ in 0..8 {
                if let Ok(ev) = h_ctrl_rx.recv_timeout(Duration::from_millis(300)) {
                    if ev.contains("unblocked-lan-peer") {
                        received = true;
                        break;
                    }
                }
            }
            assert!(received, "host must receive LAN control message from real client");
            openuu_disconnect(client_rt);

            // 2. WAN Iroh: Hold open a Phase 1 Iroh transport that NEVER sends `Hello`
            let mut host_ep = None;
            for _ in 0..80 {
                if let Some(ep) = (&*host_rt).shared_iroh.current_live_endpoint() {
                    host_ep = Some(ep);
                    break;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            let host_ep = host_ep.expect("host iroh endpoint must bind");
            let host_id = (&*host_rt).snapshot_identity();
            let iroh_direct_addrs: Vec<SocketAddr> = host_ep
                .bound_sockets()
                .into_iter()
                .map(|sa| {
                    if sa.ip().is_unspecified() {
                        match sa {
                            SocketAddr::V4(v4) => SocketAddr::new(
                                std::net::IpAddr::V4(std::net::Ipv4Addr::LOCALHOST),
                                v4.port(),
                            ),
                            SocketAddr::V6(v6) => SocketAddr::new(
                                std::net::IpAddr::V6(std::net::Ipv6Addr::LOCALHOST),
                                v6.port(),
                            ),
                        }
                    } else {
                        sa
                    }
                })
                .collect();
            let iroh_ticket = OpenUUTicket {
                v: 1,
                endpoint_id: host_id.endpoint_id_str(),
                device_id: host_id.device_id.clone(),
                device_name: host_id.device_name.clone(),
                device_code: host_id.device_code.clone(),
                relay_urls: Vec::new(),
                direct_addrs: iroh_direct_addrs,
                lan_quic_port: 0,
                cert_fingerprint: host_id.cert_fingerprint.clone(),
            };
            let iroh_ep_addr = iroh_ticket.to_endpoint_addr(&[]).unwrap();

            let (_stalled_iroh, _stalled_lease) = (&*client_rt)
                .tokio_rt
                .block_on(async {
                    let (ep, lease) = acquire_shared_iroh_for_client(
                        &(&*client_rt).shared_iroh,
                        &(&*client_rt).identity,
                    )
                    .await
                    .unwrap();
                    let pending = dial_iroh_with_progress(&ep, iroh_ep_addr, |_| {})
                        .await
                        .expect("stalled Iroh Phase 1 dial must succeed");
                    (pending, lease)
                });

            std::thread::sleep(Duration::from_millis(80));

            let ticket_c = CString::new(iroh_ticket.encode().unwrap()).unwrap();
            assert_eq!(
                openuu_connect_smart(
                    client_rt,
                    ticket_c.as_ptr(),
                    0,
                    pin_c.as_ptr(),
                    None,
                    None,
                    None,
                    std::ptr::null_mut(),
                ),
                0
            );

            let wan_msg_c = CString::new("unblocked-wan-peer").unwrap();
            let mut wan_sent = false;
            for _ in 0..40 {
                if openuu_send_text_commit(client_rt, 56, wan_msg_c.as_ptr()) == 0 {
                    wan_sent = true;
                    break;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
            assert!(
                wan_sent,
                "WAN Iroh client must connect quickly even while a half-open Iroh peer stalls before Hello"
            );

            let mut wan_received = false;
            for _ in 0..8 {
                if let Ok(ev) = h_ctrl_rx.recv_timeout(Duration::from_millis(300)) {
                    if ev.contains("unblocked-wan-peer") {
                        wan_received = true;
                        break;
                    }
                }
            }
            assert!(wan_received, "host must receive WAN control message from real client");

            drop(_stalled_iroh);
            drop(_stalled_lease);
            drop(_stalled_lan);
            openuu_disconnect(client_rt);
            openuu_stop_host(host_rt);
            openuu_runtime_destroy(client_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c);
        }
    }

    #[test]
    fn ffi_stream_quality_hevc_unsupported_roundtrip() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let suffix = uuid::Uuid::new_v4().to_string();
        let tmp_h = std::env::temp_dir().join(format!("openuu-hevc-host-{suffix}"));
        let tmp_c = std::env::temp_dir().join(format!("openuu-hevc-client-{suffix}"));
        let _ = std::fs::remove_dir_all(&tmp_h);
        let _ = std::fs::remove_dir_all(&tmp_c);

        unsafe {
            let h_dir = CString::new(tmp_h.to_string_lossy().as_ref()).unwrap();
            let c_dir = CString::new(tmp_c.to_string_lossy().as_ref()).unwrap();
            let h_name = CString::new("HEVC-Host").unwrap();
            let c_name = CString::new("Win10-Client").unwrap();

            let host_rt = openuu_runtime_create_with_dir(h_name.as_ptr(), h_dir.as_ptr());
            let client_rt = openuu_runtime_create_with_dir(c_name.as_ptr(), c_dir.as_ptr());
            let (h_ctrl_tx_ptr, h_ctrl_rx) = leak_ctrl_channel();
            let mut pin_buf = [0 as c_char; 16];
            let port = openuu_start_host(
                host_rt,
                0,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                Some(test_ctrl_cb),
                None,
                None,
                h_ctrl_tx_ptr,
            );
            assert!(port > 0);

            let host_ip = CString::new("127.0.0.1").unwrap();
            let pin_c = CString::new(CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap()).unwrap();
            assert_eq!(
                openuu_connect_client(
                    client_rt,
                    host_ip.as_ptr(),
                    port,
                    pin_c.as_ptr(),
                    None,
                    None,
                    None,
                    std::ptr::null_mut(),
                ),
                0
            );

            // Send StreamQuality with hevc_unsupported=true (even if prefer_hevc=true was passed,
            // core sanitizes prefer_hevc to false so older hosts also stop preferring HEVC).
            let mut sent = false;
            for _ in 0..30 {
                if openuu_send_stream_quality(client_rt, 3, 1280, 30, 1500, true, true) == 0 {
                    sent = true;
                    break;
                }
                std::thread::sleep(Duration::from_millis(40));
            }
            assert!(sent, "client must send stream_quality once connected");

            let mut received_val: Option<serde_json::Value> = None;
            for _ in 0..10 {
                if let Ok(raw) = h_ctrl_rx.recv_timeout(Duration::from_millis(400)) {
                    if let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) {
                        if v.get("type").and_then(|t| t.as_str()) == Some("stream_quality") {
                            received_val = Some(v);
                            break;
                        }
                    }
                }
            }
            let v = received_val.expect("host must receive stream_quality control event");
            assert_eq!(v["quality_mode"], 3);
            assert_eq!(v["prefer_hevc"], false);
            assert_eq!(v["hevc_unsupported"], true);

            openuu_disconnect(client_rt);
            openuu_stop_host(host_rt);
            openuu_runtime_destroy(client_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c);
        }
    }

    #[test]
    fn pointer_units_follow_the_session_not_the_coordinate_value() {
        use pb::control_envelope::Payload;
        for payload in [
            Payload::MouseEvent(pb::MouseEvent { x: 0.5, ..Default::default() }),
            Payload::ScrollEvent(pb::ScrollEvent { x: 0.5, delta_y: 42.0, ..Default::default() }),
        ] {
            let env = pb::ControlEnvelope { payload: Some(payload), ..Default::default() };
            for os in ["ios", "web", "android"] {
                let json: serde_json::Value = serde_json::from_str(&envelope_to_json(&env, os)).unwrap();
                assert_eq!(json["normalized"], os == "ios");
                assert_eq!(json["x"], 0.5);
                if json["type"] == "scroll" {
                    assert_eq!(json["delta_y"], 42.0);
                }
            }
        }
    }

    #[test]
    fn dingpin_ext_roundtrip_json() {
        let env = pb::ControlEnvelope {
            seq: 1,
            payload: Some(pb::control_envelope::Payload::DingpinExt(
                pb::DingPinExtension {
                    kind: "watch_alert_push".to_string(),
                    payload_json: r#"{"pinId":"p1","severity":"critical"}"#.to_string(),
                },
            )),
        };
        let raw = envelope_to_json(&env, "web");
        let parsed: serde_json::Value = serde_json::from_str(&raw).expect("valid json");
        assert_eq!(parsed["type"], "dingpin_ext");
        assert_eq!(parsed["kind"], "watch_alert_push");
        assert_eq!(
            parsed["payload_json"],
            r#"{"pinId":"p1","severity":"critical"}"#
        );
    }

    #[test]
    fn ffi_link_diagnostics_live_and_non_evicting_standalone() {
        unsafe {
            let suffix = now_epoch_ms();
            let tmp_h = std::env::temp_dir().join(format!("openuu_diag_h_{suffix}"));
            let tmp_c1 = std::env::temp_dir().join(format!("openuu_diag_c1_{suffix}"));
            let tmp_c2 = std::env::temp_dir().join(format!("openuu_diag_c2_{suffix}"));
            let _ = std::fs::create_dir_all(&tmp_h);
            let _ = std::fs::create_dir_all(&tmp_c1);
            let _ = std::fs::create_dir_all(&tmp_c2);

            let h_dir = CString::new(tmp_h.to_string_lossy().as_bytes()).unwrap();
            let c1_dir = CString::new(tmp_c1.to_string_lossy().as_bytes()).unwrap();
            let c2_dir = CString::new(tmp_c2.to_string_lossy().as_bytes()).unwrap();
            let h_name = CString::new("DiagHost").unwrap();
            let c1_name = CString::new("ActiveController").unwrap();
            let c2_name = CString::new("StandaloneProber").unwrap();

            let host_rt = openuu_runtime_create_with_dir(h_name.as_ptr(), h_dir.as_ptr());
            let client1_rt = openuu_runtime_create_with_dir(c1_name.as_ptr(), c1_dir.as_ptr());
            let client2_rt = openuu_runtime_create_with_dir(c2_name.as_ptr(), c2_dir.as_ptr());

            extern "C" fn status_sink(ctx: *mut c_void, msg: *const c_char) {
                let tx = unsafe { &*(ctx as *const std::sync::mpsc::Sender<String>) };
                let s = unsafe { CStr::from_ptr(msg).to_string_lossy().into_owned() };
                let _ = tx.send(s);
            }

            let (c1_status_ptr, c1_status_rx) = leak_ctrl_channel();

            let mut pin_buf = [0 as c_char; 16];
            let port = openuu_start_host(
                host_rt,
                0,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                None,
                None,
                None,
                std::ptr::null_mut(),
            );
            assert!(port > 0);
            let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
            assert_eq!(
                openuu_update_host_diag_state(host_rt, 2, 60, true, true, false),
                0
            );

            // 1. Connect Client 1 as an active controller session
            let ip_c = CString::new("127.0.0.1").unwrap();
            let pin_c = CString::new(pin.as_str()).unwrap();
            assert_eq!(
                openuu_connect_client(
                    client1_rt,
                    ip_c.as_ptr(),
                    port,
                    pin_c.as_ptr(),
                    None,
                    None,
                    Some(status_sink),
                    c1_status_ptr,
                ),
                0
            );
            let mut c1_connected = false;
            for _ in 0..30 {
                if let Ok(msg) = c1_status_rx.recv_timeout(Duration::from_millis(100)) {
                    if msg.contains("connected to host") {
                        c1_connected = true;
                        break;
                    }
                }
            }
            assert!(c1_connected, "Client 1 must connect to Host");

            // 2. Run standalone `openuu_diagnose_target` from Client 2 and ensure it succeeds AND does NOT evict Client 1!
            let target_c = CString::new(format!("127.0.0.1:{port}")).unwrap();
            let (diag2_res_ptr, diag2_res_rx) = leak_ctrl_channel();
            assert_eq!(
                openuu_diagnose_target(
                    client2_rt,
                    target_c.as_ptr(),
                    port,
                    pin_c.as_ptr(),
                    None,
                    Some(status_sink),
                    diag2_res_ptr,
                ),
                0
            );
            let raw_json2 = diag2_res_rx
                .recv_timeout(Duration::from_secs(10))
                .expect("standalone diagnosis must finish");
            let rep2: LinkDiagReport = serde_json::from_str(&raw_json2).expect("valid report json");
            assert!(rep2.ok, "standalone diagnosis must succeed: {}", rep2.error);
            assert!(!rep2.is_live_session);
            assert!(rep2.path_trace.starts_with("open=lan"));
            assert!(rep2.path_trace.ends_with("end=lan"));
            assert!(rep2.probe_supported);
            assert_eq!(rep2.host_name, "DiagHost");
            assert_eq!(rep2.host_target_fps, 60);
            assert_eq!(rep2.host_active_streams, 2);
            assert!(rep2.host_screen_perm_ok);
            assert!(!rep2.host_input_perm_ok);
            assert!(rep2.downlink_mbps > 0.0, "downlink_mbps must be > 0");
            assert!(rep2.rtt_avg_ms >= 1);

            // Ensure Client 1 was NOT disconnected by Client 2's diagnostic probe!
            if let Ok(msg) = c1_status_rx.recv_timeout(Duration::from_millis(250)) {
                assert!(
                    !msg.contains("disconnected"),
                    "Client 1 must NOT be evicted by diagnostic probe: {msg}"
                );
            }

            // 3. Run `openuu_diagnose_active_session` directly on Client 1's live session!
            let (diag1_res_ptr, diag1_res_rx) = leak_ctrl_channel();
            assert_eq!(
                openuu_diagnose_active_session(
                    client1_rt,
                    None,
                    Some(status_sink),
                    diag1_res_ptr,
                ),
                0
            );
            let raw_json1 = diag1_res_rx
                .recv_timeout(Duration::from_secs(10))
                .expect("live session diagnosis must finish");
            let rep1: LinkDiagReport = serde_json::from_str(&raw_json1).expect("valid live report");
            assert!(rep1.ok);
            assert!(rep1.is_live_session);
            assert!(rep1.path_trace.contains("check=lan"));
            assert!(!rep1.path_trace.contains("127.0.0.1"));
            assert!(rep1.downlink_mbps > 0.0);
            assert_eq!(rep1.host_target_fps, 60);

            openuu_disconnect(client1_rt);
            openuu_stop_host(host_rt);
            openuu_runtime_destroy(client2_rt);
            openuu_runtime_destroy(client1_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c1);
            let _ = std::fs::remove_dir_all(&tmp_c2);
        }
    }

    #[test]
    fn ffi_mobile_viewport_phased_scroll_and_app_library_roundtrip() {
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let suffix = uuid::Uuid::new_v4().to_string();
        let tmp_h = std::env::temp_dir().join(format!("openuu-snug-host-{suffix}"));
        let tmp_c = std::env::temp_dir().join(format!("openuu-snug-client-{suffix}"));
        let _ = std::fs::remove_dir_all(&tmp_h);
        let _ = std::fs::remove_dir_all(&tmp_c);

        unsafe {
            let h_dir = CString::new(tmp_h.to_string_lossy().as_ref()).unwrap();
            let c_dir = CString::new(tmp_c.to_string_lossy().as_ref()).unwrap();
            let h_name = CString::new("Snug-Host").unwrap();
            let c_name = CString::new("Snug-Phone").unwrap();

            let host_rt = openuu_runtime_create_with_dir(h_name.as_ptr(), h_dir.as_ptr());
            let client_rt = openuu_runtime_create_with_dir(c_name.as_ptr(), c_dir.as_ptr());
            let (h_ctrl_ptr, h_ctrl_rx) = leak_ctrl_channel();
            let (c_ctrl_ptr, c_ctrl_rx) = leak_ctrl_channel();
            let mut pin_buf = [0 as c_char; 16];
            let port = openuu_start_host(
                host_rt,
                0,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                Some(test_ctrl_cb),
                None,
                None,
                h_ctrl_ptr,
            );
            assert!(port > 0);

            let host_ip = CString::new("127.0.0.1").unwrap();
            let pin_c = CString::new(CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap()).unwrap();
            assert_eq!(
                openuu_connect_client(
                    client_rt,
                    host_ip.as_ptr(),
                    port,
                    pin_c.as_ptr(),
                    Some(test_ctrl_cb),
                    None,
                    None,
                    c_ctrl_ptr,
                ),
                0
            );

            // Wait for initial LinkQuality with peer_os populated
            let mut got_peer_os = false;
            for _ in 0..25 {
                if let Ok(raw) = c_ctrl_rx.recv_timeout(Duration::from_millis(120)) {
                    if let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) {
                        if v["type"] == "link_quality"
                            && v["peer_os"].as_str() == Some(std::env::consts::OS)
                        {
                            got_peer_os = true;
                            break;
                        }
                    }
                }
            }
            assert!(got_peer_os, "client must receive host peer_os in link_quality");

            // Send mobile_viewport, phased scroll, list_apps_req(include_installed=true), and app_action
            let kind_c = CString::new("phone").unwrap();
            let bid_c = CString::new("com.apple.Terminal").unwrap();
            assert_eq!(
                wait_until_send_ok(
                    || openuu_send_mobile_viewport(
                        client_rt,
                        true,
                        393.0,
                        768.0,
                        3.0,
                        540,
                        kind_c.as_ptr(),
                        101,
                        1,
                        true,
                        2,
                        1,
                        true,
                        true,
                        60,
                        false,
                    ),
                    Duration::from_secs(2),
                ),
                0
            );
            assert_eq!(
                openuu_send_scroll_event_phased(
                    client_rt, 101, 120.0, 240.0, 0.25, -14.75, true, 0, 2, 1
                ),
                0
            );
            assert_eq!(openuu_request_app_list_ex(client_rt, true), 0);
            assert_eq!(openuu_send_app_action(client_rt, 1, bid_c.as_ptr(), 777, 101), 0);

            let mut seen_vp = false;
            let mut seen_scroll = false;
            let mut seen_list = false;
            let mut seen_action = false;
            for _ in 0..20 {
                if let Ok(raw) = h_ctrl_rx.recv_timeout(Duration::from_millis(250)) {
                    if let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) {
                        match v["type"].as_str().unwrap_or("") {
                            "mobile_viewport" => {
                                assert_eq!(v["enabled"], true);
                                assert_eq!(v["preferred_base_width"], 540);
                                assert_eq!(v["device_kind"], "phone");
                                assert_eq!(v["target_window_id"], 101);
                                assert_eq!(v["font_zoom_delta"], 1);
                                assert_eq!(v["default_zoom_steps"], 2);
                                assert_eq!(v["height_overflow_policy"], 1);
                                assert_eq!(v["defer_restore_until_disconnect"], true);
                                assert_eq!(v["has_disconnect_grace_override"], true);
                                assert_eq!(v["disconnect_grace_secs"], 60);
                                assert_eq!(v["force_restore_all"], false);
                                seen_vp = true;
                            }
                            "scroll" => {
                                assert_eq!(v["scroll_phase"], 2);
                                assert_eq!(v["momentum_phase"], 1);
                                assert!((v["delta_y"].as_f64().unwrap() + 14.75).abs() < 0.01);
                                seen_scroll = true;
                            }
                            "list_apps_req" => {
                                assert_eq!(v["include_installed"], true);
                                seen_list = true;
                            }
                            "app_action" => {
                                assert_eq!(v["action"], 1);
                                assert_eq!(v["bundle_id"], "com.apple.Terminal");
                                assert_eq!(v["pid"], 777);
                                seen_action = true;
                            }
                            _ => {}
                        }
                    }
                }
                if seen_vp && seen_scroll && seen_list && seen_action {
                    break;
                }
            }
            assert!(seen_vp && seen_scroll && seen_list && seen_action);

            // Host replies with rich AppInfo list
            let apps_json = CString::new(
                r#"[{"bundle_id":"com.apple.Terminal","name":"终端","pid":777,"window_count":1,"icon_png_b64":"","is_installed_only":false,"mru_rank":1,"windows":[{"window_id":101,"title":"zsh","is_minimized":false,"is_fullscreen":false,"location_hint":"主屏"}],"english_name":"Terminal","cannot_quit":false,"zoom_steps":2,"is_zoomable":true},{"bundle_id":"com.apple.Notes","name":"备忘录","pid":0,"window_count":0,"icon_png_b64":"","is_installed_only":true,"english_name":"Notes"}]"#,
            )
            .unwrap();
            assert_eq!(openuu_send_app_list_json(host_rt, apps_json.as_ptr()), 0);

            let mut got_rich_apps = false;
            for _ in 0..15 {
                if let Ok(raw) = c_ctrl_rx.recv_timeout(Duration::from_millis(250)) {
                    if let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw) {
                        if v["type"] == "list_apps_resp" {
                            let arr = v["apps"].as_array().unwrap();
                            assert_eq!(arr.len(), 2);
                            assert_eq!(arr[0]["is_zoomable"], true);
                            assert_eq!(arr[0]["zoom_steps"], 2);
                            assert_eq!(arr[0]["windows"][0]["title"], "zsh");
                            assert_eq!(arr[1]["is_installed_only"], true);
                            assert_eq!(arr[1]["english_name"], "Notes");
                            got_rich_apps = true;
                            break;
                        }
                    }
                }
            }
            assert!(got_rich_apps, "client must receive rich app list response");

            openuu_disconnect(client_rt);
            openuu_stop_host(host_rt);
            openuu_runtime_destroy(client_rt);
            openuu_runtime_destroy(host_rt);
            let _ = std::fs::remove_dir_all(&tmp_h);
            let _ = std::fs::remove_dir_all(&tmp_c);
        }
    }

    #[test]
    fn cold_reconnect_only_shortens_a_recent_matching_relay_dial() {
        let peer = TrustedPeer {
            device_id: String::new(),
            device_name: String::new(),
            cert_fingerprint: String::new(),
            endpoint_id: "known".into(),
            device_code: String::new(),
            last_relay_url: "https://relay.invalid".into(),
            last_ticket: String::new(),
            last_connected_ms: 1000,
            last_tailscale_ip: String::new(),
            last_lan_ip: String::new(),
            inbound_endpoint_id: String::new(),
        };
        assert!(recent_relay_peer(&peer, "known", 1050));
        assert!(!recent_relay_peer(&peer, "another", 1050));
        assert!(!recent_relay_peer(&peer, "known", 900));
        assert!(!recent_relay_peer(&peer, "known", 301_000));
    }

    #[test]
    fn replaced_session_can_no_longer_dispatch_buffered_callbacks() {
        let old = Arc::new(1);
        let slot = Mutex::new(Some(old.clone()));
        let current = Arc::downgrade(&old);
        assert!(is_current_session(&slot, &current));
        let new = Arc::new(1);
        slot.lock().unwrap().replace(new.clone());
        assert!(!is_current_session(&slot, &current));
        assert!(is_current_session(&slot, &Arc::downgrade(&new)));
        slot.lock().unwrap().take();
        assert!(!is_current_session(&slot, &Arc::downgrade(&new)));
    }

    async fn local_iroh_entry() -> SharedIrohEntry {
        crate::transport::init_crypto();
        let external = "203.0.113.1:50123".parse().unwrap();
        let endpoint = iroh::Endpoint::builder(iroh::endpoint::presets::Minimal)
            .clear_ip_transports()
            .bind_addr("127.0.0.1:0")
            .unwrap()
            .relay_mode(iroh::RelayMode::Disabled)
            .portmapper_config(iroh::endpoint::PortmapperConfig::Disabled)
            .external_addr(external)
            .bind()
            .await
            .unwrap();
        let port = endpoint.bound_sockets()[0].port();
        SharedIrohEntry {
            endpoint,
            stun: StunProbeOutcome {
                bound_v4_port: port,
                external_addrs: vec![external],
                observed_v4_ips: vec!["203.0.113.1".parse().unwrap()],
                symmetric_nat: false,
                nat_mapping_delta: None,
                servers_queried: 2,
                servers_responded: 2,
            },
            probe_started: Instant::now(),
            forwarding_hint: None,
            relay_key: RelayBindKey::from_wan(&WanConfig::default()),
            preferred_port: port,
        }
    }

    #[tokio::test]
    async fn ffi_shared_iroh_mapping_rotates_fixed_hint_without_inventing_measurements() {
        let shared = SharedIrohState::new();
        let entry = local_iroh_entry().await;
        let ep = entry.endpoint.clone();
        let old = entry.stun.external_addrs[0];
        let hint = SocketAddr::new("203.113.0.2".parse().unwrap(), entry.preferred_port);
        let id = DeviceIdentity::ephemeral("offline-host").unwrap();
        assert!(ep.addr().ip_addrs().any(|sa| *sa == old));
        assert!(!OpenUUTicket::from_endpoint(&ep, &id, 0)
            .direct_addrs
            .contains(&old));
        *shared.entry.lock().unwrap() = Some(entry);
        shared
            .refresh_external_ip(&ep, "203.0.113.1".parse().unwrap())
            .await;
        assert_eq!(
            shared.cached_stun_outcome().unwrap().external_addrs,
            vec![old]
        );
        let mut watcher = ep.watch_addr();
        shared
            .refresh_external_ip(&ep, "203.113.0.2".parse().unwrap())
            .await;
        assert_eq!(
            shared.cached_stun_outcome().unwrap().nat_type_code(),
            "unknown"
        );
        tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                let current = watcher.get();
                if current.ip_addrs().any(|a| *a == hint) && !current.ip_addrs().any(|a| *a == old)
                {
                    break;
                }
                watcher.updated().await.unwrap();
            }
        })
        .await
        .unwrap();
        assert!(OpenUUTicket::from_endpoint(&ep, &id, 0)
            .direct_addrs
            .contains(&hint));
        ep.close().await;
    }

    #[tokio::test]
    async fn ffi_shared_iroh_mapping_never_advertises_a_random_port_as_forwarded() {
        let mut entry = local_iroh_entry().await;
        entry.preferred_port = 0;
        let old = entry.stun.external_addrs.clone();
        let update = entry.update_public_ip("203.113.0.2".parse().unwrap());
        assert_eq!(update, Some((old, None)));
        assert_eq!(entry.stun.nat_type_code(), "unknown");
        assert!(entry
            .update_public_ip("203.113.0.3".parse().unwrap())
            .is_none());
        entry.endpoint.close().await;
    }

    #[tokio::test]
    async fn ffi_shared_iroh_multi_exit_pool_keeps_stun_when_known_ip_still_observed() {
        let shared = SharedIrohState::new();
        let entry = local_iroh_entry().await;
        let ep = entry.endpoint.clone();
        let old = entry.stun.external_addrs[0];
        *shared.entry.lock().unwrap() = Some(entry);

        // Multi-exit NAT responded on another IP alongside the already-measured exit IP.
        shared
            .refresh_external_ips(
                &ep,
                &[
                    "203.113.0.2".parse().unwrap(),
                    "203.0.113.1".parse().unwrap(),
                ],
            )
            .await;

        let cached = shared.cached_stun_outcome().unwrap();
        assert_eq!(cached.external_addrs, vec![old]);
        assert_eq!(cached.nat_type_code(), "cone");
        ep.close().await;
    }

    #[tokio::test]
    async fn ffi_update_host_diag_state_preserves_measured_nat_when_cached_stun_unknown() {
        let tmp = std::env::temp_dir().join(format!(
            "openuu_host_diag_preserve_{}",
            std::process::id()
        ));
        let _ = std::fs::create_dir_all(&tmp);
        let dir_c = CString::new(tmp.to_string_lossy().as_bytes()).unwrap();
        let name_c = CString::new("HostDiagPreserve").unwrap();
        let rt = unsafe { openuu_runtime_create_with_dir(name_c.as_ptr(), dir_c.as_ptr()) };
        assert!(!rt.is_null());

        unsafe {
            let rt_ref = &*rt;
            let mut entry = local_iroh_entry().await;
            entry.stun = StunProbeOutcome::default();
            *rt_ref.shared_iroh.entry.lock().unwrap() = Some(entry);
            rt_ref.host_diag_state.write().unwrap().host_nat_type = "cone".to_string();

            assert_eq!(openuu_update_host_diag_state(rt, 1, 60, false, true, true), 0);
            assert_eq!(
                rt_ref.host_diag_state.read().unwrap().host_nat_type,
                "cone"
            );

            if let Some(e) = rt_ref.shared_iroh.entry.lock().unwrap().take() {
                e.endpoint.close().await;
            }
            openuu_runtime_destroy(rt);
        }
        let _ = std::fs::remove_dir_all(&tmp);
    }

    #[tokio::test]
    async fn ffi_shared_iroh_expires_only_idle_client_stun_candidates() {
        let shared = Arc::new(SharedIrohState::new());
        let mut entry = local_iroh_entry().await;
        entry.preferred_port = 0;
        let mapped = "203.113.0.2:50123".parse().unwrap();
        let mut watcher = entry.endpoint.watch_addr();
        entry.endpoint.add_external_addr(mapped).await;
        entry.stun.external_addrs.push(mapped);
        tokio::time::timeout(Duration::from_secs(2), async {
            while !watcher.get().ip_addrs().any(|a| *a == mapped) {
                watcher.updated().await.unwrap();
            }
        })
        .await
        .unwrap();
        assert!(entry.can_reuse_idle(&shared));
        entry.probe_started -= IDLE_CLIENT_STUN_MAX_AGE;
        assert!(!entry.can_reuse_idle(&shared));

        let client = SharedIrohClientLease::new(Arc::clone(&shared));
        assert!(entry.can_reuse_idle(&shared));
        drop(client);
        let host = SharedIrohHostLease::new(Arc::clone(&shared));
        assert!(entry.can_reuse_idle(&shared));
        drop(host);
        assert!(!entry.can_reuse_idle(&shared));

        // The extra public address is now independently maintained by Iroh.
        entry.stun.external_addrs.retain(|a| *a != mapped);
        assert!(entry.can_reuse_idle(&shared));
        entry.endpoint.close().await;
    }

    #[tokio::test]
    async fn ffi_shared_iroh_mapping_reuses_active_endpoint_and_retries_failed_idle_probe() {
        let shared = Arc::new(SharedIrohState::new());
        let mut entry = local_iroh_entry().await;
        entry.probe_started -= STUN_REFRESH_INTERVAL;
        assert!(entry.can_reuse_idle(&shared));
        entry.stun.external_addrs.clear();
        assert!(!entry.can_reuse_idle(&shared));
        entry.probe_started = Instant::now();
        assert!(entry.can_reuse_idle(&shared));
        let ep = entry.endpoint.clone();
        let now = Instant::now();
        let before_bind = entry.probe_started - Duration::from_secs(1);
        shared.network_change.send_replace(Some(now));
        assert!(!entry.can_reuse_idle(&shared));
        *shared.entry.lock().unwrap() = Some(entry);
        refresh_or_reset_shared_iroh(&shared, Some(before_bind)).await;
        assert!(
            !ep.is_closed(),
            "a delayed old notification cannot close a fresh bind"
        );
        let lease = SharedIrohClientLease::new(Arc::clone(&shared));
        refresh_or_reset_shared_iroh(&shared, Some(now)).await;
        assert!(!ep.is_closed());
        assert_eq!(
            shared.cached_stun_outcome().unwrap().nat_type_code(),
            "unknown"
        );
        drop(lease);
        refresh_or_reset_shared_iroh(&shared, Some(now)).await;
        assert!(ep.is_closed());
    }

    #[test]
    fn ffi_cloud_config_and_ed25519_verify_and_runtime_relay_auth() {
        use base64::engine::general_purpose::URL_SAFE_NO_PAD;
        use base64::Engine;

        let raw_cfg = openuu_get_cloud_config_json();
        assert!(!raw_cfg.is_null());
        let cfg_str = unsafe { CStr::from_ptr(raw_cfg).to_str().unwrap().to_owned() };
        unsafe { openuu_free_string(raw_cfg) };
        let parsed: serde_json::Value = serde_json::from_str(&cfg_str).unwrap();
        assert!(parsed.get("cloud_url").is_some());
        assert!(parsed.get("cloud_entitlement_pubkey").is_some());

        // Ed25519 sign + verify FFI
        let secret = iroh::SecretKey::from_bytes(&[7u8; 32]);
        let pk_b64 = URL_SAFE_NO_PAD.encode(secret.public().as_bytes());
        let payload_b64 = URL_SAFE_NO_PAD.encode(br#"{"plan":"pro","user_id":"usr_1"}"#);
        let sig = secret.sign(payload_b64.as_bytes());
        let sig_b64 = URL_SAFE_NO_PAD.encode(sig.to_bytes());

        let c_pk = CString::new(pk_b64).unwrap();
        let c_payload = CString::new(payload_b64).unwrap();
        let c_sig = CString::new(sig_b64).unwrap();
        let c_tampered = CString::new("eyJwbGFuIjoicHJvIn0").unwrap();
        let c_bad = CString::new("not-valid-key").unwrap();

        unsafe {
            assert_eq!(openuu_verify_ed25519_b64(c_pk.as_ptr(), c_payload.as_ptr(), c_sig.as_ptr()), 1);
            assert_eq!(openuu_verify_ed25519_b64(c_pk.as_ptr(), c_tampered.as_ptr(), c_sig.as_ptr()), 0);
            assert_eq!(openuu_verify_ed25519_b64(c_bad.as_ptr(), c_payload.as_ptr(), c_sig.as_ptr()), -3);
        }

        // Runtime relay auth hot-update FFI
        let dir = tempfile::tempdir().unwrap();
        let c_name = CString::new("Test Host").unwrap();
        let c_dir = CString::new(dir.path().to_str().unwrap()).unwrap();
        let rt = unsafe { openuu_runtime_create_with_dir(c_name.as_ptr(), c_dir.as_ptr()) };
        assert!(!rt.is_null());
        let auth_json = CString::new(
            r#"{"coord_url":"https://coord.example.test","relay_url":"https://pro-relay.example.test","relay_auth_token":"rt1.abc.def","relay_profile":"pro","direct_domains":["example.test"]}"#,
        )
        .unwrap();
        unsafe {
            assert_eq!(openuu_set_runtime_relay_auth_json(rt, auth_json.as_ptr()), 0);
            let managed_ptr = openuu_get_managed_wan_config_json();
            assert!(!managed_ptr.is_null());
            let managed_str = CStr::from_ptr(managed_ptr).to_str().unwrap();
            let managed_val: serde_json::Value = serde_json::from_str(managed_str).unwrap();
            openuu_free_string(managed_ptr);
            assert!(managed_val.get("is_cloud_managed").is_some());
            assert!(managed_val.get("stun_hosts").and_then(|v| v.as_array()).is_some_and(|a| !a.is_empty()));
            assert!(managed_val.get("releases_page_url").and_then(|v| v.as_str()).is_some_and(|s| s.starts_with("https://")));
            openuu_runtime_destroy(rt);
        }
    }

    #[test]
    fn free_managed_relay_gate_and_progress_protocol() {
        let free_cfg = WanConfig {
            coord_url: String::new(),
            relay_url: String::new(),
            relay_auth_token: String::new(),
            direct_only_no_relay: false,
            enable_public_fallback: false,
            allow_insecure_tls: false,
            ..WanConfig::default()
        };
        let custom_relays = parse_custom_relay_urls("https://selfhosted.example.com");

        // Open-source build (is_cloud_managed = false): NEVER blocked
        assert!(!is_free_blocked_by_managed_relay(false, &free_cfg, false, &[]));
        assert!(!is_free_blocked_by_managed_relay(false, &free_cfg, false, &custom_relays));

        // Cloud-managed build: Free user without override/lease is blocked when no relay exists
        assert!(is_free_blocked_by_managed_relay(true, &free_cfg, false, &[]));
        // Manual self-hosted override unlocks relay
        assert!(!is_free_blocked_by_managed_relay(true, &free_cfg, true, &custom_relays));
        // Pro lease token unlocks relay
        let pro_cfg = WanConfig {
            relay_auth_token: "rlt_pro_lease_token".to_string(),
            ..free_cfg.clone()
        };
        assert!(!is_free_blocked_by_managed_relay(true, &pro_cfg, false, &[]));

        let line = format_progress_status(
            "relay",
            "requires_pro",
            Some("cone"),
            Some("symmetric"),
            "需要 Pro 中继",
        );
        assert_eq!(
            line,
            "progress|stage=relay|state=requires_pro|local_nat=cone|remote_nat=symmetric|detail=需要 Pro 中继"
        );
    }

    #[test]
    fn host_offline_detection_and_requires_pro_guard() {
        // Direct-fail guard only fires when coordinator explicitly reported offline.
        assert!(!should_report_host_offline_after_direct_fail(None));
        assert!(!should_report_host_offline_after_direct_fail(Some(true)));
        assert!(should_report_host_offline_after_direct_fail(Some(false)));

        // Local UDP/STUN failure with host_listening=false must NOT be misclassified as host offline.
        assert!(!is_p2p_host_not_listening_failure(false, "no local UDP/IPv6 punch candidates"));
        assert!(!is_p2p_host_not_listening_failure(false, "coord punch offer rejected"));
        assert!(!is_p2p_host_not_listening_failure(true, "host is not listening for coord punch"));
        assert!(is_p2p_host_not_listening_failure(false, "host is not listening for coord punch"));

        // Pro-gate override fires on explicit offline or host-not-listening punch result.
        assert!(!should_report_host_offline_instead_of_requires_pro(None, false));
        assert!(!should_report_host_offline_instead_of_requires_pro(Some(true), false));
        assert!(should_report_host_offline_instead_of_requires_pro(Some(false), false));
        assert!(should_report_host_offline_instead_of_requires_pro(Some(true), true));
        assert!(should_report_host_offline_instead_of_requires_pro(None, true));
    }

    #[test]
    fn active_lan_probe_checks_reachability_and_fingerprint_without_hello() {
        let rt = shared_tokio_runtime().expect("shared tokio runtime");
        rt.block_on(async {
            let host_id = DeviceIdentity::ephemeral("LAN-Probe-Host").expect("host id");
            let cert_fp = host_id.cert_fingerprint.clone();
            let ep = bind_host_endpoint(&host_id, "127.0.0.1:0".parse().unwrap())
                .expect("bind host endpoint");
            let addr = ep.local_addr().unwrap();

            let accept_task = tokio::spawn({
                let ep = ep.clone();
                let host_id = host_id.clone();
                async move {
                    if let Some(inc) = ep.accept().await {
                        let limiter = PinRateLimiter::default();
                        let res = accept_quinn_incoming_handshake(
                            inc,
                            &host_id,
                            Some("123456"),
                            &limiter,
                        )
                        .await;
                        assert!(
                            matches!(res, Err(crate::error::OpenUUError::PreHandshakeClosed(_))),
                            "expected PreHandshakeClosed on probe"
                        );
                    }
                }
            });

            assert!(probe_lan_host_reachable(addr, Some(&cert_fp), Duration::from_millis(800)).await);
            let _ = tokio::time::timeout(Duration::from_secs(2), accept_task).await;

            // Mismatched fingerprint must be rejected
            let wrong_fp = "00".repeat(32);
            assert!(!probe_lan_host_reachable(addr, Some(&wrong_fp), Duration::from_millis(450)).await);

            // Closed host must return false immediately
            ep.close(0u32.into(), b"done");
            tokio::time::sleep(Duration::from_millis(40)).await;
            assert!(!probe_lan_host_reachable(addr, Some(&cert_fp), Duration::from_millis(450)).await);
        });
    }

    #[test]
    fn collect_lan_probe_candidates_requires_pin_for_unverified_hint() {
        let id = DeviceIdentity::ephemeral("Probe-Filter-Client").expect("client id");
        let q_unpinned = DeviceProbeQuery {
            id: "1".into(),
            target: "123456789".into(),
            pin: String::new(),
            endpoint_id: String::new(),
            mode: ConnectionMode::Dingpin,
            port: 39481,
            peer_hint: String::new(),
            cert_fingerprint: String::new(),
            lan_address: "192.168.1.50".into(),
            lan_port: 39481,
        };
        let (cands, _) = collect_lan_probe_candidates(&q_unpinned, "123456789", "123456789", "", &id, &[]);
        assert!(cands.is_empty(), "unpinned lan_address without mDNS must not be probed");

        let q_pinned = DeviceProbeQuery {
            cert_fingerprint: "ab".repeat(32),
            ..q_unpinned
        };
        let (cands_pinned, _) = collect_lan_probe_candidates(&q_pinned, "123456789", "123456789", "", &id, &[]);
        assert_eq!(cands_pinned.len(), 1);
        assert_eq!(cands_pinned[0].0.to_string(), "192.168.1.50:39481");
    }

    #[test]
    fn cloud_http_and_endpoint_check_run_on_shared_runtime() {
        let bad_req = CString::new("{}").unwrap();
        unsafe {
            let ptr = openuu_cloud_http_request_json(bad_req.as_ptr());
            assert!(!ptr.is_null());
            let s = CStr::from_ptr(ptr).to_str().unwrap().to_string();
            openuu_free_string(ptr);
            assert!(s.contains("\"error\""));
            let rc = openuu_check_network_endpoints(bad_req.as_ptr());
            assert!(rc == -3 || rc != -99);
        }
    }

    #[test]
    fn running_host_rotates_relay_in_place_and_defers_during_active_session() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let _guard = FFI_ENV_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let rt_tokio = shared_tokio_runtime().expect("shared tokio runtime");

        let unregister_count = Arc::new(AtomicUsize::new(0));
        let register_count = Arc::new(AtomicUsize::new(0));
        let unreg_c = Arc::clone(&unregister_count);
        let reg_c = Arc::clone(&register_count);

        let coord_addr = rt_tokio.block_on(async {
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let addr = listener.local_addr().unwrap();
            tokio::spawn(async move {
                loop {
                    let Ok((mut sock, _)) = listener.accept().await else {
                        break;
                    };
                    let unreg_c = Arc::clone(&unreg_c);
                    let reg_c = Arc::clone(&reg_c);
                    tokio::spawn(async move {
                        let mut buf = [0u8; 8192];
                        let n = sock.read(&mut buf).await.unwrap_or(0);
                        let req = String::from_utf8_lossy(&buf[..n]);
                        let first_line = req.lines().next().unwrap_or("");
                        let body = if first_line.contains("/v1/unregister") {
                            unreg_c.fetch_add(1, Ordering::SeqCst);
                            r#"{"ok":true,"offline":true}"#
                        } else if first_line.contains("/v1/register") {
                            reg_c.fetch_add(1, Ordering::SeqCst);
                            r#"{"ok":true,"assigned_code":"","message":"ok"}"#
                        } else {
                            r#"{"ok":true,"offers":[]}"#
                        };
                        let resp = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        );
                        let _ = sock.write_all(resp.as_bytes()).await;
                    });
                }
            });
            addr
        });

        let dir_h = tempfile::tempdir().unwrap();
        let dir_c = tempfile::tempdir().unwrap();
        let c_h_name = CString::new("RotateHost").unwrap();
        let c_c_name = CString::new("RotateClient").unwrap();
        let c_h_dir = CString::new(dir_h.path().to_str().unwrap()).unwrap();
        let c_c_dir = CString::new(dir_c.path().to_str().unwrap()).unwrap();

        unsafe {
            let host_rt = openuu_runtime_create_with_dir(c_h_name.as_ptr(), c_h_dir.as_ptr());
            let client_rt = openuu_runtime_create_with_dir(c_c_name.as_ptr(), c_c_dir.as_ptr());
            assert!(!host_rt.is_null() && !client_rt.is_null());

            {
                let mut guard = (*host_rt).identity.lock().unwrap();
                guard.wan_config.coord_url = format!("http://{coord_addr}");
                guard.wan_config.allow_insecure_tls = true;
            }
            let auth_a = CString::new(
                r#"{"relay_url":"https://relay-a.invalid","relay_auth_token":"tok-a","relay_profile":"pro","direct_domains":["invalid"]}"#,
            )
            .unwrap();
            assert_eq!(openuu_set_runtime_relay_auth_json(host_rt, auth_a.as_ptr()), 0);
            let mut pin_buf = [0 as c_char; 16];
            let port = openuu_start_host_with_modes(
                host_rt,
                0,
                true,
                false,
                pin_buf.as_mut_ptr(),
                pin_buf.len(),
                None,
                None,
                None,
                std::ptr::null_mut(),
            );
            assert!(port > 0);
            let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
            let pin_c = CString::new(pin).unwrap();

            let deadline = Instant::now() + Duration::from_secs(5);
            while Instant::now() < deadline {
                if (*host_rt)
                    .shared_iroh
                    .current_relay_key()
                    .is_some_and(|k| k.relay_url == "https://relay-a.invalid")
                {
                    break;
                }
                std::thread::sleep(Duration::from_millis(25));
            }
            assert_eq!(
                (*host_rt)
                    .shared_iroh
                    .current_relay_key()
                    .map(|k| k.relay_url),
                Some("https://relay-a.invalid".to_string())
            );

            // 1. Idle host rotates relay endpoint in-place with ZERO unregister calls.
            let auth_b = CString::new(
                r#"{"relay_url":"https://relay-b.invalid","relay_auth_token":"tok-b","relay_profile":"pro"}"#,
            )
            .unwrap();
            assert_eq!(openuu_set_runtime_relay_auth_json(host_rt, auth_b.as_ptr()), 0);
            let deadline = Instant::now() + Duration::from_secs(5);
            while Instant::now() < deadline {
                if (*host_rt)
                    .shared_iroh
                    .current_relay_key()
                    .is_some_and(|k| k.relay_url == "https://relay-b.invalid" && k.relay_auth_token == "tok-b")
                {
                    break;
                }
                std::thread::sleep(Duration::from_millis(25));
            }
            assert_eq!(
                (*host_rt)
                    .shared_iroh
                    .current_relay_key()
                    .map(|k| (k.relay_url, k.relay_auth_token)),
                Some(("https://relay-b.invalid".to_string(), "tok-b".to_string()))
            );
            assert!((*host_rt).host_running.load(Ordering::SeqCst));
            assert_eq!(unregister_count.load(Ordering::SeqCst), 0);

            // 2. Connect a client session over loopback LAN.
            let addr_c = CString::new("127.0.0.1").unwrap();
            assert_eq!(
                openuu_connect_client(
                    client_rt,
                    addr_c.as_ptr(),
                    port,
                    pin_c.as_ptr(),
                    None,
                    None,
                    None,
                    std::ptr::null_mut(),
                ),
                0
            );
            let deadline = Instant::now() + Duration::from_secs(5);
            while Instant::now() < deadline {
                if (*host_rt).active_session.has_active() {
                    break;
                }
                std::thread::sleep(Duration::from_millis(25));
            }
            assert!((*host_rt).active_session.has_active(), "host should have active session");

            // 3. Updating relay auth during an active session must DEFER rotation.
            let auth_c = CString::new(
                r#"{"relay_url":"https://relay-c.invalid","relay_auth_token":"tok-c","relay_profile":"pro"}"#,
            )
            .unwrap();
            assert_eq!(openuu_set_runtime_relay_auth_json(host_rt, auth_c.as_ptr()), 0);
            std::thread::sleep(Duration::from_millis(200));
            assert_eq!(
                (*host_rt)
                    .shared_iroh
                    .current_relay_key()
                    .map(|k| k.relay_url),
                Some("https://relay-b.invalid".to_string()),
                "rotation must defer while a client session is active"
            );
            assert!((*host_rt).active_session.has_active());

            // 4. Destroying client runtime directly (without openuu_disconnect) must close active session,
            //    and host must immediately apply the deferred relay rotation with ZERO unregisters!
            openuu_runtime_destroy(client_rt);
            let deadline = Instant::now() + Duration::from_secs(5);
            while Instant::now() < deadline {
                if !(*host_rt).active_session.has_active()
                    && (*host_rt)
                        .shared_iroh
                        .current_relay_key()
                        .is_some_and(|k| k.relay_url == "https://relay-c.invalid" && k.relay_auth_token == "tok-c")
                {
                    break;
                }
                std::thread::sleep(Duration::from_millis(25));
            }
            assert!(!(*host_rt).active_session.has_active(), "runtime_destroy must close active session");
            assert_eq!(
                (*host_rt)
                    .shared_iroh
                    .current_relay_key()
                    .map(|k| (k.relay_url, k.relay_auth_token)),
                Some(("https://relay-c.invalid".to_string(), "tok-c".to_string())),
                "deferred relay rotation must apply once active session ends"
            );
            assert_eq!(unregister_count.load(Ordering::SeqCst), 0);

            openuu_stop_host(host_rt);
            openuu_runtime_destroy(host_rt);
        }
    }
}
