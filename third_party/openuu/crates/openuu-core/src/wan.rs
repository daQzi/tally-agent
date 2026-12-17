use std::borrow::Cow;
use std::collections::HashMap;
use std::error::Error as StdError;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, SocketAddrV4, SocketAddrV6};
use std::str::FromStr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use iroh::endpoint::{presets, BindOpts, QuicTransportConfig, VarInt};
use iroh::tls::CaTlsConfig;
use iroh::{
    Endpoint, EndpointAddr, PublicKey, RelayConfig, RelayMap, RelayMode, RelayUrl, TransportAddr,
};
use noq_proto::congestion::Bbr3Config;
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::pem::PemObject;
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{DigitallySignedStruct, SignatureScheme};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tracing::debug;

use crate::error::{OpenUUError, Result};
use crate::identity::{normalize_device_code, now_epoch_ms, DeviceIdentity, WanConfig};
use crate::transport::init_crypto;

pub const ALPN_OPENUU: &[u8] = b"openuu/1";
pub const TICKET_PREFIX: &str = "openuu://";
pub const DEFAULT_IROH_HOST_PORT: u16 = 39482;
pub const UNIFIED_AUTH_OR_CODE_ERR: &str = "设备代码不存在或访问密码错误";
pub const RATE_LIMIT_ERR: &str = "尝试次数过多，请稍后再试";

include!(concat!(env!("OUT_DIR"), "/custom_ip_ca.rs"));

/// Shared by the native endpoint and the browser-facing WebRTC host.
/// Race independent providers because DNS success doesn't imply UDP reachability.
pub(crate) const STUN_SERVERS: &[&str] = &[
    "stun.chat.bilibili.com:3478",
    "stun.miwifi.com:3478",
    "stun.douyucdn.cn:18000",
    "stun.cloudflare.com:3478",
    "stun.relay.metered.ca:80",
    "stun.sipgate.net:10000",
];
pub(crate) mod retry;
pub(crate) mod stun;
const STUN_MAGIC_COOKIE: u32 = 0x2112_A442;
const MAX_STUN_EXTERNAL_ADDRS: usize = 8;
const MAX_TICKET_IP_ADDRS: usize = 16;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum LinkMode {
    Lan,
    Tailscale,
    WanDirect,
    WanRelay,
}

impl LinkMode {
    pub fn as_str(&self) -> &'static str {
        match self {
            Self::Lan => "lan",
            Self::Tailscale => "tailscale",
            Self::WanDirect => "wan_direct",
            Self::WanRelay => "wan_relay",
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LinkTelemetry {
    pub mode: LinkMode,
    pub rtt_ms: u32,
    pub remote_addr: String,
}

/// Shareable / Coordinator-stored connection ticket bundling EndpointId, legacy relay metadata,
/// and prioritized direct IP addresses (Global Unicast IPv6 -> Public IPv4 -> LAN IP).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OpenUUTicket {
    pub v: u32,
    pub endpoint_id: String,
    #[serde(default)]
    pub device_id: String,
    #[serde(default)]
    pub device_name: String,
    #[serde(default)]
    pub device_code: String,
    #[serde(default)]
    pub relay_urls: Vec<String>,
    #[serde(default)]
    pub direct_addrs: Vec<SocketAddr>,
    #[serde(default)]
    pub lan_quic_port: u16,
    /// Optional SHA-256 fingerprint of Host's TLS certificate so direct QUIC fast-paths
    /// (same-subnet LAN when mDNS is AP-isolated, or direct IPv6/port-forwarded rescue) are MITM-pinned.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub cert_fingerprint: String,
}

impl OpenUUTicket {
    pub fn from_endpoint(
        endpoint: &Endpoint,
        identity: &DeviceIdentity,
        lan_quic_port: u16,
    ) -> Self {
        let ep_addr = endpoint.addr();
        // Record ONLY the endpoint's actual active home relay(s) so clients never dial an
        // unregistered relay URL ahead of the Host's real home relay in `EndpointAddr`'s BTreeSet.
        let mut relay_urls: Vec<String> = ep_addr.relay_urls().map(|r| r.to_string()).collect();
        if relay_urls.is_empty() && !identity.wan_config.direct_only_no_relay {
            relay_urls = parse_custom_relay_urls(&identity.wan_config.relay_url)
                .into_iter()
                .map(|u| u.to_string())
                .collect();
        }

        let mut direct_addrs: Vec<SocketAddr> = ep_addr
            .ip_addrs()
            .copied()
            .filter(|sa| !is_unusable_direct_ip(sa.ip()))
            .collect();
        if lan_quic_port > 0 {
            for ts_ip in local_tailscale_ips() {
                let candidate = SocketAddr::new(ts_ip, lan_quic_port);
                if !direct_addrs.iter().any(|sa| sa.ip() == ts_ip) {
                    direct_addrs.push(candidate);
                }
            }
        }
        // Drop loopback if any non-loopback address exists (keep loopback for pure-local unit tests)
        if direct_addrs.iter().any(|sa| !sa.ip().is_loopback()) {
            direct_addrs.retain(|sa| !sa.ip().is_loopback());
        }
        // Prioritize Global Unicast IPv6, Public IPv4, then physical LAN IPs ahead of VPN virtual interfaces.
        let virtual_ips = collect_virtual_iface_ips();
        sort_direct_addrs(&mut direct_addrs, &virtual_ips);
        direct_addrs.dedup();

        Self {
            v: 1,
            endpoint_id: endpoint.id().to_string(),
            device_id: identity.device_id.clone(),
            device_name: identity.device_name.clone(),
            device_code: identity.device_code.clone(),
            relay_urls,
            direct_addrs,
            lan_quic_port,
            cert_fingerprint: identity.cert_fingerprint.clone(),
        }
    }

    pub fn encode(&self) -> Result<String> {
        let json = serde_json::to_vec(self)
            .map_err(|e| OpenUUError::Wan(format!("ticket serialize failed: {e}")))?;
        Ok(format!("{TICKET_PREFIX}{}", URL_SAFE_NO_PAD.encode(json)))
    }

    pub fn decode(raw: &str) -> Result<Self> {
        let trimmed = raw.trim();
        let body = trimmed
            .strip_prefix(TICKET_PREFIX)
            .unwrap_or(trimmed)
            .trim();
        let bytes = URL_SAFE_NO_PAD
            .decode(body)
            .map_err(|e| OpenUUError::Wan(format!("invalid ticket base64: {e}")))?;
        serde_json::from_slice(&bytes)
            .map_err(|e| OpenUUError::Wan(format!("invalid ticket payload: {e}")))
    }

    /// Two pinned, plain QUIC dials at most. A second temporary IPv6 address
    /// shouldn't crowd out IPv4 on a client without working IPv6. Iroh still
    /// gets the full set of mapped IP:port pairs via `to_endpoint_addr`.
    pub(crate) fn public_quic_candidates(&self, allows: impl Fn(IpAddr) -> bool) -> Vec<SocketAddr> {
        if self.lan_quic_port == 0 {
            return Vec::new();
        }
        let ips = self
            .direct_addrs
            .iter()
            .map(|a| a.ip().to_canonical())
            .filter(|&ip| {
                allows(ip)
                    && !is_lan_or_private_ip(ip)
                    && !is_unusable_direct_ip(ip)
                    && !is_tailscale_ip(ip)
            });
        let Some(first) = ips.clone().min_by_key(|&ip| addr_priority(ip)) else {
            return Vec::new();
        };
        let second = ips
            .filter(|&ip| ip != first)
            .min_by_key(|&ip| (ip.is_ipv4() == first.is_ipv4(), addr_priority(ip)));
        std::iter::once(first)
            .chain(second)
            .map(|ip| SocketAddr::new(ip, self.lan_quic_port))
            .collect()
    }

    pub fn to_endpoint_addr(&self, configured_relays: &[RelayUrl]) -> Result<EndpointAddr> {
        let pk = PublicKey::from_str(&self.endpoint_id)
            .map_err(|e| OpenUUError::Wan(format!("invalid endpoint_id in ticket: {e}")))?;
        // The ticket supplies the peer identity and direct addresses. Relay destinations come
        // from our own configuration, including when an older ticket advertises public relays.
        let mut addrs: Vec<TransportAddr> = configured_relays.iter().cloned().map(TransportAddr::Relay).collect();
        let mut ip_count = 0usize;
        for sa in &self.direct_addrs {
            if !is_unusable_direct_ip(sa.ip()) {
                let t = TransportAddr::Ip(*sa);
                if !addrs.contains(&t) {
                    addrs.push(t);
                    ip_count += 1;
                }
            }
        }
        // Expand predicted strided/sequential symmetric NAT ports on public IPv4 candidates so the dialer
        // also probes predicted ports even when connecting to legacy Hosts or multi-STUN tickets.
        let pub_v4_obs: Vec<SocketAddr> = self
            .direct_addrs
            .iter()
            .copied()
            .filter(|sa| {
                sa.is_ipv4()
                    && !is_lan_or_private_ip(sa.ip())
                    && !is_unusable_direct_ip(sa.ip())
            })
            .collect();
        if pub_v4_obs.len() >= 2
            && ip_count < MAX_TICKET_IP_ADDRS
            && pub_v4_obs.iter().all(|addr| addr.ip() == pub_v4_obs[0].ip())
        {
            let (_, predicted) = predict_symmetric_nat_ports_from_addrs(&pub_v4_obs, 4);
            for sa in predicted {
                if ip_count >= MAX_TICKET_IP_ADDRS {
                    break;
                }
                let t = TransportAddr::Ip(sa);
                if !addrs.contains(&t) {
                    addrs.push(t);
                    ip_count += 1;
                }
            }
        }
        Ok(EndpointAddr::from_parts(pk, addrs))
    }
}

pub fn is_tailscale_ipv4(v4: Ipv4Addr) -> bool {
    let o = v4.octets();
    o[0] == 100 && (o[1] & 0b1100_0000) == 64
}

pub fn is_tailscale_ipv6(v6: Ipv6Addr) -> bool {
    let seg = v6.segments();
    seg[0] == 0xfd7a && seg[1] == 0x115c && seg[2] == 0xa1e0
}

pub fn is_tailscale_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_tailscale_ipv4(v4),
        IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                is_tailscale_ipv4(v4)
            } else {
                is_tailscale_ipv6(v6)
            }
        }
    }
}

pub fn local_tailscale_ips() -> Vec<IpAddr> {
    let mut v4s = Vec::new();
    let mut v6s = Vec::new();
    if let Ok(ifaces) = if_addrs::get_if_addrs() {
        for iface in ifaces {
            if !is_tailscale_interface(&iface.name) {
                continue;
            }
            let ip = iface.ip();
            if is_tailscale_ip(ip) {
                match ip {
                    IpAddr::V4(_) if !v4s.contains(&ip) => v4s.push(ip),
                    IpAddr::V6(_) if !v6s.contains(&ip) => v6s.push(ip),
                    _ => {}
                }
            }
        }
    }
    v4s.extend(v6s);
    v4s
}

fn is_tailscale_interface(name: &str) -> bool {
    let name = name.to_ascii_lowercase();
    name.starts_with("tailscale")
        || (!cfg!(target_os = "windows") && (name.starts_with("utun") || name.starts_with("tun")))
}

/// Discovers the local host/client's primary outbound Global Unicast IPv6 address via kernel route
/// lookup (falling back to interface enumeration while skipping TUN/Clash virtual interfaces).
pub fn detect_primary_outbound_ipv6() -> Option<Ipv6Addr> {
    for target in ["[2400:3200::1]:53", "[2606:4700:4700::1111]:53"] {
        if let Ok(sock) = std::net::UdpSocket::bind("[::]:0") {
            if sock.connect(target).is_ok() {
                if let Ok(SocketAddr::V6(local)) = sock.local_addr() {
                    let ip = *local.ip();
                    if addr_priority(IpAddr::V6(ip)) == 0 {
                        return Some(ip);
                    }
                }
            }
        }
    }
    if let Ok(ifaces) = if_addrs::get_if_addrs() {
        for iface in ifaces {
            if iface.is_loopback() || is_virtual_interface_name(&iface.name) {
                continue;
            }
            if let IpAddr::V6(v6) = iface.ip() {
                if addr_priority(IpAddr::V6(v6)) == 0 {
                    return Some(v6);
                }
            }
        }
    }
    None
}

/// Returns true for non-routable / virtual TUN Fake-IP / documentation addresses that should never
/// be advertised or probed as direct P2P candidates (e.g. Clash/Mihomo/Surge/Sing-box `198.18.0.0/15`,
/// `fdfe:dcba:9876::/48`, link-local, unspecified, reserved).
pub fn is_unusable_direct_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            let o = v4.octets();
            v4.is_unspecified()
                || v4.is_link_local()
                || v4.is_broadcast()
                || v4.is_multicast()
                || o[0] == 0
                || o[0] >= 240
                || (o[0] == 198 && (o[1] == 18 || o[1] == 19)) // RFC 2544 / TUN Fake-IP (198.18.0.0/15)
                || (o[0] == 192 && o[1] == 0 && o[2] == 2) // TEST-NET-1
                || (o[0] == 198 && o[1] == 51 && o[2] == 100) // TEST-NET-2
                || (o[0] == 203 && o[1] == 0 && o[2] == 113) // TEST-NET-3
        }
        IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                return is_unusable_direct_ip(IpAddr::V4(v4));
            }
            if is_tailscale_ipv6(v6) {
                return false;
            }
            let seg = v6.segments();
            v6.is_unspecified()
                || v6.is_unicast_link_local()
                || v6.is_multicast()
                || (seg[0] == 0x2001 && seg[1] == 0x0db8) // RFC 3849 Documentation
                || (seg[0] == 0x0100 && seg[1] == 0 && seg[2] == 0 && seg[3] == 0) // RFC 6666 Discard
                || (seg[0] == 0xfdfe && seg[1] == 0xdcba && seg[2] == 0x9876) // Clash/Mihomo/Sing-box TUN IPv6
                || (seg[0] & 0xfe00) == 0xfc00 // Unique Local IPv6 (VPN/TUN/Docker ULA, never WAN-routable)
        }
    }
}

/// Rank IP addresses for China / global connectivity:
/// 0 = Genuine Global Unicast IPv6 (2000::/3, fastest direct path across CGNAT ISPs in Mainland China)
/// 1 = Tailscale zero-config encrypted overlay (`100.64.0.0/10` or `fd7a:115c:a1e0::/48`)
/// 2 = Public Unicast IPv4
/// 3 = Private RFC1918 LAN IPv4 (192.168/16, 10/8, 172.16/12)
/// 4 = Deprecated 6to4 / Teredo / Other
/// 5 = Loopback / Unusable
fn addr_priority(ip: IpAddr) -> u8 {
    if is_unusable_direct_ip(ip) {
        return 5;
    }
    if is_tailscale_ip(ip) {
        return 1;
    }
    match ip {
        IpAddr::V6(v6) => {
            let seg = v6.segments();
            if v6.is_loopback() || v6.is_unicast_link_local() || v6.is_unspecified() {
                5
            } else if (seg[0] & 0xe000) == 0x2000
                && seg[0] != 0x2002
                && !(seg[0] == 0x2001 && seg[1] == 0x0000)
            {
                // Native Global Unicast IPv6 (e.g. 240e::/20, 2408::/20, 2409::/20)
                0
            } else {
                4
            }
        }
        IpAddr::V4(v4) => {
            if v4.is_loopback() || v4.is_link_local() || v4.is_unspecified() {
                5
            } else if v4.is_private() {
                // RFC1918 physical LAN
                3
            } else {
                2
            }
        }
    }
}

pub fn is_lan_or_private_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            let o = v4.octets();
            v4.is_private()
                || v4.is_loopback()
                || v4.is_link_local()
                || (o[0] == 169 && o[1] == 254)
                || (o[0] == 198 && (o[1] == 18 || o[1] == 19))
        }
        IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                return is_lan_or_private_ip(IpAddr::V4(v4));
            }
            v6.is_loopback()
                || v6.is_unicast_link_local()
                || (v6.segments()[0] & 0xfe00) == 0xfc00
        }
    }
}

pub(crate) fn is_virtual_interface_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    lower.starts_with("utun")
        || lower.starts_with("tun")
        || lower.starts_with("tap")
        || lower.starts_with("ppp")
        || lower.starts_with("wg")
        || lower.starts_with("ipsec")
        || lower.starts_with("docker")
        || lower.starts_with("veth")
        || lower.starts_with("bridge")
        || lower.starts_with("awdl")
        || lower.starts_with("llw")
        || lower.starts_with("vmnet")
}

fn collect_virtual_iface_ips() -> Vec<IpAddr> {
    let mut out = Vec::new();
    if let Ok(ifaces) = if_addrs::get_if_addrs() {
        for iface in ifaces {
            if is_virtual_interface_name(&iface.name) {
                let ip = iface.ip();
                // Keep Tailscale `utun`/`tun` overlay IPs prioritized ahead of arbitrary VPN TUN IPs.
                if is_tailscale_ip(ip) {
                    continue;
                }
                if !out.contains(&ip) {
                    out.push(ip);
                }
            }
        }
    }
    out
}

pub(crate) fn sort_direct_addrs(addrs: &mut Vec<SocketAddr>, virtual_ips: &[IpAddr]) {
    addrs.sort_by_key(|sa| (addr_priority(sa.ip()), u8::from(virtual_ips.contains(&sa.ip()))));
}

/// Returns local non-loopback private IPv4 addresses on this machine (used to check whether a
/// remote ticket's RFC1918 LAN IP sits on the exact same `/24` subnet when mDNS is AP-isolated,
/// and to bind Host LAN UDP sockets for direct WebRTC P2P).
///
/// Combines a fast routing-table probe (to put the default-route LAN IP first) with direct OS
/// interface enumeration via `if-addrs` so TUN VPNs / Clash / Surge fake-IP routes never hide
/// the real physical LAN interface.
pub fn local_private_ipv4s() -> Vec<Ipv4Addr> {
    let mut out = Vec::new();
    // 1. Fast UDP routing-table probe so the active default LAN IP stays prioritized first
    for target in ["192.168.1.1:80", "10.0.0.1:80", "172.16.0.1:80", "223.5.5.5:53"] {
        if let Ok(sock) = std::net::UdpSocket::bind("0.0.0.0:0") {
            if sock.connect(target).is_ok() {
                if let Ok(SocketAddr::V4(local)) = sock.local_addr() {
                    let ip = *local.ip();
                    if ip.is_private() && !is_unusable_direct_ip(IpAddr::V4(ip)) && !out.contains(&ip) {
                        out.push(ip);
                    }
                }
            }
        }
    }
    // 2. Direct OS interface enumeration (resilient to TUN proxy default routes like 198.18.x.x)
    if let Ok(ifaces) = if_addrs::get_if_addrs() {
        let mut secondary = Vec::new();
        for iface in ifaces {
            if iface.is_loopback() {
                continue;
            }
            if let IpAddr::V4(ip) = iface.ip() {
                if !ip.is_private() || is_unusable_direct_ip(IpAddr::V4(ip)) || out.contains(&ip) {
                    continue;
                }
                if is_virtual_interface_name(&iface.name) {
                    if !secondary.contains(&ip) {
                        secondary.push(ip);
                    }
                } else {
                    out.push(ip);
                }
            }
        }
        for ip in secondary {
            if !out.contains(&ip) {
                out.push(ip);
            }
        }
    }
    out
}

pub fn shares_ipv4_lan_subnet(a: Ipv4Addr, b: Ipv4Addr) -> bool {
    if !a.is_private() || !b.is_private() {
        return false;
    }
    let oa = a.octets();
    let ob = b.octets();
    oa[0] == ob[0] && oa[1] == ob[1] && oa[2] == ob[2]
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct LocalNetEnvSnapshot {
    pub has_global_ipv6: bool,
    pub tun_detected: bool,
    pub tun_interface: String,
    pub proxy_detected: bool,
    pub proxy_detail: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct TicketCandidateAnalysis {
    pub has_global_ipv6: bool,
    pub has_public_ipv4: bool,
    pub nat_type_hint: String,
}

impl OpenUUTicket {
    /// Inspects advertised `direct_addrs` in a remote Host's `OpenUUTicket` to infer its IPv6
    /// availability, public IPv4 STUN mapping presence, and router NAT symmetry (works even when
    /// diagnosing older Hosts that predate `DiagProbeResponse.host_nat_type`).
    pub fn analyze_candidates(&self) -> TicketCandidateAnalysis {
        let mut has_global_ipv6 = false;
        let mut pub_v4s: Vec<SocketAddr> = Vec::new();
        for &sa in &self.direct_addrs {
            match addr_priority(sa.ip()) {
                0 => has_global_ipv6 = true,
                2 => {
                    if !pub_v4s.contains(&sa) {
                        pub_v4s.push(sa);
                    }
                }
                _ => {}
            }
        }
        let has_public_ipv4 = !pub_v4s.is_empty();
        let expected_iroh_port = if self.lan_quic_port > 0 && self.lan_quic_port < u16::MAX {
            self.lan_quic_port + 1
        } else {
            DEFAULT_IROH_HOST_PORT
        };
        let nat_type_hint = if pub_v4s.is_empty() {
            "unknown".to_string()
        } else if pub_v4s.iter().any(|addr| addr.ip() != pub_v4s[0].ip()) {
            "multi_exit".to_string()
        } else if pub_v4s.len() >= 3
            || (pub_v4s.len() == 2
                && pub_v4s
                    .iter()
                    .all(|sa| sa.port() != expected_iroh_port && sa.port() != DEFAULT_IROH_HOST_PORT))
        {
            "symmetric".to_string()
        } else {
            "cone".to_string()
        };
        TicketCandidateAnalysis {
            has_global_ipv6,
            has_public_ipv4,
            nat_type_hint,
        }
    }
}

fn detect_local_proxy_listener() -> Option<String> {
    for key in [
        "HTTPS_PROXY",
        "https_proxy",
        "ALL_PROXY",
        "all_proxy",
        "HTTP_PROXY",
        "http_proxy",
    ] {
        if let Ok(val) = std::env::var(key) {
            let trimmed = val.trim();
            if !trimmed.is_empty() {
                return Some(format!("{key}={trimmed}"));
            }
        }
    }

    const COMMON_LOCAL_PROXIES: &[(u16, &str)] = &[
        (7897, "Clash Verge / Mihomo"),
        (7890, "Clash / Mihomo"),
        (6152, "Surge"),
        (10808, "v2rayN / Xray"),
        (10809, "v2rayN HTTP"),
        (2080, "Sing-box / NekoBox"),
        (1087, "V2Ray / Shadowsocks"),
    ];
    for &(port, label) in COMMON_LOCAL_PROXIES {
        let addr = SocketAddr::from(([127, 0, 0, 1], port));
        if std::net::TcpStream::connect_timeout(&addr, Duration::from_millis(8)).is_ok() {
            return Some(format!("{label} (127.0.0.1:{port})"));
        }
    }
    None
}

/// Inspects local OS network interfaces and local proxy listeners to determine whether native
/// Global Unicast IPv6 is available and whether an active VPN / TUN virtual proxy adapter or
/// local system proxy client (Clash / Surge / Sing-box / v2rayN) is active.
pub fn detect_local_network_env() -> LocalNetEnvSnapshot {
    let mut snap = LocalNetEnvSnapshot::default();
    if let Some(proxy) = detect_local_proxy_listener() {
        snap.proxy_detected = true;
        snap.proxy_detail = proxy;
    }
    let Ok(ifaces) = if_addrs::get_if_addrs() else {
        return snap;
    };
    for iface in ifaces {
        if iface.is_loopback() {
            continue;
        }
        let name_raw = iface.name.trim();
        let name = name_raw.to_ascii_lowercase();
        let is_tun_name = name.starts_with("utun")
            || name.starts_with("tun")
            || name.starts_with("tap")
            || name.starts_with("wintun")
            || name.contains("clash")
            || name.contains("mihomo")
            || name.contains("sing-box")
            || name.contains("singtun")
            || name.contains("surge")
            || name.contains("wireguard")
            || name.starts_with("wg");

        match iface.ip() {
            IpAddr::V4(v4) => {
                if v4.is_loopback() || v4.is_unspecified() || v4.is_link_local() {
                    continue;
                }
                let o = v4.octets();
                let is_fake_ip_range = o[0] == 198 && (o[1] == 18 || o[1] == 19);
                // Note: macOS system `utun0..3` (iCloud/IDS) only carry `fe80::` link-local IPv6;
                // an IPv4 address on a `utun`/`tun`/`wintun` adapter indicates an active VPN/TUN tunnel.
                if is_fake_ip_range || is_tun_name {
                    snap.tun_detected = true;
                    if snap.tun_interface.is_empty() || is_fake_ip_range {
                        snap.tun_interface = format!("{name_raw} ({v4})");
                    }
                }
            }
            IpAddr::V6(v6) => {
                let seg = v6.segments();
                let is_clash_v6 = seg[0] == 0xfdfe && seg[1] == 0xdcba && seg[2] == 0x9876;
                if is_clash_v6 {
                    snap.tun_detected = true;
                    if snap.tun_interface.is_empty() {
                        snap.tun_interface = format!("{name_raw} ({v6})");
                    }
                } else if !is_tun_name && addr_priority(IpAddr::V6(v6)) == 0 {
                    snap.has_global_ipv6 = true;
                }
            }
        }
    }
    snap
}

pub fn parse_custom_relay_urls(raw: &str) -> Vec<RelayUrl> {
    raw.split(|c: char| c == ',' || c == ';' || c.is_whitespace())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .filter_map(|s| RelayUrl::from_str(s).ok())
        .collect()
}

// ============================================================================
// RFC 5389 Multi-Server STUN Pre-Prober (Restores IPv4 Hole-Punching on CF Tunnel Relays)
// ============================================================================

#[derive(Debug, Clone, Default)]
pub struct StunProbeOutcome {
    pub bound_v4_port: u16,
    pub external_addrs: Vec<SocketAddr>,
    pub observed_v4_ips: Vec<Ipv4Addr>,
    pub symmetric_nat: bool,
    pub nat_mapping_delta: Option<i32>,
    /// Distinct destination IPs. An alias or a predicted port is not a measurement.
    pub servers_queried: usize,
    pub servers_responded: usize,
}

/// Inspects chronological/multiple public IPv4 NAT mapping observations and predicts additional
/// ports when a sequential or strided symmetric NAT allocator (`1 <= |delta| <= 8`) is detected.
pub(crate) fn predict_symmetric_nat_ports_from_addrs(
    raw_obs: &[SocketAddr],
    forward_steps: usize,
) -> (Option<i32>, Vec<SocketAddr>) {
    let Some(&anchor) = raw_obs.first() else {
        return (None, Vec::new());
    };
    let IpAddr::V4(pub_v4) = anchor.ip() else {
        return (None, Vec::new());
    };
    let mut same_ip_ports: Vec<u16> = Vec::new();
    for sa in raw_obs {
        if sa.ip() == IpAddr::V4(pub_v4) && !same_ip_ports.contains(&sa.port()) {
            same_ip_ports.push(sa.port());
        }
    }
    if same_ip_ports.len() < 2 {
        return (None, Vec::new());
    }

    // Check chronological delta first; fall back to sorted adjacent stride if STUN UDP replies arrived out of order
    let mut step: Option<i32> = None;
    let mut base_first = same_ip_ports[0];
    let mut base_last = *same_ip_ports.last().unwrap();

    if same_ip_ports.len() >= 3 {
        let d0 = same_ip_ports[1] as i32 - same_ip_ports[0] as i32;
        let d1 = same_ip_ports[2] as i32 - same_ip_ports[1] as i32;
        if d0 == d1 && (1..=8).contains(&d0.abs()) {
            step = Some(d0);
        }
    }
    if step.is_none() && same_ip_ports.len() == 2 {
        let d = same_ip_ports[1] as i32 - same_ip_ports[0] as i32;
        if (1..=8).contains(&d.abs()) {
            step = Some(d);
        }
    }
    if step.is_none() {
        let mut sorted = same_ip_ports.clone();
        sorted.sort_unstable();
        for pair in sorted.windows(2) {
            let d = pair[1] as i32 - pair[0] as i32;
            if (1..=8).contains(&d) {
                step = Some(d);
                base_first = pair[0];
                base_last = pair[1];
                break;
            }
        }
    }

    let Some(delta) = step else {
        return (None, Vec::new());
    };

    let mut predicted = Vec::new();
    for k in 1..=forward_steps {
        let cand = base_last as i32 + delta * (k as i32);
        if (1024..=65534).contains(&cand) {
            let sa = SocketAddr::new(IpAddr::V4(pub_v4), cand as u16);
            if !raw_obs.contains(&sa) && !predicted.contains(&sa) {
                predicted.push(sa);
            }
        }
    }
    let back = base_first as i32 - delta;
    if (1024..=65534).contains(&back) {
        let sa = SocketAddr::new(IpAddr::V4(pub_v4), back as u16);
        if !raw_obs.contains(&sa) && !predicted.contains(&sa) {
            predicted.push(sa);
        }
    }
    (Some(delta), predicted)
}

#[cfg(test)]
pub(crate) fn build_stun_external_addrs(
    observations: &[(IpAddr, SocketAddr)],
) -> (Vec<SocketAddr>, bool, Option<i32>) {
    let mut external_addrs = Vec::new();
    let mut symmetric_nat = false;
    let mut nat_mapping_delta = None;

    let Some(&(_, first)) = observations.first() else {
        return (external_addrs, symmetric_nat, nat_mapping_delta);
    };
    external_addrs.push(first);

    let obs_addrs: Vec<SocketAddr> = observations.iter().map(|(_, sa)| *sa).collect();
    for &sa in &obs_addrs[1..] {
        if sa != first {
            symmetric_nat = true;
        }
        if !external_addrs.contains(&sa) && external_addrs.len() < MAX_STUN_EXTERNAL_ADDRS {
            external_addrs.push(sa);
        }
    }

    if symmetric_nat {
        let (delta, predicted) = predict_symmetric_nat_ports_from_addrs(&obs_addrs, 4);
        nat_mapping_delta = delta;
        for pred_sa in predicted {
            if external_addrs.len() >= MAX_STUN_EXTERNAL_ADDRS {
                break;
            }
            if !external_addrs.contains(&pred_sa) {
                external_addrs.push(pred_sa);
            }
        }
    }

    (external_addrs, symmetric_nat, nat_mapping_delta)
}

impl StunProbeOutcome {
    pub(crate) fn from_mappings(
        servers_queried: usize,
        mappings: impl IntoIterator<Item = SocketAddr>,
    ) -> Self {
        let mut outcome = Self {
            servers_queried,
            ..Self::default()
        };
        for addr in mappings {
            let IpAddr::V4(ip) = addr.ip() else { continue };
            if addr.port() == 0 || addr_priority(addr.ip()) != 2 {
                continue;
            }
            outcome.servers_responded += 1;
            if !outcome.observed_v4_ips.contains(&ip) {
                outcome.observed_v4_ips.push(ip);
            }
            if outcome.external_addrs.len() < MAX_STUN_EXTERNAL_ADDRS
                && !outcome.external_addrs.contains(&addr)
            {
                outcome.external_addrs.push(addr);
            }
        }
        outcome.symmetric_nat = outcome.observed_v4_ips.len() == 1 && outcome.external_addrs.len() > 1;
        outcome
    }

    pub(crate) fn advertised_addrs(
        &self,
        preferred_port: u16,
    ) -> impl Iterator<Item = SocketAddr> + '_ {
        let fixed_port_fallback = self
            .external_addrs
            .first()
            .filter(|first| {
                self.symmetric_nat
                    && preferred_port != 0
                    && self.bound_v4_port == preferred_port
                    && self.external_addrs.iter().all(|addr| addr.ip() == first.ip())
            })
            .map(|first| SocketAddr::new(first.ip(), preferred_port))
            .filter(|addr| !self.external_addrs.contains(addr));
        let stun_addr_limit = MAX_STUN_EXTERNAL_ADDRS - usize::from(fixed_port_fallback.is_some());
        self.external_addrs
            .iter()
            .copied()
            .take(stun_addr_limit)
            .chain(fixed_port_fallback)
    }

    pub fn nat_type_code(&self) -> &'static str {
        // A DNS failure tells us nothing about UDP. One valid mapping is
        // useful for dialing but cannot establish whether the port varies.
        match self.servers_responded {
            0 if self.servers_queried >= 2 => "udp_blocked",
            0 | 1 => "unknown",
            _ if self.observed_v4_ips.len() > 1 => "multi_exit",
            _ if self.symmetric_nat => "symmetric",
            _ => "cone",
        }
    }
}

pub(crate) fn build_stun_binding_request(tx_id: &[u8; 12]) -> [u8; 20] {
    let mut buf = [0u8; 20];
    // Binding Request = 0x0001, Length = 0x0000
    buf[0] = 0x00;
    buf[1] = 0x01;
    buf[4..8].copy_from_slice(&STUN_MAGIC_COOKIE.to_be_bytes());
    buf[8..20].copy_from_slice(tx_id);
    buf
}

pub(crate) fn parse_stun_binding_response(
    pkt: &[u8],
    expected_tx_id: &[u8; 12],
) -> Option<SocketAddr> {
    if pkt.len() < 20 {
        return None;
    }
    let msg_type = u16::from_be_bytes([pkt[0], pkt[1]]);
    let msg_len = u16::from_be_bytes([pkt[2], pkt[3]]) as usize;
    let cookie = u32::from_be_bytes([pkt[4], pkt[5], pkt[6], pkt[7]]);
    if msg_type != 0x0101 || cookie != STUN_MAGIC_COOKIE || pkt.len() < 20 + msg_len {
        return None;
    }
    if &pkt[8..20] != expected_tx_id {
        return None;
    }

    let cookie_bytes = STUN_MAGIC_COOKIE.to_be_bytes();
    let mut xor_mapped: Option<SocketAddr> = None;
    let mut plain_mapped: Option<SocketAddr> = None;

    let mut off = 20usize;
    let end = 20 + msg_len;
    while off + 4 <= end {
        let attr_type = u16::from_be_bytes([pkt[off], pkt[off + 1]]);
        let attr_len = u16::from_be_bytes([pkt[off + 2], pkt[off + 3]]) as usize;
        off += 4;
        if off + attr_len > end {
            break;
        }
        let val = &pkt[off..off + attr_len];
        // 0x0020 = RFC 5389 XOR-MAPPED-ADDRESS, 0x8020 = legacy draft XOR-MAPPED-ADDRESS (used by some CN STUN servers)
        if (attr_type == 0x0020 || attr_type == 0x8020) && attr_len >= 8 {
            let family = val[1];
            let port = u16::from_be_bytes([val[2], val[3]]) ^ 0x2112;
            if family == 0x01 {
                let ip = Ipv4Addr::new(
                    val[4] ^ cookie_bytes[0],
                    val[5] ^ cookie_bytes[1],
                    val[6] ^ cookie_bytes[2],
                    val[7] ^ cookie_bytes[3],
                );
                xor_mapped = Some(SocketAddr::V4(SocketAddrV4::new(ip, port)));
            } else if family == 0x02 && attr_len >= 20 {
                let mut raw = [0u8; 16];
                for i in 0..4 {
                    raw[i] = val[4 + i] ^ cookie_bytes[i];
                }
                for i in 0..12 {
                    raw[4 + i] = val[8 + i] ^ expected_tx_id[i];
                }
                xor_mapped = Some(SocketAddr::V6(SocketAddrV6::new(
                    Ipv6Addr::from(raw),
                    port,
                    0,
                    0,
                )));
            }
        } else if attr_type == 0x0001 && attr_len >= 8 {
            let family = val[1];
            let port = u16::from_be_bytes([val[2], val[3]]);
            if family == 0x01 {
                let ip = Ipv4Addr::new(val[4], val[5], val[6], val[7]);
                plain_mapped = Some(SocketAddr::V4(SocketAddrV4::new(ip, port)));
            } else if family == 0x02 && attr_len >= 20 {
                let mut raw = [0u8; 16];
                raw.copy_from_slice(&val[4..20]);
                plain_mapped = Some(SocketAddr::V6(SocketAddrV6::new(
                    Ipv6Addr::from(raw),
                    port,
                    0,
                    0,
                )));
            }
        }
        off += (attr_len + 3) & !3;
    }

    xor_mapped.or(plain_mapped)
}

/// Binds an IPv4 UDP socket on `preferred_v4_port` (falling back to an OS-assigned port if busy),
/// concurrently queries multiple domestic + global STUN servers to discover the router's external
/// `IPv4:Port` mapping and NAT symmetry, and immediately closes the socket so `iroh`
/// can bind the exact same local UDP port and reuse the live NAT mapping.
pub async fn probe_stun_nat_mapping(preferred_v4_port: u16) -> StunProbeOutcome {
    probe_stun_with_grace(preferred_v4_port, stun::DIAL_GRACE).await
}

// Link Check runs alongside bandwidth probes. Allow a slower second provider
// to confirm the mapping here without delaying interactive connection setup.
pub(crate) async fn diagnose_nat_type() -> &'static str {
    probe_stun_with_grace(0, Duration::from_millis(220))
        .await
        .nat_type_code()
}

async fn probe_stun_with_grace(preferred_v4_port: u16, grace: Duration) -> StunProbeOutcome {
    let sock = if preferred_v4_port != 0 {
        match tokio::net::UdpSocket::bind(SocketAddrV4::new(
            Ipv4Addr::UNSPECIFIED,
            preferred_v4_port,
        ))
        .await
        {
            Ok(s) => s,
            Err(_) => match tokio::net::UdpSocket::bind("0.0.0.0:0").await {
                Ok(s) => s,
                Err(_) => return StunProbeOutcome::default(),
            },
        }
    } else {
        match tokio::net::UdpSocket::bind("0.0.0.0:0").await {
            Ok(s) => s,
            Err(_) => return StunProbeOutcome::default(),
        }
    };

    let bound_v4_port = sock.local_addr().map(|a| a.port()).unwrap_or(0);
    if bound_v4_port == 0 {
        return StunProbeOutcome::default();
    }

    let result = stun::probe(&sock, grace).await;

    // Release the socket BEFORE returning so `iroh` can immediately bind `0.0.0.0:bound_v4_port`.
    drop(sock);

    let observations = &result.samples;
    let mut outcome = StunProbeOutcome::from_mappings(
        result.queried,
        observations.iter().map(|sample| sample.addr),
    );
    outcome.bound_v4_port = bound_v4_port;
    if outcome.symmetric_nat {
        if let [first, other, ..] = observations.as_slice() {
            if preferred_v4_port == bound_v4_port && preferred_v4_port != 0 {
                let static_fwd = SocketAddr::new(first.addr.ip(), bound_v4_port);
                if !outcome.external_addrs.contains(&static_fwd) {
                    outcome.external_addrs.push(static_fwd);
                }
            }
            if let Some(predicted) = stun::predict_adjacent_port(first, other) {
                let (earlier, later) = if first.sequence < other.sequence {
                    (first.addr, other.addr)
                } else {
                    (other.addr, first.addr)
                };
                outcome.nat_mapping_delta = Some(i32::from(later.port()) - i32::from(earlier.port()));
                if !outcome.external_addrs.contains(&predicted) {
                    outcome.external_addrs.push(predicted);
                }
            }
        }
    }

    debug!(
        bound_v4_port,
        servers_queried = outcome.servers_queried,
        servers_responded = outcome.servers_responded,
        exit_count = outcome.observed_v4_ips.len(),
        nat_type = outcome.nat_type_code(),
        "STUN pre-probe completed"
    );

    outcome
}

/// Ephemeral multi-server STUN check used by long-running Hosts to observe active public exit IPv4
/// pools and refresh NAT classification without disturbing the bound `iroh` UDP socket.
pub async fn probe_ephemeral_stun() -> StunProbeOutcome {
    probe_stun_with_grace(0, Duration::from_millis(220)).await
}

/// Lightweight ephemeral STUN check used by long-running Hosts to detect ISP PPPoE public IPv4 changes
/// without disturbing the active `iroh` UDP socket.
pub async fn probe_public_ipv4_ephemeral() -> Option<Ipv4Addr> {
    let res = probe_stun_with_grace(0, Duration::ZERO).await;
    res.external_addrs.into_iter().find_map(|sa| match sa.ip() {
        IpAddr::V4(v4) => Some(v4),
        IpAddr::V6(_) => None,
    })
}

fn pick_available_v6_port(preferred: u16) -> u16 {
    if preferred == 0 {
        return 0;
    }
    let Ok(sock) = socket2::Socket::new(
        socket2::Domain::IPV6,
        socket2::Type::DGRAM,
        Some(socket2::Protocol::UDP),
    ) else {
        return 0;
    };
    let _ = sock.set_only_v6(true);
    let addr = SocketAddr::V6(SocketAddrV6::new(Ipv6Addr::UNSPECIFIED, preferred, 0, 0));
    if sock.bind(&addr.into()).is_ok() {
        preferred
    } else {
        0
    }
}

pub(crate) fn is_cloudflare_no_qad_relay(
    url: &RelayUrl,
    headers: Option<&reqwest::header::HeaderMap>,
) -> bool {
    if let Some(hdrs) = headers {
        if hdrs.contains_key("cf-ray") {
            return true;
        }
        if let Some(srv) = hdrs.get("server").and_then(|v| v.to_str().ok()) {
            if srv.to_ascii_lowercase().contains("cloudflare") {
                return true;
            }
        }
    }
    if let Some(host) = url.host_str() {
        let h = host.trim_end_matches('.').to_ascii_lowercase();
        if h.ends_with(".workers.dev") || h.ends_with(".trycloudflare.com") {
            return true;
        }
    }
    false
}

fn build_relay_config(
    url: RelayUrl,
    headers: Option<&reqwest::header::HeaderMap>,
    auth_token: &str,
) -> RelayConfig {
    let mut cfg = if is_cloudflare_no_qad_relay(&url, headers) {
        // Cloudflare Tunnel / Edge proxies HTTPS/WebSocket only and never forwards raw UDP 7842 QAD.
        // Disabling QAD eliminates wasted multi-second QUIC probe timeouts against CF Anycast IPs.
        RelayConfig::new(url, None)
    } else {
        RelayConfig::from(url)
    };
    if !auth_token.is_empty() {
        cfg = cfg.with_auth_token(auth_token);
    }
    cfg
}

/// Optional TLS verifier for self-hosted pure-IP relays using self-signed certs (`allow_insecure_tls = true`).
/// Note: End-to-end QUIC traffic inside the relay tunnel is STILL mutually authenticated by Ed25519 `EndpointId`!
#[derive(Debug)]
struct InsecureRelayTlsVerifier;

impl ServerCertVerifier for InsecureRelayTlsVerifier {
    fn verify_server_cert(
        &self,
        _end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> std::result::Result<ServerCertVerified, rustls::Error> {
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

pub(crate) fn rank_healthy_relay_probes(mut probed: Vec<(usize, u128, RelayConfig)>) -> Vec<RelayConfig> {
    probed.sort_by_key(|(idx, rtt_ms, _)| (*rtt_ms, *idx));
    probed.into_iter().map(|(_, _, cfg)| cfg).collect()
}

fn uses_custom_ip_ca(url: &str) -> bool {
    if CUSTOM_IP_CA.is_none() {
        return false;
    }
    let Ok(url) = reqwest::Url::parse(url) else {
        return false;
    };
    if url.scheme() != "https" || url.domain().is_some() || url.host().is_none() {
        return false;
    }

    let defaults = WanConfig::default();
    [defaults.coord_url, defaults.relay_url]
        .iter()
        .filter(|configured| !configured.trim().is_empty())
        .filter_map(|configured| reqwest::Url::parse(configured).ok())
        .any(|configured| configured.origin() == url.origin())
}

fn add_custom_ip_ca(
    builder: reqwest::ClientBuilder,
    trust_custom_ip: bool,
) -> reqwest::ClientBuilder {
    if trust_custom_ip {
        if let Some(pem) = CUSTOM_IP_CA {
            let ca = reqwest::Certificate::from_pem(pem).expect("valid custom IP CA");
            return builder.add_root_certificate(ca);
        }
    }
    builder
}

fn custom_relay_tls() -> Option<CaTlsConfig> {
    let pem = CUSTOM_IP_CA?;
    let ca = CertificateDer::from_pem_slice(pem).expect("valid custom IP CA");
    Some(CaTlsConfig::embedded().with_extra_roots([ca]))
}

pub(crate) fn redact_managed_server_addresses(text: &str) -> Cow<'_, str> {
    let defaults = WanConfig::default();
    let mut redacted = Cow::Borrowed(text);
    for endpoint in [&defaults.coord_url, &defaults.relay_url] {
        if endpoint.trim().is_empty() {
            continue;
        }
        let Ok(url) = reqwest::Url::parse(endpoint) else { continue };
        if let Some(host) = url.host_str().filter(|host| redacted.contains(host)) {
            redacted = Cow::Owned(redacted.replace(host, "[Tally]"));
        }
    }
    redacted
}

/// Concurrently probes custom `iroh-relay` URLs (`GET <relay>/ping`) with a short timeout,
/// returning `RelayConfig`s sorted by lowest RTT first (automatically disabling UDP 7842 QAD on
/// Cloudflare Tunnel relays while preserving QAD on direct HK/CN/VPS relays).
async fn probe_reachable_relay_configs(
    relays: &[RelayUrl],
    allow_insecure_tls: bool,
    auth_token: &str,
) -> Vec<RelayConfig> {
    if relays.is_empty() {
        return Vec::new();
    }
    let builder = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_millis(3500))
        .connect_timeout(Duration::from_millis(2500))
        .user_agent(concat!("Tally/", env!("CARGO_PKG_VERSION")))
        .danger_accept_invalid_certs(allow_insecure_tls);
    let trust_custom_ip = relays.iter().all(|url| uses_custom_ip_ca(url.as_str()));
    let Ok(client) = add_custom_ip_ca(builder, trust_custom_ip).build() else {
        return relays
            .iter()
            .cloned()
            .map(|u| build_relay_config(u, None, auth_token))
            .collect();
    };

    let token_owned = auth_token.to_string();
    let mut handles = Vec::with_capacity(relays.len());
    for (idx, url) in relays.iter().enumerate() {
        let client = client.clone();
        let relay_url = url.clone();
        let tok = token_owned.clone();
        handles.push(tokio::spawn(async move {
            let base = relay_url.to_string();
            let base_trimmed = base.trim_end_matches('/');
            // `iroh-relay` exposes `/healthz` (returning 200 OK) while `/ping` returns 404 on many deployments;
            // probe `/healthz` first, then fall back to `/ping` and `/generate_204`.
            for path in ["/healthz", "/ping", "/generate_204"] {
                let probe_url = format!("{base_trimmed}{path}");
                let started = Instant::now();
                match client.get(&probe_url).send().await {
                    Ok(resp) if resp.status().is_success() => {
                        let rtt_ms = started.elapsed().as_millis();
                        return Some((
                            idx,
                            rtt_ms,
                            build_relay_config(relay_url, Some(resp.headers()), &tok),
                        ));
                    }
                    Ok(_) => continue,
                    Err(_) => break,
                }
            }
            None
        }));
    }

    let mut probed = Vec::new();
    for h in handles {
        if let Ok(Some(item)) = h.await {
            probed.push(item);
        }
    }
    rank_healthy_relay_probes(probed)
}

/// Probes relay URLs with a short timeout and returns those that respond successfully.
pub async fn probe_reachable_relays(
    relays: &[RelayUrl],
    allow_insecure_tls: bool,
) -> Vec<RelayUrl> {
    probe_reachable_relay_configs(relays, allow_insecure_tls, "")
        .await
        .into_iter()
        .map(|c| c.url)
        .collect()
}

/// Build a WAN-tuned endpoint with direct routing and the configured Tally relay.
pub async fn bind_iroh_endpoint(
    identity: &DeviceIdentity,
    local_only_no_relay: bool,
) -> Result<Endpoint> {
    let (ep, _) = bind_iroh_endpoint_with_port(identity, local_only_no_relay, false, 0).await?;
    Ok(ep)
}

/// Build a WAN-tuned `iroh::Endpoint` with role-aware relay selection.
pub async fn bind_iroh_endpoint_with_role(
    identity: &DeviceIdentity,
    local_only_no_relay: bool,
    prefer_custom_relay_first: bool,
) -> Result<Endpoint> {
    let preferred_port = if prefer_custom_relay_first && !local_only_no_relay {
        DEFAULT_IROH_HOST_PORT
    } else {
        0
    };
    let (ep, _) = bind_iroh_endpoint_with_port(
        identity,
        local_only_no_relay,
        prefer_custom_relay_first,
        preferred_port,
    )
    .await?;
    Ok(ep)
}

pub(crate) async fn check_network_endpoints(settings: &WanConfig) -> i32 {
    async fn check_coord(base: &str) -> bool {
        if base.trim().is_empty() {
            return false;
        }
        let builder = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .timeout(Duration::from_secs(3))
            .connect_timeout(Duration::from_secs(2));
        let Ok(client) = add_custom_ip_ca(builder, uses_custom_ip_ca(base)).build() else {
            return false;
        };
        let Ok(response) = client.get(format!("{base}/health")).send().await else {
            return false;
        };
        response.status().is_success()
            && response.json::<serde_json::Value>().await.is_ok_and(|body| body["ok"] == true)
    }

    async fn check_relay(base: &str, token: &str) -> bool {
        if base.trim().is_empty() {
            return false;
        }
        let Ok(url) = base.parse::<RelayUrl>() else { return false };
        let mut relay = RelayConfig::new(url, None);
        if !token.is_empty() {
            relay = relay.with_auth_token(token);
        }
        let mut builder = Endpoint::builder(presets::Minimal)
            .clear_address_lookup()
            .clear_ip_transports()
            .relay_mode(RelayMode::Custom(RelayMap::from_iter([relay])));
        if uses_custom_ip_ca(base) {
            if let Some(tls) = custom_relay_tls() {
                builder = builder.ca_tls_config(tls);
            }
        }
        let Ok(Ok(endpoint)) = tokio::time::timeout(Duration::from_secs(3), builder.bind()).await else {
            return false;
        };
        let connected = tokio::time::timeout(Duration::from_secs(5), endpoint.online()).await.is_ok();
        endpoint.close().await;
        connected
    }

    init_crypto();
    let (coord_ok, relay_ok) = tokio::join!(
        check_coord(&settings.coord_url),
        check_relay(&settings.relay_url, &settings.relay_auth_token)
    );
    i32::from(coord_ok) | (i32::from(relay_ok) << 1)
}

/// Binds a WAN endpoint, preserving direct NAT mapping discovery with or without a relay.
pub async fn bind_iroh_endpoint_with_port(
    identity: &DeviceIdentity,
    local_only_no_relay: bool,
    prefer_custom_relay_first: bool,
    preferred_port: u16,
) -> Result<(Endpoint, StunProbeOutcome)> {
    init_crypto();
    let _ = prefer_custom_relay_first;

    let idle_timeout = Duration::from_secs(20)
        .try_into()
        .map_err(|e| OpenUUError::Wan(format!("idle timeout invalid: {e}")))?;

    let quic_cfg = QuicTransportConfig::builder()
        // Pace screen bursts and expose the selected path's bandwidth estimate to VideoPacer.
        .congestion_controller_factory(Arc::new(Bbr3Config::default()))
        .initial_mtu(1200)
        .min_mtu(1200)
        // Noq also derives the UDP punch retransmission timer from this
        // estimate. With 40 ms all nine probes are exhausted in ~512 ms,
        // sometimes before the peer receives the request over a busy relay.
        // Cover ~1.54 s without adding probes or delaying the first one.
        .initial_rtt(Duration::from_millis(120))
        .keep_alive_interval(Duration::from_secs(4))
        .max_idle_timeout(Some(idle_timeout))
        // Keep WAN/Relay QUIC send/receive windows bounded (~1 MB per stream) so slow relays
        // cannot accumulate 16 MB (60s+) of stale video frames while healthy relays can burst 1080p/2K IDRs.
        .stream_receive_window(VarInt::from_u32(1024 * 1024))
        .receive_window(VarInt::from_u32(3 * 1024 * 1024))
        .send_window(1024 * 1024)
        .build();

    let custom_relays = parse_custom_relay_urls(&identity.wan_config.relay_url);
    let relay_token = identity.wan_config.relay_auth_token.trim();
    let disable_relay = local_only_no_relay || identity.wan_config.direct_only_no_relay;

    // Run domestic STUN NAT pre-probing and custom Relay HTTP health checks concurrently whenever
    // custom relays are configured (even in strict custom-relay mode) so we both rank relays by
    // lowest RTT and detect Cloudflare Tunnel `cf-ray` headers to disable doomed UDP 7842 QAD probes.
    let (stun_outcome, healthy_custom_cfgs) = if local_only_no_relay {
        (StunProbeOutcome::default(), Vec::new())
    } else if disable_relay {
        // Direct-Only mode still discovers STUN NAT mappings for hole-punching without probing relays.
        (probe_stun_nat_mapping(preferred_port).await, Vec::new())
    } else if !custom_relays.is_empty() {
        tokio::join!(
            probe_stun_nat_mapping(preferred_port),
            probe_reachable_relay_configs(
                &custom_relays,
                identity.wan_config.allow_insecure_tls,
                relay_token,
            )
        )
    } else {
        (probe_stun_nat_mapping(preferred_port).await, Vec::new())
    };

    let relay_mode = if disable_relay || custom_relays.is_empty() {
        RelayMode::Disabled
    } else {
        // A failed health probe can be transient. Keep the configured relay eligible for retries.
        let configs = if healthy_custom_cfgs.is_empty() {
            custom_relays.iter().cloned()
                .map(|url| build_relay_config(url, None, relay_token))
                .collect()
        } else {
            healthy_custom_cfgs
        };
        RelayMode::Custom(RelayMap::from_iter(configs))
    };
    let make_base_builder = |quic_cfg: QuicTransportConfig| -> iroh::endpoint::Builder {
        let mut builder = Endpoint::builder(presets::Minimal)
            .clear_address_lookup()
            .relay_mode(relay_mode.clone());

        if identity.wan_config.allow_insecure_tls {
            builder = builder.ca_tls_config(CaTlsConfig::custom_server_cert_verifier(Arc::new(
                |_provider| Ok(Arc::new(InsecureRelayTlsVerifier)),
            )));
        } else if !disable_relay
            && !custom_relays.is_empty()
            && custom_relays.iter().all(|url| uses_custom_ip_ca(url.as_str()))
        {
            if let Some(tls) = custom_relay_tls() {
                builder = builder.ca_tls_config(tls);
            }
        }

        builder
            .secret_key(identity.iroh_secret.clone())
            .alpns(vec![ALPN_OPENUU.to_vec()])
            .transport_config(quic_cfg)
    };

    // Attempt binding the exact STUN-probed UDP port first so external NAT mappings match 1:1
    if !local_only_no_relay && stun_outcome.bound_v4_port != 0 {
        let v4_port = stun_outcome.bound_v4_port;
        let v6_port = pick_available_v6_port(v4_port);
        if let Ok(b_v4) = make_base_builder(quic_cfg.clone()).bind_addr_with_opts(
            SocketAddr::V4(SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, v4_port)),
            BindOpts::default(),
        ) {
            if let Ok(mut b) = b_v4.bind_addr_with_opts(
                SocketAddr::V6(SocketAddrV6::new(Ipv6Addr::UNSPECIFIED, v6_port, 0, 0)),
                BindOpts::default().set_is_required(false),
            ) {
                for ext in stun_outcome.advertised_addrs(preferred_port) {
                    b = b.external_addr(ext);
                }
                if let Ok(ep) = b.bind().await {
                    return Ok((ep, stun_outcome));
                }
            }
        }
    }

    // Fallback: OS-assigned random port if `bound_v4_port` lost a sub-millisecond bind race
    let endpoint = make_base_builder(quic_cfg)
        .bind()
        .await
        .map_err(|e| OpenUUError::Wan(format!("iroh endpoint bind failed: {e}")))?;

    Ok((endpoint, StunProbeOutcome::default()))
}

/// Inspects the currently selected network path on an active `iroh` connection.
pub fn inspect_iroh_connection(conn: &iroh::endpoint::Connection) -> LinkTelemetry {
    let paths = conn.paths();
    let selected = paths
        .iter()
        .find(|p| p.is_selected())
        .or_else(|| paths.iter().next());

    if let Some(p) = selected {
        let rtt_ms = p.rtt().as_millis().min(9999) as u32;
        if p.is_relay() {
            return LinkTelemetry {
                mode: LinkMode::WanRelay,
                rtt_ms,
                remote_addr: String::new(),
            };
        }
        if let TransportAddr::Ip(sa) = p.remote_addr() {
            let mode = if is_tailscale_ip(sa.ip()) {
                LinkMode::Tailscale
            } else if is_lan_or_private_ip(sa.ip()) {
                LinkMode::Lan
            } else {
                LinkMode::WanDirect
            };
            return LinkTelemetry {
                mode,
                rtt_ms,
                remote_addr: sa.to_string(),
            };
        }
        return LinkTelemetry {
            mode: LinkMode::WanDirect,
            rtt_ms,
            remote_addr: format!("{:?}", p.remote_addr()),
        };
    }

    LinkTelemetry {
        mode: LinkMode::WanRelay,
        rtt_ms: 0,
        remote_addr: String::new(),
    }
}

// ============================================================================
// Brute-force PIN / Password Rate Limiter
// ============================================================================

struct FailureWindow {
    failures: u32,
    expires_at: Instant,
}

impl FailureWindow {
    fn new(now: Instant) -> Self {
        Self { failures: 0, expires_at: now + PinRateLimiter::WINDOW }
    }

    fn record_failure(&mut self, now: Instant, limit: u32) -> bool {
        self.failures += 1;
        if self.failures >= limit {
            self.expires_at = now + PinRateLimiter::LOCKOUT;
            return true;
        }
        false
    }
}

#[derive(Default)]
struct PinRateState {
    sources: HashMap<String, FailureWindow>,
    global: Option<FailureWindow>,
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum PinCheck {
    Accepted,
    Rejected,
    RateLimited,
}

/// Shared by the host's LAN and WAN listeners. Previously authorized peers
/// are authenticated before reaching this limiter.
#[derive(Default, Clone)]
pub struct PinRateLimiter {
    state: Arc<Mutex<PinRateState>>,
}

impl PinRateLimiter {
    const MAX_FAILURES: u32 = 5;
    const GLOBAL_MAX_FAILURES: u32 = 15;
    const WINDOW: Duration = Duration::from_secs(600);
    const LOCKOUT: Duration = Duration::from_secs(600);

    pub(crate) fn check_pin(&self, source_key: &str, matches: bool) -> PinCheck {
        let Ok(mut state) = self.state.lock() else { return PinCheck::RateLimited };
        let now = Instant::now();
        if state.global.as_ref().is_some_and(|entry| entry.expires_at <= now) {
            state.global = None;
        }
        if state.global.as_ref().is_some_and(|entry| entry.failures >= Self::GLOBAL_MAX_FAILURES) {
            return PinCheck::RateLimited;
        }

        if state.sources.get(source_key).is_some_and(|entry| entry.expires_at <= now) {
            state.sources.remove(source_key);
        }
        if state.sources.get(source_key).is_some_and(|entry| entry.failures >= Self::MAX_FAILURES) {
            return PinCheck::RateLimited;
        }

        if matches {
            state.sources.remove(source_key);
            return PinCheck::Accepted;
        }

        if state.sources.len() > 512 {
            state.sources.retain(|_, entry| entry.expires_at > now);
        }
        let global_limited = state.global.get_or_insert_with(|| FailureWindow::new(now))
            .record_failure(now, Self::GLOBAL_MAX_FAILURES);
        let source_limited = state.sources.entry(source_key.to_string())
            .or_insert_with(|| FailureWindow::new(now))
            .record_failure(now, Self::MAX_FAILURES);
        if global_limited || source_limited { PinCheck::RateLimited } else { PinCheck::Rejected }
    }
}

// ============================================================================
// OpenUU Coordination Server Client (9-Digit Device Code Directory)
// ============================================================================

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CoordRegisterReq {
    pub device_code: String,
    pub device_id: String,
    pub device_name: String,
    pub endpoint_id: String,
    pub pubkey_hex: String,
    #[serde(default)]
    pub pin_proof_hex: String,
    pub ticket: String,
    pub timestamp_ms: u64,
    pub signature_hex: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CoordRegisterResp {
    pub ok: bool,
    pub assigned_code: String,
    #[serde(default)]
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CoordResolveResp {
    pub found: bool,
    #[serde(default)]
    pub device_code: String,
    #[serde(default)]
    pub device_id: String,
    #[serde(default)]
    pub device_name: String,
    #[serde(default)]
    pub endpoint_id: String,
    #[serde(default)]
    pub ticket: String,
    #[serde(default)]
    pub updated_at_ms: u64,
    #[serde(default)]
    pub online: bool,
    #[serde(default)]
    pub error: String,
    #[serde(default)]
    pub message: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct CoordBootstrapResponse {
    #[serde(default)]
    pub ok: bool,
    #[serde(default)]
    pub coord_url: String,
    #[serde(default)]
    pub relay_urls: Vec<String>,
    #[serde(default)]
    pub enable_public_fallback: bool,
    #[serde(default)]
    pub direct_domains: Vec<String>,
}

/// Computes a salted zero-knowledge PIN proof `SHA-256("openuu-pin-proof-v1:{code}:{pin}")`
/// so the coordination server never sees the plaintext PIN and never reveals whether a 9-digit
/// code exists unless the caller also supplies the matching PIN proof.
pub fn compute_pin_proof_hex(device_code: &str, pin: &str) -> String {
    let norm = normalize_device_code(device_code);
    let clean_pin = pin.trim();
    if norm.len() != 9 || clean_pin.is_empty() {
        return String::new();
    }
    let mut hasher = Sha256::new();
    hasher.update(format!("openuu-pin-proof-v1:{norm}:{clean_pin}").as_bytes());
    hex::encode(hasher.finalize())
}

pub fn build_coord_signing_message(
    device_code: &str,
    endpoint_id: &str,
    ticket: &str,
    timestamp_ms: u64,
    pin_proof_hex: &str,
) -> Vec<u8> {
    if pin_proof_hex.is_empty() {
        format!("openuu-coord-v1:{device_code}:{endpoint_id}:{ticket}:{timestamp_ms}").into_bytes()
    } else {
        format!(
            "openuu-coord-v2:{device_code}:{endpoint_id}:{ticket}:{timestamp_ms}:{pin_proof_hex}"
        )
        .into_bytes()
    }
}

fn build_http_client(allow_insecure_tls: bool, trust_custom_ip: bool) -> Result<reqwest::Client> {
    init_crypto();
    let builder = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(12))
        .connect_timeout(Duration::from_secs(8))
        .user_agent(concat!("Tally/", env!("CARGO_PKG_VERSION")))
        .danger_accept_invalid_certs(allow_insecure_tls);
    add_custom_ip_ca(builder, trust_custom_ip)
        .build()
        .map_err(|e| OpenUUError::Wan(format!("http client init failed: {e}")))
}

fn build_http_client_v4(allow_insecure_tls: bool, trust_custom_ip: bool) -> Result<reqwest::Client> {
    init_crypto();
    let builder = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .local_address(IpAddr::V4(Ipv4Addr::UNSPECIFIED))
        .timeout(Duration::from_secs(10))
        .connect_timeout(Duration::from_secs(6))
        .user_agent(concat!("Tally/", env!("CARGO_PKG_VERSION")))
        .danger_accept_invalid_certs(allow_insecure_tls);
    add_custom_ip_ca(builder, trust_custom_ip)
        .build()
        .map_err(|e| OpenUUError::Wan(format!("http v4 client init failed: {e}")))
}

pub(crate) fn format_reqwest_error(e: &reqwest::Error) -> String {
    let mut causes = Vec::new();
    let mut cur: Option<&(dyn StdError + 'static)> = e.source();
    while let Some(src) = cur {
        let s = src.to_string();
        if !s.is_empty() && !causes.iter().any(|prev: &String| prev == &s) {
            causes.push(s);
        }
        cur = src.source();
    }
    let joined = causes.join(" | ").to_ascii_lowercase();
    let kind = if e.is_timeout() || joined.contains("timed out") {
        "连接或响应超时"
    } else if joined.contains("dns")
        || joined.contains("failed to lookup")
        || joined.contains("nodename")
        || joined.contains("name or service not known")
    {
        "DNS 解析失败"
    } else if joined.contains("tls")
        || joined.contains("cert")
        || joined.contains("handshake")
        || joined.contains("ssl")
        || joined.contains("unknown issuer")
    {
        "TLS 握手或证书校验失败"
    } else if joined.contains("reset") || joined.contains("eof") || joined.contains("broken pipe") {
        "连接被中断或重置"
    } else if e.is_connect() {
        "无法建立网络连接"
    } else if e.is_request() {
        "网络请求发送异常"
    } else {
        "网络异常"
    };
    if causes.is_empty() {
        format!("{kind}: {e}")
    } else {
        format!("{kind} ({}) [{e}]", causes.join("; "))
    }
}

pub(crate) async fn send_coord_request_with_v4_fallback<F>(
    coord_url: &str,
    allow_insecure_tls: bool,
    err_prefix: &str,
    build_req: F,
) -> Result<reqwest::Response>
where
    F: Fn(&reqwest::Client) -> reqwest::RequestBuilder,
{
    let trust_custom_ip = uses_custom_ip_ca(coord_url);
    let client = build_http_client(allow_insecure_tls, trust_custom_ip)?;
    match build_req(&client).send().await {
        Ok(resp) => Ok(resp),
        Err(first_err) if first_err.is_connect() || first_err.is_timeout() => {
            if let Ok(v4_client) = build_http_client_v4(allow_insecure_tls, trust_custom_ip) {
                match build_req(&v4_client).send().await {
                    Ok(resp) => return Ok(resp),
                    Err(v4_err) => {
                        return Err(OpenUUError::Wan(format!(
                            "{err_prefix}: {} (IPv4 回退失败: {})",
                            format_reqwest_error(&first_err),
                            format_reqwest_error(&v4_err)
                        )));
                    }
                }
            }
            Err(OpenUUError::Wan(format!(
                "{err_prefix}: {}",
                format_reqwest_error(&first_err)
            )))
        }
        Err(e) => Err(OpenUUError::Wan(format!(
            "{err_prefix}: {}",
            format_reqwest_error(&e)
        ))),
    }
}

fn check_coord_http_status(status: u16) -> Result<()> {
    match status {
        200..=299 => Ok(()),
        429 => Err(OpenUUError::PairingRejected(RATE_LIMIT_ERR.into())),
        401 | 404 => Err(OpenUUError::PairingRejected(
            UNIFIED_AUTH_OR_CODE_ERR.into(),
        )),
        403 => Err(OpenUUError::Wan(
            "寻址服务访问被拦截 (HTTP 403)，请检查网络/代理或稍后重试".into(),
        )),
        s => Err(OpenUUError::Wan(format!("寻址服务返回 HTTP {s}"))),
    }
}

pub async fn coord_register_heartbeat(
    coord_url: &str,
    allow_insecure_tls: bool,
    identity: &DeviceIdentity,
    ticket: &str,
    host_pin: Option<&str>,
) -> Result<CoordRegisterResp> {
    let base = coord_url.trim().trim_end_matches('/');
    if base.is_empty() {
        return Err(OpenUUError::Wan("coord_url is empty".into()));
    }
    let ts = now_epoch_ms();
    let endpoint_id = identity.endpoint_id_str();
    let pubkey_hex = hex::encode(identity.iroh_secret.public().as_bytes());
    let pin_proof_hex = host_pin
        .map(|p| compute_pin_proof_hex(&identity.device_code, p))
        .unwrap_or_default();
    let msg = build_coord_signing_message(
        &identity.device_code,
        &endpoint_id,
        ticket,
        ts,
        &pin_proof_hex,
    );
    let signature_hex = identity.sign_hex(&msg);

    let req = CoordRegisterReq {
        device_code: identity.device_code.clone(),
        device_id: identity.device_id.clone(),
        device_name: identity.device_name.clone(),
        endpoint_id,
        pubkey_hex,
        pin_proof_hex,
        ticket: ticket.to_string(),
        timestamp_ms: ts,
        signature_hex,
    };

    let url = format!("{base}/v1/register");
    debug!("Registering device code {} with {url}", identity.device_code);
    let resp = send_coord_request_with_v4_fallback(
        base,
        allow_insecure_tls,
        "coord register failed",
        |client| client.post(&url).json(&req),
    )
    .await?;

    if !resp.status().is_success() {
        let status = resp.status();
        let body = resp.text().await.unwrap_or_default();
        return Err(OpenUUError::Wan(format!(
            "coord register HTTP {status}: {body}"
        )));
    }

    resp.json::<CoordRegisterResp>()
        .await
        .map_err(|e| OpenUUError::Wan(format!("coord register decode failed: {e}")))
}

pub async fn coord_resolve_code(
    client_endpoint: &str,
    coord_url: &str,
    allow_insecure_tls: bool,
    raw_code: &str,
    pin: &str,
) -> Result<CoordResolveResp> {
    let base = coord_url.trim().trim_end_matches('/');
    if base.is_empty() {
        return Err(OpenUUError::Wan("未配置设备码寻址服务器地址 (coord_url)".into()));
    }
    let code = normalize_device_code(raw_code);
    let pin_proof = compute_pin_proof_hex(&code, pin);
    if code.len() != 9 || pin_proof.is_empty() {
        return Err(OpenUUError::PairingRejected(
            UNIFIED_AUTH_OR_CODE_ERR.into(),
        ));
    }
    let url = format!("{base}/v1/resolve/{code}");
    let resp = send_coord_request_with_v4_fallback(
        base,
        allow_insecure_tls,
        "查询寻址服务失败",
        |client| client.get(&url).header("X-OpenUU-Pin-Proof", &pin_proof).header("X-Tally-Client", client_endpoint),
    )
    .await?;

    check_coord_http_status(resp.status().as_u16())?;

    let parsed = resp
        .json::<CoordResolveResp>()
        .await
        .map_err(|e| OpenUUError::Wan(format!("解析寻址响应失败: {e}")))?;
    if !parsed.found {
        return Err(OpenUUError::PairingRejected(
            UNIFIED_AUTH_OR_CODE_ERR.into(),
        ));
    }
    Ok(parsed)
}

/// Resolves an already-trusted peer by its 256-bit Ed25519 `endpoint_id` (64 hex chars -> 2^256 keyspace,
/// mathematically immune to brute-force enumeration) for passwordless reconnects.
pub async fn coord_resolve_endpoint(
    client_endpoint: &str,
    coord_url: &str,
    allow_insecure_tls: bool,
    endpoint_id: &str,
) -> Result<CoordResolveResp> {
    let base = coord_url.trim().trim_end_matches('/');
    let clean_ep = endpoint_id.trim().to_lowercase();
    if base.is_empty() || clean_ep.len() != 64 {
        return Err(OpenUUError::PairingRejected(
            UNIFIED_AUTH_OR_CODE_ERR.into(),
        ));
    }
    let url = format!("{base}/v1/resolve-endpoint/{clean_ep}");
    let resp = send_coord_request_with_v4_fallback(
        base,
        allow_insecure_tls,
        "查询寻址服务失败",
        |client| client.get(&url).header("X-Tally-Client", client_endpoint),
    )
    .await?;

    check_coord_http_status(resp.status().as_u16())?;
    resp.json::<CoordResolveResp>()
        .await
        .map_err(|e| OpenUUError::Wan(format!("解析寻址响应失败: {e}")))
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BatchProbeQueryItem {
    pub id: String,
    #[serde(default)]
    pub endpoint_id: String,
    #[serde(default)]
    pub device_code: String,
    #[serde(default)]
    pub pin_proof_hex: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct BatchProbeResultItem {
    pub id: String,
    #[serde(default)]
    pub found: bool,
    #[serde(default)]
    pub online: bool,
    #[serde(default)]
    pub device_name: String,
    #[serde(default)]
    pub device_id: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct CoordResolveBatchReq {
    queries: Vec<BatchProbeQueryItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct CoordResolveBatchResp {
    #[serde(default)]
    items: Vec<BatchProbeResultItem>,
}

/// Resolves up to 32 saved Device Book entries in a single anti-enumeration HTTP request (`/v1/resolve-batch`),
/// authenticating each item via either 256-bit `endpoint_id` (trusted peer) or salted `pin_proof_hex`.
pub async fn coord_resolve_batch(
    coord_url: &str,
    allow_insecure_tls: bool,
    queries: &[BatchProbeQueryItem],
) -> Result<HashMap<String, BatchProbeResultItem>> {
    let base = coord_url.trim().trim_end_matches('/');
    if base.is_empty() || queries.is_empty() {
        return Ok(HashMap::new());
    }
    let slice: Vec<BatchProbeQueryItem> = queries.iter().take(32).cloned().collect();
    let url = format!("{base}/v1/resolve-batch");
    let body = CoordResolveBatchReq { queries: slice };
    let resp = send_coord_request_with_v4_fallback(
        base,
        allow_insecure_tls,
        "批量查询寻址服务失败",
        |client| client.post(&url).json(&body),
    )
    .await?;

    if !resp.status().is_success() {
        return Ok(HashMap::new());
    }
    let parsed = resp
        .json::<CoordResolveBatchResp>()
        .await
        .map_err(|e| OpenUUError::Wan(format!("解析批量寻址响应失败: {e}")))?;

    let mut out = HashMap::with_capacity(parsed.items.len());
    for item in parsed.items {
        out.insert(item.id.clone(), item);
    }
    Ok(out)
}

/// Fetches server-advertised endpoint defaults (`GET /v1/bootstrap`) with a tight 2.5s timeout
/// so clients/hosts can discover newly promoted domestic relay pools without embedding tokens.
pub async fn coord_fetch_bootstrap(
    coord_url: &str,
    allow_insecure_tls: bool,
) -> Result<CoordBootstrapResponse> {
    let base = coord_url.trim().trim_end_matches('/');
    if base.is_empty() {
        return Err(OpenUUError::Wan("coord_url is empty".into()));
    }
    init_crypto();
    let builder = reqwest::Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_millis(2500))
        .connect_timeout(Duration::from_millis(2000))
        .user_agent(concat!("Tally/", env!("CARGO_PKG_VERSION")))
        .danger_accept_invalid_certs(allow_insecure_tls);
    let client = add_custom_ip_ca(builder, uses_custom_ip_ca(base))
        .build()
        .map_err(|e| OpenUUError::Wan(format!("http client init failed: {e}")))?;

    let url = format!("{base}/v1/bootstrap");
    let resp = client
        .get(&url)
        .send()
        .await
        .map_err(|e| OpenUUError::Wan(format!("bootstrap request failed: {}", format_reqwest_error(&e))))?;
    if !resp.status().is_success() {
        return Err(OpenUUError::Wan(format!(
            "bootstrap returned HTTP {}",
            resp.status()
        )));
    }
    resp.json::<CoordBootstrapResponse>()
        .await
        .map_err(|e| OpenUUError::Wan(format!("bootstrap decode failed: {e}")))
}

impl Default for CoordResolveResp {
    fn default() -> Self {
        Self {
            found: false,
            device_code: String::new(),
            device_id: String::new(),
            device_name: String::new(),
            endpoint_id: String::new(),
            ticket: String::new(),
            updated_at_ms: 0,
            online: false,
            error: String::new(),
            message: String::new(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ticket_roundtrip_and_ipv6_priority() {
        let mut addrs: Vec<SocketAddr> = vec![
            "192.168.1.25:39481".parse().unwrap(),
            "127.0.0.1:39481".parse().unwrap(),
            "[240e:390:1234::88]:51234".parse().unwrap(),
            "113.108.12.34:51234".parse().unwrap(),
        ];
        addrs.sort_by_key(|a| addr_priority(a.ip()));
        // Global IPv6 must come first, then public IPv4, then private LAN, then loopback
        assert!(addrs[0].is_ipv6());
        assert_eq!(addrs[1], "113.108.12.34:51234".parse().unwrap());
        assert_eq!(addrs[2], "192.168.1.25:39481".parse().unwrap());
        assert_eq!(addrs[3], "127.0.0.1:39481".parse().unwrap());

        let id = DeviceIdentity::ephemeral("Test-Mac").unwrap();
        let ticket = OpenUUTicket {
            v: 1,
            endpoint_id: id.endpoint_id_str(),
            device_id: id.device_id.clone(),
            device_name: id.device_name.clone(),
            device_code: id.device_code.clone(),
            relay_urls: vec!["https://relay-hk.example.com.".to_string()],
            direct_addrs: addrs,
            lan_quic_port: 39481,
            cert_fingerprint: id.cert_fingerprint.clone(),
        };
        let encoded = ticket.encode().unwrap();
        assert!(encoded.starts_with(TICKET_PREFIX));
        let decoded = OpenUUTicket::decode(&encoded).unwrap();
        assert_eq!(decoded.endpoint_id, ticket.endpoint_id);
        assert_eq!(decoded.device_code, ticket.device_code);
        assert_eq!(decoded.cert_fingerprint, id.cert_fingerprint);
        assert_eq!(decoded.direct_addrs.len(), 4);
    }

    #[test]
    fn pin_rate_limiter_locks_after_five_failures() {
        let limiter = PinRateLimiter::default();
        for _ in 0..4 {
            assert_eq!(limiter.check_pin("peer-a", false), PinCheck::Rejected);
        }
        assert_eq!(limiter.check_pin("peer-a", false), PinCheck::RateLimited);
        assert_eq!(limiter.check_pin("peer-a", true), PinCheck::RateLimited);
        assert_eq!(limiter.check_pin("peer-b", true), PinCheck::Accepted);
    }

    #[test]
    fn pin_rate_limiter_counts_failures_across_sources() {
        let limiter = PinRateLimiter::default();
        for i in 0..14 {
            assert_eq!(limiter.check_pin(&format!("peer-{i}"), false), PinCheck::Rejected);
        }
        assert_eq!(limiter.clone().check_pin("peer-14", false), PinCheck::RateLimited);
        assert_eq!(limiter.check_pin("new-peer", true), PinCheck::RateLimited);
    }

    #[test]
    fn ticket_filters_fake_ip_and_uses_only_configured_relay() {
        let id = DeviceIdentity::ephemeral("Test-Mac").unwrap();
        let extra = parse_custom_relay_urls("https://relay.example.org");
        let ticket = OpenUUTicket {
            v: 1,
            endpoint_id: id.endpoint_id_str(),
            device_id: id.device_id.clone(),
            device_name: id.device_name.clone(),
            device_code: id.device_code.clone(),
            relay_urls: vec!["https://usw1-1.relay.n0.iroh.link./".to_string()],
            direct_addrs: vec![
                "198.18.0.1:51118".parse().unwrap(),
                "198.19.12.3:51118".parse().unwrap(),
                "[fdfe:dcba:9876::1]:51118".parse().unwrap(),
                "[fd12:3456::1]:51118".parse().unwrap(),
                "[fd7a:115c:a1e0::5]:51118".parse().unwrap(),
                "113.88.70.225:17840".parse().unwrap(),
                "192.168.68.77:51118".parse().unwrap(),
            ],
            lan_quic_port: 39481,
            cert_fingerprint: String::new(),
        };

        let ep_addr = ticket.to_endpoint_addr(&extra).unwrap();
        let relays: Vec<String> = ep_addr.relay_urls().map(|u| u.to_string()).collect();
        assert_eq!(relays, vec![extra[0].to_string()]);
        let direct_only = ticket.to_endpoint_addr(&[]).unwrap();
        assert_eq!(direct_only.relay_urls().count(), 0);

        let ips: Vec<SocketAddr> = ep_addr.ip_addrs().copied().collect();
        assert!(!ips.iter().any(|sa| sa.ip().to_string().starts_with("198.18.")));
        assert!(!ips.iter().any(|sa| sa.ip().to_string().starts_with("198.19.")));
        assert!(!ips.contains(&"[fdfe:dcba:9876::1]:51118".parse().unwrap())); // Clash TUN IPv6 filtered out
        assert!(!ips.contains(&"[fd12:3456::1]:51118".parse().unwrap())); // Generic ULA IPv6 filtered out
        assert!(ips.contains(&"[fd7a:115c:a1e0::5]:51118".parse().unwrap())); // Tailscale IPv6 preserved
        assert!(ips.contains(&"113.88.70.225:17840".parse().unwrap()));
        assert!(ips.contains(&"192.168.68.77:51118".parse().unwrap()));

        // Older tickets can omit relay metadata altogether.
        let mut no_relay_ticket = ticket;
        no_relay_ticket.relay_urls.clear();
        let ep_fallback = no_relay_ticket.to_endpoint_addr(&extra).unwrap();
        let fallback_relays: Vec<String> = ep_fallback.relay_urls().map(|u| u.to_string()).collect();
        assert_eq!(fallback_relays, vec![extra[0].to_string()]);
    }

    #[test]
    fn stun_rfc5389_xor_mapped_ipv4_and_ipv6_parsing() {
        let tx_id: [u8; 12] = [
            0xb7, 0xe7, 0xa7, 0x01, 0xbc, 0x34, 0xd6, 0x86, 0xfa, 0x87, 0xdf, 0xae,
        ];
        let req = build_stun_binding_request(&tx_id);
        assert_eq!(&req[0..4], &[0x00, 0x01, 0x00, 0x00]);
        assert_eq!(&req[4..8], &[0x21, 0x12, 0xa4, 0x42]);
        assert_eq!(&req[8..20], &tx_id);

        // RFC 5769 IPv4 test vector: 192.0.2.1:32853 -> X-Port = 0xa147, X-Address = 0xe112a643
        let mut resp_v4 = Vec::new();
        resp_v4.extend_from_slice(&[0x01, 0x01, 0x00, 0x0c]); // Binding Success, len=12
        resp_v4.extend_from_slice(&[0x21, 0x12, 0xa4, 0x42]);
        resp_v4.extend_from_slice(&tx_id);
        resp_v4.extend_from_slice(&[0x00, 0x20, 0x00, 0x08]); // XOR-MAPPED-ADDRESS, len=8
        resp_v4.extend_from_slice(&[0x00, 0x01, 0xa1, 0x47, 0xe1, 0x12, 0xa6, 0x43]);

        let parsed_v4 = parse_stun_binding_response(&resp_v4, &tx_id).unwrap();
        assert_eq!(parsed_v4, "192.0.2.1:32853".parse().unwrap());

        // Mismatched transaction ID must be rejected
        let mut bad_tx = tx_id;
        bad_tx[0] ^= 0xff;
        assert!(parse_stun_binding_response(&resp_v4, &bad_tx).is_none());

        // Legacy 0x8020 XOR-MAPPED-ADDRESS (common on domestic CN STUN servers)
        let mut resp_legacy = resp_v4.clone();
        resp_legacy[20] = 0x80;
        resp_legacy[21] = 0x20;
        assert_eq!(
            parse_stun_binding_response(&resp_legacy, &tx_id).unwrap(),
            "192.0.2.1:32853".parse().unwrap()
        );

        // RFC 5769 IPv6 test vector: [2001:db8:1234:5678:11:2233:4455:6677]:32853
        let mut resp_v6 = Vec::new();
        resp_v6.extend_from_slice(&[0x01, 0x01, 0x00, 0x18]); // Binding Success, len=24
        resp_v6.extend_from_slice(&[0x21, 0x12, 0xa4, 0x42]);
        resp_v6.extend_from_slice(&tx_id);
        resp_v6.extend_from_slice(&[0x00, 0x20, 0x00, 0x14]); // XOR-MAPPED-ADDRESS, len=20
        resp_v6.extend_from_slice(&[
            0x00, 0x02, 0xa1, 0x47, 0x01, 0x13, 0xa9, 0xfa, 0xa5, 0xd3, 0xf1, 0x79, 0xbc, 0x25,
            0xf4, 0xb5, 0xbe, 0xd2, 0xb9, 0xd9,
        ]);
        let parsed_v6 = parse_stun_binding_response(&resp_v6, &tx_id).unwrap();
        assert_eq!(
            parsed_v6,
            "[2001:db8:1234:5678:11:2233:4455:6677]:32853"
                .parse()
                .unwrap()
        );
    }

    #[test]
    fn cloudflare_tunnel_relay_disables_doomed_qad_while_direct_vps_keeps_qad() {
        let dp_url = RelayUrl::from_str("https://relay.example.org/").unwrap();
        let direct_dp_cfg = build_relay_config(dp_url.clone(), None, "tok123");
        assert!(direct_dp_cfg.quic.is_some());
        assert_eq!(direct_dp_cfg.auth_token.as_deref(), Some("tok123"));

        let worker_url = RelayUrl::from_str("https://relay.example.workers.dev/").unwrap();
        let worker_cfg = build_relay_config(worker_url, None, "tok123");
        assert!(worker_cfg.quic.is_none());

        let hk_vps_url = RelayUrl::from_str("https://relay-hk.myserver.com/").unwrap();
        let hk_cfg = build_relay_config(hk_vps_url.clone(), None, "tok123");
        assert!(hk_cfg.quic.is_some());

        let mut cf_headers = reqwest::header::HeaderMap::new();
        cf_headers.insert("cf-ray", "8abc123456-HKG".parse().unwrap());
        let proxied_dp_cfg = build_relay_config(dp_url, Some(&cf_headers), "");
        assert!(proxied_dp_cfg.quic.is_none());
        let proxied_cfg = build_relay_config(hk_vps_url, Some(&cf_headers), "");
        assert!(proxied_cfg.quic.is_none());
    }

    #[tokio::test]
    async fn iroh_external_addr_injection_surfaces_public_ipv4_in_ticket_without_qad() {
        init_crypto();
        let id = DeviceIdentity::ephemeral("CF-Tunnel-Host").unwrap();
        let injected_pub_v4: SocketAddr = "113.108.55.66:39482".parse().unwrap();

        let ep = Endpoint::builder(presets::Minimal)
            .clear_address_lookup()
            .relay_mode(RelayMode::Disabled)
            .secret_key(id.iroh_secret.clone())
            .alpns(vec![ALPN_OPENUU.to_vec()])
            .external_addr(injected_pub_v4)
            .bind()
            .await
            .unwrap();

        let ticket = OpenUUTicket::from_endpoint(&ep, &id, 39481);
        assert!(
            ticket.direct_addrs.contains(&injected_pub_v4),
            "injected STUN external IPv4 must appear in OpenUUTicket even when QAD is unavailable: {:?}",
            ticket.direct_addrs
        );
        assert_eq!(ticket.cert_fingerprint, id.cert_fingerprint);
        let cand = ticket.analyze_candidates();
        assert!(cand.has_public_ipv4);
        assert_eq!(cand.nat_type_hint, "cone");
        ep.close().await;
    }

    #[test]
    fn ticket_candidate_analysis_distinguishes_cone_symmetric_and_ipv6() {
        let id = DeviceIdentity::ephemeral("Diag-Host").unwrap();
        let sym_ticket = OpenUUTicket {
            v: 1,
            endpoint_id: id.endpoint_id_str(),
            device_id: id.device_id.clone(),
            device_name: id.device_name.clone(),
            device_code: id.device_code.clone(),
            relay_urls: vec!["https://openuu-relay.1kb.ren/".to_string()],
            direct_addrs: vec![
                "113.108.55.66:51001".parse().unwrap(),
                "113.108.55.66:51002".parse().unwrap(),
                "113.108.55.66:39482".parse().unwrap(),
                "192.168.1.10:39482".parse().unwrap(),
            ],
            lan_quic_port: 39481,
            cert_fingerprint: String::new(),
        };
        let sym = sym_ticket.analyze_candidates();
        assert!(!sym.has_global_ipv6);
        assert!(sym.has_public_ipv4);
        assert_eq!(sym.nat_type_hint, "symmetric");

        let multi_exit = OpenUUTicket {
            direct_addrs: vec![
                "113.108.55.66:51001".parse().unwrap(),
                "113.108.55.67:51001".parse().unwrap(),
            ],
            ..sym_ticket.clone()
        };
        assert_eq!(multi_exit.analyze_candidates().nat_type_hint, "multi_exit");

        let v6_ticket = OpenUUTicket {
            direct_addrs: vec![
                "[240e:390:1234::88]:39482".parse().unwrap(),
                "192.168.1.10:39482".parse().unwrap(),
            ],
            ..sym_ticket
        };
        let v6_only = v6_ticket.analyze_candidates();
        assert!(v6_only.has_global_ipv6);
        assert!(!v6_only.has_public_ipv4);
        assert_eq!(v6_only.nat_type_hint, "unknown");
    }

    #[test]
    fn custom_ip_ca_is_disabled_by_default_and_ignores_unconfigured_origins() {
        let defaults = WanConfig::default();
        assert!(defaults.coord_url.is_empty());
        assert!(defaults.relay_url.is_empty());
        assert!(CUSTOM_IP_CA.is_none());
        assert!(!uses_custom_ip_ca("http://203.0.113.10"));
        assert!(!uses_custom_ip_ca("https://203.0.113.10"));
        assert!(!uses_custom_ip_ca("https://203.0.113.10:8443"));
        assert!(!uses_custom_ip_ca("https://relay.example.org"));
        assert!(custom_relay_tls().is_none());
    }

    #[test]
    fn coord_http_status_classification_separates_block_from_auth_error() {
        assert!(build_http_client(false, false).is_ok());
        assert!(check_coord_http_status(200).is_ok());
        assert!(matches!(
            check_coord_http_status(404),
            Err(OpenUUError::PairingRejected(ref m)) if m == UNIFIED_AUTH_OR_CODE_ERR
        ));
        assert!(matches!(
            check_coord_http_status(401),
            Err(OpenUUError::PairingRejected(ref m)) if m == UNIFIED_AUTH_OR_CODE_ERR
        ));
        assert!(matches!(
            check_coord_http_status(429),
            Err(OpenUUError::PairingRejected(ref m)) if m == RATE_LIMIT_ERR
        ));
        assert!(matches!(
            check_coord_http_status(403),
            Err(OpenUUError::Wan(ref m)) if m.contains("403")
        ));
        assert!(matches!(
            check_coord_http_status(502),
            Err(OpenUUError::Wan(ref m)) if m.contains("502")
        ));
    }

    #[test]
    fn physical_lan_sorts_ahead_of_vpn_virtual_private_ips() {
        let vpn_ip: IpAddr = "10.8.0.11".parse().unwrap();
        let lan_ip: IpAddr = "192.168.110.201".parse().unwrap();
        let mut addrs = vec![
            SocketAddr::new(vpn_ip, 39482),
            SocketAddr::new(lan_ip, 39482),
        ];
        sort_direct_addrs(&mut addrs, &[vpn_ip]);
        assert_eq!(addrs[0].ip(), lan_ip);
        assert_eq!(addrs[1].ip(), vpn_ip);
    }

    #[tokio::test]
    async fn format_reqwest_error_unwraps_underlying_connect_source() {
        let client = build_http_client(false, false).unwrap();
        let err = client
            .get("http://127.0.0.1:1/unreachable")
            .send()
            .await
            .expect_err("port 1 should fail to connect");
        let msg = format_reqwest_error(&err);
        assert!(
            msg.contains("无法建立网络连接") || msg.contains("连接或响应超时"),
            "unexpected summary: {msg}"
        );
        assert!(msg.contains("127.0.0.1:1"), "should retain URL context: {msg}");
    }

    #[test]
    fn coord_bootstrap_response_deserializes_with_and_without_optional_fields() {
        let full = r#"{
            "ok": true,
            "coord_url": "https://coord.example.cn",
            "relay_urls": ["https://relay-bj.example.cn", "https://relay-sz.example.cn"],
            "enable_public_fallback": false,
            "direct_domains": ["example.cn"]
        }"#;
        let parsed: CoordBootstrapResponse = serde_json::from_str(full).unwrap();
        assert!(parsed.ok);
        assert_eq!(parsed.coord_url, "https://coord.example.cn");
        assert_eq!(
            parsed.relay_urls,
            vec![
                "https://relay-bj.example.cn".to_string(),
                "https://relay-sz.example.cn".to_string()
            ]
        );
        assert!(!parsed.enable_public_fallback);
        assert_eq!(parsed.direct_domains, vec!["example.cn".to_string()]);

        let minimal = r#"{"ok": true}"#;
        let parsed_min: CoordBootstrapResponse = serde_json::from_str(minimal).unwrap();
        assert!(parsed_min.ok);
        assert!(!parsed_min.enable_public_fallback);
        assert!(parsed_min.relay_urls.is_empty());
    }

    #[test]
    fn fixed_port_forwarding_candidate_uses_only_the_bound_host_port() {
        let mut stun = StunProbeOutcome {
            bound_v4_port: 39482,
            external_addrs: vec![
                "203.0.113.10:51001".parse().unwrap(),
                "203.0.113.10:51002".parse().unwrap(),
            ],
            symmetric_nat: true,
            nat_mapping_delta: None,
            ..Default::default()
        };
        let forwarded: SocketAddr = "203.0.113.10:39482".parse().unwrap();
        assert!(stun.advertised_addrs(39482).any(|addr| addr == forwarded));
        assert!(stun.advertised_addrs(0).eq(stun.external_addrs.iter().copied()));
        assert!(stun
            .advertised_addrs(50000)
            .eq(stun.external_addrs.iter().copied()));

        stun.external_addrs.extend(
            (51003..=51008).map(|port| SocketAddr::new(forwarded.ip(), port)),
        );
        let all_addrs: Vec<_> = stun.advertised_addrs(39482).collect();
        assert_eq!(all_addrs.len(), MAX_STUN_EXTERNAL_ADDRS);
        assert_eq!(all_addrs.last(), Some(&forwarded));

        stun.external_addrs[1] = "203.0.113.11:51002".parse().unwrap();
        assert!(stun
            .advertised_addrs(39482)
            .eq(stun.external_addrs.iter().copied()));
    }

    #[test]
    fn symmetric_nat_prediction_detects_sequential_and_strided_ports_and_caps_addrs() {
        // Ascending +1 symmetric NAT across two STUN observations
        let obs_seq = vec![
            (
                "223.5.5.5".parse().unwrap(),
                "113.108.55.66:51001".parse().unwrap(),
            ),
            (
                "119.29.29.29".parse().unwrap(),
                "113.108.55.66:51002".parse().unwrap(),
            ),
        ];
        let (addrs, is_sym, delta) = build_stun_external_addrs(&obs_seq);
        assert!(is_sym);
        assert_eq!(delta, Some(1));
        assert!(addrs.len() <= MAX_STUN_EXTERNAL_ADDRS);
        assert!(!addrs.contains(&"113.108.55.66:39482".parse().unwrap()));
        assert!(addrs.contains(&"113.108.55.66:51003".parse().unwrap()));
        assert!(addrs.contains(&"113.108.55.66:51004".parse().unwrap()));
        assert!(addrs.contains(&"113.108.55.66:51005".parse().unwrap()));
        assert!(addrs.contains(&"113.108.55.66:51000".parse().unwrap()));

        // Strided -2 symmetric NAT across three STUN observations
        let obs_stride = vec![
            (
                "1.1.1.1".parse().unwrap(),
                "113.108.55.66:52010".parse().unwrap(),
            ),
            (
                "8.8.8.8".parse().unwrap(),
                "113.108.55.66:52008".parse().unwrap(),
            ),
            (
                "9.9.9.9".parse().unwrap(),
                "113.108.55.66:52006".parse().unwrap(),
            ),
        ];
        let (addrs_neg, is_sym_neg, delta_neg) = build_stun_external_addrs(&obs_stride);
        assert!(is_sym_neg);
        assert_eq!(delta_neg, Some(-2));
        assert!(addrs_neg.contains(&"113.108.55.66:52004".parse().unwrap()));
        assert!(addrs_neg.contains(&"113.108.55.66:52002".parse().unwrap()));
        assert!(addrs_neg.contains(&"113.108.55.66:52012".parse().unwrap()));
    }

    #[test]
    fn ticket_to_endpoint_addr_expands_symmetric_stride_and_caps_total() {
        let id = DeviceIdentity::ephemeral("Sym-Ticket").unwrap();
        let ticket = OpenUUTicket {
            v: 1,
            endpoint_id: id.endpoint_id_str(),
            device_id: id.device_id.clone(),
            device_name: id.device_name.clone(),
            device_code: id.device_code.clone(),
            relay_urls: vec!["https://relay.example.org/".to_string()],
            direct_addrs: vec![
                "113.108.55.66:51001".parse().unwrap(),
                "113.108.55.66:51003".parse().unwrap(),
                "113.108.55.66:39482".parse().unwrap(),
            ],
            lan_quic_port: 39481,
            cert_fingerprint: String::new(),
        };
        let ep_addr = ticket.to_endpoint_addr(&[]).unwrap();
        let ips: Vec<SocketAddr> = ep_addr.ip_addrs().copied().collect();
        assert!(ips.len() <= MAX_TICKET_IP_ADDRS);
        assert!(ips.contains(&"113.108.55.66:51005".parse().unwrap()));
        assert!(ips.contains(&"113.108.55.66:51007".parse().unwrap()));
        assert!(ips.contains(&"113.108.55.66:50999".parse().unwrap()));
    }

    #[test]
    fn rank_healthy_relay_probes_sorts_by_lowest_rtt_and_preserves_qad_mode() {
        let slow_direct = RelayUrl::from_str("https://relay-hk.example.com/").unwrap();
        let fast_cf = RelayUrl::from_str("https://relay.example.org/").unwrap();
        let mut cf_headers = reqwest::header::HeaderMap::new();
        cf_headers.insert("cf-ray", "999999999-SJC".parse().unwrap());

        let ranked = rank_healthy_relay_probes(vec![
            (0, 145, build_relay_config(slow_direct.clone(), None, "")),
            (
                1,
                28,
                build_relay_config(fast_cf.clone(), Some(&cf_headers), "tok1"),
            ),
        ]);
        assert_eq!(ranked.len(), 2);
        assert_eq!(ranked[0].url, fast_cf);
        assert!(ranked[0].quic.is_none());
        assert_eq!(ranked[0].auth_token.as_deref(), Some("tok1"));
        assert_eq!(ranked[1].url, slow_direct);
        assert!(ranked[1].quic.is_some());
    }

    #[tokio::test]
    async fn relay_health_probe_accepts_healthz_when_ping_returns_404() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let srv = tokio::spawn(async move {
            for _ in 0..3 {
                let Ok((mut sock, _)) = listener.accept().await else {
                    break;
                };
                let mut buf = [0u8; 1024];
                let n = sock.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let resp = if req.starts_with("GET /healthz ") {
                    "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
                } else {
                    "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                };
                let _ = sock.write_all(resp.as_bytes()).await;
            }
        });
        let relay_url = RelayUrl::from_str(&format!("http://{addr}")).unwrap();
        let cfgs = probe_reachable_relay_configs(&[relay_url.clone()], false, "tok-test").await;
        assert_eq!(cfgs.len(), 1);
        assert_eq!(cfgs[0].url, relay_url);
        assert_eq!(cfgs[0].auth_token.as_deref(), Some("tok-test"));
        srv.abort();
    }

    #[test]
    fn tailscale_v4_and_v6_allowed_and_prioritized() {
        let ts_v4: IpAddr = "100.100.1.2".parse().unwrap();
        let ts_v6: IpAddr = "fd7a:115c:a1e0::1234".parse().unwrap();
        let pub_v6: IpAddr = "2409:8a55:1::1".parse().unwrap();
        let pub_v4: IpAddr = "113.108.55.66".parse().unwrap();
        let lan_v4: IpAddr = "192.168.1.10".parse().unwrap();
        let clash_v6: IpAddr = "fdfe:dcba:9876::1".parse().unwrap();
        let fake_v4: IpAddr = "198.18.0.1".parse().unwrap();

        assert!(!is_unusable_direct_ip(ts_v4));
        assert!(!is_unusable_direct_ip(ts_v6));
        assert!(is_unusable_direct_ip(clash_v6));
        assert!(is_unusable_direct_ip(fake_v4));

        assert_eq!(addr_priority(pub_v6), 0);
        assert_eq!(addr_priority(ts_v4), 1);
        assert_eq!(addr_priority(ts_v6), 1);
        assert_eq!(addr_priority(pub_v4), 2);
        assert_eq!(addr_priority(lan_v4), 3);

        let mut addrs = vec![
            SocketAddr::new(lan_v4, 39481),
            SocketAddr::new(pub_v4, 39481),
            SocketAddr::new(ts_v4, 39481),
            SocketAddr::new(pub_v6, 39481),
        ];
        sort_direct_addrs(&mut addrs, &[]);
        assert_eq!(addrs[0].ip(), pub_v6);
        assert_eq!(addrs[1].ip(), ts_v4);
        assert_eq!(addrs[2].ip(), pub_v4);
        assert_eq!(addrs[3].ip(), lan_v4);
    }

    #[test]
    fn multi_exit_keeps_measured_pairs_without_synthesizing_ports() {
        let first: SocketAddr = "113.108.55.66:51001".parse().unwrap();
        let second: SocketAddr = "113.108.55.67:51001".parse().unwrap();
        for replies in [[first, second, first], [first, first, second], [first, second, second]] {
            let mut result = StunProbeOutcome::from_mappings(3, replies);
            result.bound_v4_port = 39482;
            assert_eq!(result.servers_responded, 3);
            assert_eq!(result.nat_type_code(), "multi_exit");
            assert!(!result.symmetric_nat);
            assert!(result.advertised_addrs(39482).eq([first, second]));
        }
        let different_port = SocketAddr::new(second.ip(), 51002);
        let split = StunProbeOutcome::from_mappings(2, [first, different_port]);
        assert_eq!(split.nat_type_code(), "multi_exit");
        assert_eq!(split.external_addrs, [first, different_port]);
        let varying = StunProbeOutcome::from_mappings(2, [second, different_port]);
        assert_eq!(varying.nat_type_code(), "symmetric");
        let stable = StunProbeOutcome::from_mappings(2, [first, first]);
        assert_eq!(stable.nat_type_code(), "cone");
        assert_eq!(stable.external_addrs, [first]);
        let incomplete = StunProbeOutcome::from_mappings(3, [
            first, "192.168.1.10:51001".parse().unwrap(), "113.108.55.67:0".parse().unwrap(),
        ]);
        assert_eq!(incomplete.nat_type_code(), "unknown");
        assert_eq!(incomplete.external_addrs, [first]);
    }

    #[test]
    fn incomplete_stun_samples_do_not_determine_nat_type() {
        let mut outcome = StunProbeOutcome {
            bound_v4_port: 39482,
            ..Default::default()
        };
        assert_eq!(outcome.nat_type_code(), "unknown");
        outcome.servers_queried = 1;
        assert_eq!(outcome.nat_type_code(), "unknown");
        outcome.servers_queried = 2;
        assert_eq!(outcome.nat_type_code(), "udp_blocked");
        outcome
            .external_addrs
            .push("113.108.12.34:5050".parse().unwrap());
        outcome.servers_responded = 1;
        assert_eq!(outcome.nat_type_code(), "unknown");
        outcome.servers_responded = 2;
        assert_eq!(outcome.nat_type_code(), "cone");
        outcome.symmetric_nat = true;
        assert_eq!(outcome.nat_type_code(), "symmetric");
    }

    #[test]
    fn public_quic_keeps_both_families_and_preserves_iroh_mapping_ports() {
        let id = DeviceIdentity::ephemeral("two-families").unwrap();
        let mut ticket = OpenUUTicket {
            v: 1,
            endpoint_id: id.endpoint_id_str(),
            device_id: id.device_id,
            device_name: id.device_name,
            device_code: id.device_code,
            relay_urls: vec![],
            direct_addrs: [
                "203.0.113.1:1",
                "198.18.0.1:2",
                "10.1.1.1:3",
                "[::1]:4",
                "[240e:390::1]:5050",
                "[240e:390::2]:5051",
                "203.113.0.2:5052",
                "203.113.0.2:5053",
                "[::ffff:203.113.0.2]:5054",
            ]
            .map(|a| a.parse().unwrap())
            .to_vec(),
            lan_quic_port: 39481,
            cert_fingerprint: id.cert_fingerprint,
        };
        let direct = |s: &str| s.parse::<SocketAddr>().unwrap();
        let v4 = direct("203.113.0.2:39481");
        let v6 = direct("[240e:390::1]:39481");
        assert_eq!(ticket.public_quic_candidates(|_| true), vec![v6, v4]);
        let addr = ticket.to_endpoint_addr(&[]).unwrap();
        for sa in &ticket.direct_addrs[4..8] {
            assert!(addr.ip_addrs().any(|a| a == sa));
        }
        ticket
            .direct_addrs
            .retain(|a| a.ip().to_canonical().is_ipv4());
        assert_eq!(ticket.public_quic_candidates(|_| true), vec![v4]);
        ticket.direct_addrs.push(direct("113.108.12.34:21"));
        assert_eq!(
            ticket.public_quic_candidates(|_| true),
            vec![v4, direct("113.108.12.34:39481")]
        );
        ticket.direct_addrs.push(v6);
        assert_eq!(ticket.public_quic_candidates(|_| true), vec![v6, v4]);
        ticket.lan_quic_port = 0;
        assert!(ticket.public_quic_candidates(|_| true).is_empty());
    }
}
