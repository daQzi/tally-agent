use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr};
use std::sync::{Arc, Mutex};

use mdns_sd::{ServiceDaemon, ServiceEvent, ServiceInfo};
use serde::{Deserialize, Serialize};
use tracing::{debug, warn};

use crate::error::{OpenUUError, Result};
use crate::identity::normalize_device_code;
use crate::protocol::PROTOCOL_VERSION;
use crate::wan::is_virtual_interface_name;

pub const SERVICE_TYPE: &str = "_openuu._udp.local.";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DiscoveredPeer {
    pub device_id: String,
    pub device_name: String,
    pub os: String,
    pub addresses: Vec<IpAddr>,
    pub port: u16,
    pub protocol_version: u32,
    #[serde(default)]
    pub device_code: String,
    #[serde(default)]
    pub endpoint_id: String,
}

pub struct DiscoveryService {
    daemon: ServiceDaemon,
    browser: Arc<Mutex<BrowserState>>,
    registered_fullname: Mutex<Option<String>>,
}

#[derive(Default)]
struct BrowserState {
    peers: HashMap<String, DiscoveredPeer>,
    generation: u64,
    browsing: bool,
}

impl DiscoveryService {
    pub fn new() -> Result<Self> {
        let daemon = ServiceDaemon::new()
            .map_err(|e| OpenUUError::Discovery(format!("mdns daemon init failed: {e}")))?;
        if let Ok(ifaces) = if_addrs::get_if_addrs() {
            let disabled = select_mdns_disabled_interfaces(
                ifaces.iter().map(|iface| (iface.name.as_str(), iface.is_loopback())),
            );
            for name in disabled {
                if let Err(e) = daemon.disable_interface(name.as_str()) {
                    debug!("mdns disable_interface({name}) ignored: {e}");
                }
            }
        }
        Ok(Self {
            daemon,
            browser: Arc::default(),
            registered_fullname: Mutex::new(None),
        })
    }

    /// Advertise this device as a OpenUU Host on the LAN.
    pub fn advertise(
        &self,
        device_id: &str,
        device_name: &str,
        os: &str,
        port: u16,
    ) -> Result<()> {
        self.advertise_ext(device_id, device_name, os, port, "", "")
    }

    /// Advertise this device on the LAN including its 9-digit WAN device code and Ed25519 EndpointId
    /// so same-LAN peers entering a 9-digit code automatically take the <2ms LAN fast path!
    pub fn advertise_ext(
        &self,
        device_id: &str,
        device_name: &str,
        os: &str,
        port: u16,
        device_code: &str,
        endpoint_id: &str,
    ) -> Result<()> {
        let instance_name = format!("openuu-{}", &device_id[..device_id.len().min(8)]);
        let host_label = format!("{instance_name}.local.");
        let mut props = HashMap::new();
        props.insert("v".to_string(), PROTOCOL_VERSION.to_string());
        props.insert("id".to_string(), device_id.to_string());
        props.insert("name".to_string(), device_name.to_string());
        props.insert("os".to_string(), os.to_string());
        if !device_code.is_empty() {
            props.insert("code".to_string(), device_code.to_string());
        }
        if !endpoint_id.is_empty() {
            props.insert("pk".to_string(), endpoint_id.to_string());
        }

        let service_info = ServiceInfo::new(
            SERVICE_TYPE,
            &instance_name,
            &host_label,
            "",
            port,
            Some(props),
        )
        .map_err(|e| OpenUUError::Discovery(format!("service info failed: {e}")))?
        .enable_addr_auto();

        let fullname = service_info.get_fullname().to_string();
        self.daemon
            .register(service_info)
            .map_err(|e| OpenUUError::Discovery(format!("mdns register failed: {e}")))?;
        *self.registered_fullname.lock().unwrap() = Some(fullname);
        Ok(())
    }

    /// Start browsing for OpenUU Hosts on the LAN in a background thread.
    pub fn start_browsing(&self, self_device_id: Option<String>) -> Result<()> {
        let mut state = self.browser.lock().unwrap();
        if state.browsing {
            return Ok(());
        }
        let receiver = self
            .daemon
            .browse(SERVICE_TYPE)
            .map_err(|e| OpenUUError::Discovery(format!("mdns browse failed: {e}")))?;
        state.browsing = true;
        state.generation += 1;
        state.peers.clear();
        let generation = state.generation;
        drop(state);
        let browser = Arc::clone(&self.browser);

        std::thread::spawn(move || {
            while let Ok(event) = receiver.recv() {
                match event {
                    ServiceEvent::ServiceResolved(info) => {
                        let props = info.get_properties();
                        let device_id = props
                            .get_property_val_str("id")
                            .unwrap_or_default()
                            .to_string();
                        if device_id.is_empty() {
                            continue;
                        }
                        if self_device_id.as_deref() == Some(device_id.as_str()) {
                            continue;
                        }
                        let device_name = props
                            .get_property_val_str("name")
                            .unwrap_or_else(|| info.get_fullname())
                            .to_string();
                        let os = props
                            .get_property_val_str("os")
                            .unwrap_or("unknown")
                            .to_string();
                        let protocol_version = props
                            .get_property_val_str("v")
                            .and_then(|v| v.parse::<u32>().ok())
                            .unwrap_or(1);
                        let device_code = props
                            .get_property_val_str("code")
                            .unwrap_or_default()
                            .to_string();
                        let endpoint_id = props
                            .get_property_val_str("pk")
                            .unwrap_or_default()
                            .to_string();
                        let interfaces = if_addrs::get_if_addrs().unwrap_or_default();
                        let physical_subnets: Vec<_> = interfaces.iter().filter_map(|interface| {
                            if interface.is_loopback() || is_virtual_interface_name(&interface.name) {
                                return None;
                            }
                            match &interface.addr {
                                if_addrs::IfAddr::V4(addr) if !addr.ip.is_link_local() => {
                                    Some((addr.ip, addr.netmask))
                                }
                                _ => None,
                            }
                        }).collect();
                        let addresses = prioritize_lan_addresses(
                            info.get_addresses().iter().copied(),
                            &physical_subnets,
                        );
                        let peer = DiscoveredPeer {
                            device_id: device_id.clone(),
                            device_name,
                            os,
                            addresses,
                            port: info.get_port(),
                            protocol_version,
                            device_code,
                            endpoint_id,
                        };
                        debug!("Discovered OpenUU peer: {:?}", peer);
                        let mut state = browser.lock().unwrap();
                        if state.browsing && state.generation == generation {
                            state.peers.insert(device_id, peer);
                        }
                    }
                    ServiceEvent::ServiceRemoved(_ty, fullname) => {
                        let mut state = browser.lock().unwrap();
                        if state.browsing && state.generation == generation {
                            state.peers.retain(|_, p| !fullname.contains(&p.device_id[..p.device_id.len().min(8)]));
                        }
                    }
                    ServiceEvent::SearchStopped(_) => break,
                    _ => {}
                }
            }
            let mut state = browser.lock().unwrap();
            if state.generation == generation && state.browsing {
                state.browsing = false;
                warn!("mDNS browse loop exited");
            }
        });

        Ok(())
    }

    /// Stop sending discovery queries and keep the results for LAN connections until the next scan.
    pub fn stop_browsing(&self) -> Result<()> {
        let mut state = self.browser.lock().unwrap();
        if state.browsing {
            self.daemon
                .stop_browse(SERVICE_TYPE)
                .map_err(|e| OpenUUError::Discovery(format!("mdns stop browse failed: {e}")))?;
            state.browsing = false;
        }
        Ok(())
    }

    pub fn list_peers(&self) -> Vec<DiscoveredPeer> {
        self.browser
            .lock()
            .map(|state| state.peers.values().cloned().collect())
            .unwrap_or_default()
    }

    pub fn clear_peers(&self) {
        if let Ok(mut state) = self.browser.lock() {
            state.peers.clear();
        }
    }

    pub fn find_peer_by_code_or_id(&self, query: &str) -> Option<DiscoveredPeer> {
        let norm_code = normalize_device_code(query);
        self.browser.lock().ok().and_then(|state| {
            state.peers
                .values()
                .find(|p| {
                    p.device_id == query
                        || (!p.endpoint_id.is_empty() && p.endpoint_id == query)
                        || (norm_code.len() == 9 && p.device_code == norm_code)
                })
                .cloned()
        })
    }
}

impl Drop for DiscoveryService {
    fn drop(&mut self) {
        if let Some(fullname) = self.registered_fullname.lock().ok().and_then(|mut g| g.take()) {
            if let Ok(rx) = self.daemon.unregister(&fullname) {
                let _ = rx.recv_timeout(std::time::Duration::from_millis(180));
            }
        }
        if let Ok(rx) = self.daemon.shutdown() {
            let _ = rx.recv_timeout(std::time::Duration::from_millis(150));
        }
    }
}

fn is_mdns_excluded_interface(name: &str, is_loopback: bool) -> bool {
    if is_loopback || is_virtual_interface_name(name) {
        return true;
    }
    let lower = name.to_ascii_lowercase();
    lower.starts_with("anpi")
        || lower.starts_with("tailscale")
        || lower.starts_with("zt")
        || lower.starts_with("wintun")
        || lower.starts_with("singtun")
        || lower.starts_with("lo")
        || lower.contains("clash")
        || lower.contains("mihomo")
        || lower.contains("sing-box")
        || lower.contains("surge")
        || lower.contains("wireguard")
}

fn select_mdns_disabled_interfaces<'a>(
    ifaces: impl IntoIterator<Item = (&'a str, bool)>,
) -> Vec<String> {
    let mut has_physical = false;
    let mut excluded = Vec::new();
    for (name, is_loopback) in ifaces {
        if is_mdns_excluded_interface(name, is_loopback) {
            if !excluded.iter().any(|existing: &String| existing == name) {
                excluded.push(name.to_string());
            }
        } else {
            has_physical = true;
        }
    }
    if has_physical {
        excluded
    } else {
        Vec::new()
    }
}

// OpenUU #33 prefers usable local addresses over proxy/overlay entries in mDNS.
fn prioritize_lan_addresses(
    addresses: impl IntoIterator<Item = IpAddr>,
    physical_subnets: &[(Ipv4Addr, Ipv4Addr)],
) -> Vec<IpAddr> {
    let mut addresses: Vec<_> = addresses
        .into_iter()
        .filter(|ip| !ip.is_loopback() && !ip.is_unspecified() && !ip.is_multicast())
        .collect();
    addresses.sort_unstable_by_key(|&ip| {
        let priority = match ip {
            IpAddr::V4(v4) => {
                let [a, b, ..] = v4.octets();
                if v4.is_link_local() || (a == 198 && matches!(b, 18 | 19)) {
                    5
                } else if a == 100 && (64..=127).contains(&b) {
                    4
                } else if physical_subnets.iter().any(|&(local, mask)| {
                    let mask = u32::from(mask);
                    mask != 0 && (u32::from(local) & mask) == (u32::from(v4) & mask)
                }) {
                    0
                } else if v4.is_private() {
                    2
                } else {
                    1
                }
            }
            IpAddr::V6(v6) if v6.is_unicast_link_local() => 6,
            IpAddr::V6(v6) if v6.segments()[0..3] == [0xfd7a, 0x115c, 0xa1e0] => 4,
            IpAddr::V6(_) => 3,
        };
        (priority, ip)
    });
    addresses.dedup();
    addresses
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn browse_round_retains_results_until_restarted() {
        let discovery = DiscoveryService::new().unwrap();
        discovery.start_browsing(None).unwrap();
        discovery.browser.lock().unwrap().peers.insert(
            "test-host".into(),
            DiscoveredPeer {
                device_id: "test-host".into(),
                device_name: "Test Host".into(),
                os: "macos".into(),
                addresses: vec!["192.168.1.2".parse().unwrap()],
                port: 4444,
                protocol_version: PROTOCOL_VERSION,
                device_code: String::new(),
                endpoint_id: String::new(),
            },
        );

        discovery.start_browsing(None).unwrap();
        assert!(discovery.find_peer_by_code_or_id("test-host").is_some());
        discovery.stop_browsing().unwrap();
        discovery.stop_browsing().unwrap();
        assert!(!discovery.browser.lock().unwrap().browsing);
        assert!(discovery.find_peer_by_code_or_id("test-host").is_some());

        discovery.start_browsing(None).unwrap();
        assert!(discovery.browser.lock().unwrap().browsing);
        assert!(discovery.find_peer_by_code_or_id("test-host").is_none());
    }

    #[test]
    fn prefers_interface_subnets_and_keeps_other_usable_addresses() {
        let ips = [
            "fe80::1", "198.19.0.8", "100.100.0.2", "127.0.0.1", "fd00::2",
            "172.18.0.3", "10.3.20.4", "169.254.0.2", "10.3.20.4",
        ].map(|ip| ip.parse::<IpAddr>().unwrap());
        let sorted = prioritize_lan_addresses(
            ips,
            &[(Ipv4Addr::new(10, 3, 1, 9), Ipv4Addr::new(255, 255, 0, 0))],
        );
        assert_eq!(sorted, [ips[6], ips[5], ips[4], ips[2], ips[7], ips[1], ips[0]]);
    }

    #[test]
    fn disables_virtual_mdns_interfaces_only_when_physical_exists() {
        let disabled = select_mdns_disabled_interfaces([
            ("lo0", true),
            ("en0", false),
            ("utun3", false),
            ("utun3", false),
            ("awdl0", false),
            ("llw0", false),
            ("anpi0", false),
            ("tailscale0", false),
            ("docker0", false),
            ("wg0", false),
        ]);
        assert_eq!(
            disabled,
            vec!["lo0", "utun3", "awdl0", "llw0", "anpi0", "tailscale0", "docker0", "wg0"]
        );

        let fallback = select_mdns_disabled_interfaces([
            ("lo0", true),
            ("utun0", false),
            ("docker0", false),
        ]);
        assert!(fallback.is_empty());
    }
}
