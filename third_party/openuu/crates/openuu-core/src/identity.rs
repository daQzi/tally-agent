use std::collections::HashMap;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock, RwLock};
use std::time::{SystemTime, UNIX_EPOCH};

use base64::engine::general_purpose::STANDARD as BASE64_STD;
use base64::Engine;
use iroh::SecretKey;
use rand::Rng;
use rcgen::{CertificateParams, KeyPair};
use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::error::{OpenUUError, Result};

#[path = "../../../../../shared/network/endpoints.rs"]
mod network;

pub(crate) fn managed_endpoints() -> &'static network::Endpoints {
    network::endpoints()
}

fn default_coord_url() -> String {
    network::endpoints().coord_url.clone()
}

fn default_relay_url() -> String {
    network::endpoints().relay_url.clone()
}

pub(crate) fn cloud_config() -> (&'static str, &'static str) {
    let ep = network::endpoints();
    (ep.cloud_url.trim(), ep.cloud_entitlement_pubkey.trim())
}

pub(crate) fn is_cloud_managed_build() -> bool {
    !network::endpoints().cloud_url.trim().is_empty()
}

fn deserialize_null_string<'de, D>(deserializer: D) -> std::result::Result<String, D::Error>
where
    D: serde::Deserializer<'de>,
{
    Ok(Option::<String>::deserialize(deserializer)?.unwrap_or_default())
}

fn default_udp_relay_enabled() -> bool {
    true
}

fn default_udp_relay_port() -> u16 {
    7842
}

/// Effective settings for the current transport runtime.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WanConfig {
    #[serde(default = "default_coord_url")]
    pub coord_url: String,
    #[serde(default = "default_relay_url")]
    pub relay_url: String,
    #[serde(default, deserialize_with = "deserialize_null_string")]
    pub relay_auth_token: String,
    #[serde(default)]
    pub enable_public_fallback: bool,
    #[serde(default)]
    pub allow_insecure_tls: bool,
    /// Pure direct mode: strictly forbid any relay traffic (LAN / Tailscale / IPv6 / direct hole-punch only).
    #[serde(default)]
    pub direct_only_no_relay: bool,
    /// Ops-controlled switch: whether Stage 3 TUR1 UDP relay acceleration is permitted.
    #[serde(default = "default_udp_relay_enabled")]
    pub udp_relay_enabled: bool,
    /// UDP port on the relay server serving TUR1 UDP relay (0 = disabled).
    #[serde(default = "default_udp_relay_port")]
    pub udp_relay_port: u16,
}

impl Default for WanConfig {
    fn default() -> Self {
        Self {
            coord_url: default_coord_url(),
            relay_url: default_relay_url(),
            relay_auth_token: network::endpoints().relay_auth_token.clone(),
            enable_public_fallback: false,
            allow_insecure_tls: false,
            direct_only_no_relay: false,
            udp_relay_enabled: default_udp_relay_enabled(),
            udp_relay_port: default_udp_relay_port(),
        }
    }
}

impl WanConfig {
    pub(crate) fn managed(direct_only_no_relay: bool) -> Self {
        Self { direct_only_no_relay, ..Self::default() }
    }
}

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub(crate) struct NetworkOverride {
    pub coord_url: String,
    pub relay_url: String,
    pub relay_auth_token: String,
}

impl Default for NetworkOverride {
    fn default() -> Self {
        Self {
            coord_url: default_coord_url(),
            relay_url: default_relay_url(),
            relay_auth_token: String::new(),
        }
    }
}

impl NetworkOverride {
    pub fn normalized(mut self) -> Option<Self> {
        fn https_base_or_empty(value: &str) -> Option<String> {
            let trimmed = value.trim();
            if trimmed.is_empty() {
                return Some(String::new());
            }
            let url = reqwest::Url::parse(trimmed).ok()?;
            if url.scheme() != "https"
                || url.host().is_none()
                || !url.username().is_empty()
                || url.password().is_some()
                || url.query().is_some()
                || url.fragment().is_some()
                || url.port() == Some(0)
            {
                return None;
            }
            Some(url.as_str().trim_end_matches('/').to_owned())
        }

        self.coord_url = https_base_or_empty(&self.coord_url)?;
        self.relay_url = https_base_or_empty(&self.relay_url)?;
        self.relay_auth_token = self.relay_auth_token.trim().to_owned();
        (self.relay_auth_token.len() <= 1024
            && self.relay_auth_token.bytes().all(|byte| byte.is_ascii_graphic()))
        .then_some(self)
    }

    pub fn has_custom_override(&self) -> bool {
        let defaults = Self::default();
        self.coord_url != defaults.coord_url
            || self.relay_url != defaults.relay_url
            || !self.relay_auth_token.is_empty()
    }

    pub fn load(dir: &Path) -> Result<Self> {
        let raw = match fs::read(dir.join("network-override.json")) {
            Ok(raw) => raw,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Self::default()),
            Err(error) => return Err(error.into()),
        };
        serde_json::from_slice::<Self>(&raw)
            .ok()
            .and_then(Self::normalized)
            .ok_or_else(|| OpenUUError::Wan("invalid saved network settings".into()))
    }

    pub fn save(&self, dir: &Path) -> Result<()> {
        fs::create_dir_all(dir)?;
        let defaults = Self::default();
        let coord = (self.coord_url != defaults.coord_url).then_some(&self.coord_url);
        let relay = (self.relay_url != defaults.relay_url).then_some(&self.relay_url);
        #[derive(Serialize)]
        struct SavedOverride<'a> {
            #[serde(skip_serializing_if = "Option::is_none")]
            coord_url: Option<&'a String>,
            #[serde(skip_serializing_if = "Option::is_none")]
            relay_url: Option<&'a String>,
            #[serde(skip_serializing_if = "str::is_empty")]
            relay_auth_token: &'a str,
        }
        let serialized = serde_json::to_string_pretty(&SavedOverride {
            coord_url: coord,
            relay_url: relay,
            relay_auth_token: &self.relay_auth_token,
        })
        .map_err(|error| OpenUUError::Crypto(error.to_string()))?;
        write_atomic(&dir.join("network-override.json"), serialized.as_bytes())?;
        Ok(())
    }

    pub fn apply(&self, direct_only: bool) -> WanConfig {
        let defaults = WanConfig::managed(direct_only);
        let relay_auth_token = if self.relay_auth_token.is_empty()
            && self.relay_url == defaults.relay_url
        {
            defaults.relay_auth_token
        } else {
            self.relay_auth_token.clone()
        };
        WanConfig {
            coord_url: self.coord_url.clone(),
            relay_url: self.relay_url.clone(),
            relay_auth_token,
            ..defaults
        }
    }
}

/// Cloud-issued network routing & short-lived relay credentials applied strictly in memory.
/// Never overwrites a user's manual self-hosted `network-override.json`.
/// All fields are optional so callers can incrementally patch coord/direct_domains vs relay lease.
#[derive(Debug, Default, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub(crate) struct RuntimeRelayAuth {
    pub coord_url: Option<String>,
    pub relay_url: Option<String>,
    pub relay_urls: Option<Vec<String>>,
    pub relay_auth_token: Option<String>,
    pub relay_profile: Option<String>,
    pub udp_relay_enabled: Option<bool>,
    pub udp_relay_port: Option<u16>,
    pub cloud_url: Option<String>,
    pub cloud_bearer_token: Option<String>,
    pub direct_domains: Option<Vec<String>>,
    pub clear_relay: bool,
    pub clear_all: bool,
}

fn sanitize_direct_domain(raw: &str) -> String {
    let mut item = raw.trim().to_ascii_lowercase();
    while item.ends_with('.') {
        item.pop();
    }
    while let Some(stripped) = item.strip_prefix("*.") {
        item = stripped.to_string();
    }
    item
}

impl RuntimeRelayAuth {
    pub fn normalized(mut self) -> Option<Self> {
        fn https_base_or_empty(value: &str) -> Option<String> {
            let trimmed = value.trim();
            if trimmed.is_empty() {
                return Some(String::new());
            }
            let url = reqwest::Url::parse(trimmed).ok()?;
            if url.scheme() != "https"
                || url.host().is_none()
                || !url.username().is_empty()
                || url.password().is_some()
                || url.query().is_some()
                || url.fragment().is_some()
                || url.port() == Some(0)
            {
                return None;
            }
            Some(url.as_str().trim_end_matches('/').to_owned())
        }

        if let Some(ref c) = self.coord_url {
            self.coord_url = Some(https_base_or_empty(c)?);
        }
        if let Some(ref r) = self.relay_url {
            self.relay_url = Some(https_base_or_empty(r)?);
        }
        if let Some(urls) = self.relay_urls.take() {
            if urls.len() > 32 {
                return None;
            }
            let mut seen = Vec::new();
            for raw in urls {
                let norm = https_base_or_empty(&raw)?;
                if !norm.is_empty() && !seen.contains(&norm) {
                    seen.push(norm);
                }
            }
            self.relay_urls = Some(seen);
        }
        if let Some(ref u) = self.cloud_url {
            self.cloud_url = Some(https_base_or_empty(u)?);
        }
        if let Some(ref t) = self.relay_auth_token {
            let trimmed = t.trim().to_owned();
            if trimmed.len() > 1024 || !trimmed.bytes().all(|b| b.is_ascii_graphic()) {
                return None;
            }
            self.relay_auth_token = Some(trimmed);
        }
        if let Some(ref b) = self.cloud_bearer_token {
            let trimmed = b.trim().to_owned();
            if trimmed.len() > 2048 || !trimmed.bytes().all(|byte| byte.is_ascii_graphic()) {
                return None;
            }
            self.cloud_bearer_token = Some(trimmed);
        }
        if let Some(ref p) = self.relay_profile {
            let trimmed = p.trim().to_ascii_lowercase();
            if !matches!(trimmed.as_str(), "" | "free" | "economy" | "pro") {
                return None;
            }
            self.relay_profile = Some(trimmed);
        }
        if let Some(domains) = self.direct_domains.take() {
            let mut seen = Vec::new();
            for raw in domains {
                let d = sanitize_direct_domain(&raw);
                if d.is_empty() {
                    continue;
                }
                if d.len() > 253
                    || !d.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-' || c == b'.')
                {
                    return None;
                }
                if !seen.contains(&d) {
                    seen.push(d);
                }
            }
            self.direct_domains = Some(seen);
        }
        Some(self)
    }

    pub fn apply_in_memory(&self, identity: &mut DeviceIdentity) -> bool {
        if self.clear_all {
            identity.cloud_bearer_token.clear();
            identity.runtime_direct_domains = None;
            if let Some(dir) = identity.config_path.parent() {
                if let Ok(manual) = NetworkOverride::load(dir) {
                    if manual.has_custom_override() {
                        return false;
                    }
                }
            }
            identity.wan_config = WanConfig::managed(identity.wan_config.direct_only_no_relay);
            identity.sync_live_wan();
            return true;
        }
        if let Some(ref cloud_url) = self.cloud_url {
            if !cloud_url.is_empty() {
                identity.cloud_url = cloud_url.clone();
            }
        }
        if let Some(ref bearer) = self.cloud_bearer_token {
            identity.cloud_bearer_token = bearer.clone();
        }
        if let Some(dir) = identity.config_path.parent() {
            if let Ok(manual) = NetworkOverride::load(dir) {
                if manual.has_custom_override() {
                    return false;
                }
            }
        }
        if let Some(ref domains) = self.direct_domains {
            identity.runtime_direct_domains = Some(domains.clone());
        }
        let mut next = identity.wan_config.clone();
        if let Some(ref coord_url) = self.coord_url {
            next.coord_url = coord_url.clone();
        }
        if self.clear_relay {
            next.relay_url = default_relay_url();
            next.relay_auth_token = network::endpoints().relay_auth_token.clone();
            next.udp_relay_enabled = default_udp_relay_enabled();
            next.udp_relay_port = default_udp_relay_port();
        } else {
            if let Some(ref relay_urls) = self.relay_urls {
                let mut combined: Vec<String> = Vec::new();
                if let Some(ref primary) = self.relay_url {
                    if !primary.is_empty() {
                        combined.push(primary.clone());
                    }
                }
                for u in relay_urls {
                    if !u.is_empty() && !combined.contains(u) {
                        combined.push(u.clone());
                    }
                }
                if !combined.is_empty() {
                    next.relay_url = combined.join(",");
                } else if let Some(ref relay_url) = self.relay_url {
                    next.relay_url = relay_url.clone();
                }
            } else if let Some(ref relay_url) = self.relay_url {
                next.relay_url = relay_url.clone();
            }
            if let Some(ref relay_auth_token) = self.relay_auth_token {
                next.relay_auth_token = relay_auth_token.clone();
            }
            if let Some(udp_enabled) = self.udp_relay_enabled {
                next.udp_relay_enabled = udp_enabled;
            }
            if let Some(udp_port) = self.udp_relay_port {
                next.udp_relay_port = udp_port;
            }
        }
        identity.wan_config = next;
        identity.sync_live_wan();
        true
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct DeviceConfig {
    pub device_id: String,
    pub device_name: String,
    pub cert_pem: String,
    pub key_pem: String,
    #[serde(default)]
    pub iroh_secret_hex: String,
    #[serde(default)]
    pub device_code: String,
    #[serde(default)]
    pub wan_config: WanConfig,
    #[serde(default)]
    pub trusted_peers: HashMap<String, TrustedPeer>,
}

fn write_atomic(path: &Path, contents: &[u8]) -> std::io::Result<()> {
    let parent = path.parent().ok_or(std::io::ErrorKind::InvalidInput)?;
    let mut temporary = tempfile::NamedTempFile::new_in(parent)?;
    temporary.write_all(contents)?;
    temporary.as_file().sync_all()?;
    temporary.persist(path).map_err(|error| error.error)?;
    Ok(())
}

// Keep only the device identity in the recovery copy. Replaying a past list of
// trusted peers could silently re-enable a device the owner has since removed.
fn save_recovery_copy(path: &Path, config: &DeviceConfig) -> Result<()> {
    let mut recovery = config.clone();
    recovery.trusted_peers.clear();
    let bytes = serde_json::to_vec_pretty(&recovery)
        .map_err(|e| OpenUUError::Crypto(e.to_string()))?;
    write_atomic(&path.with_extension("recovery.json"), &bytes)?;
    Ok(())
}

fn write_identity_config(path: &Path, config: &DeviceConfig) -> Result<()> {
    let serialized = serde_json::to_vec_pretty(config)
        .map_err(|e| OpenUUError::Crypto(e.to_string()))?;
    write_atomic(path, &serialized)?;
    if let Err(error) = save_recovery_copy(path, config) {
        tracing::warn!(%error, "Could not refresh identity recovery copy");
    }
    Ok(())
}

fn read_identity_config(path: &Path) -> Result<(Vec<u8>, DeviceConfig)> {
    let raw = fs::read(path)?;
    match serde_json::from_slice(&raw) {
        Ok(config) => Ok((raw, config)),
        Err(error) if error.is_eof() || error.is_syntax() => {
            // Leave the original in place if recovery fails. I/O errors and
            // incompatible schemas are not evidence of a truncated write.
            let backup = fs::read(path.with_extension("recovery.json"))?;
            let mut cfg: DeviceConfig = serde_json::from_slice(&backup)
                .map_err(|e| OpenUUError::Crypto(format!("invalid recovery copy: {e}")))?;
            if cfg.device_id.is_empty()
                || decode_secret_hex(&cfg.iroh_secret_hex).is_none()
                || normalize_device_code(&cfg.device_code).len() != 9
                || pem_to_der(&cfg.cert_pem)?.is_empty()
                || pem_to_der(&cfg.key_pem)?.is_empty()
            {
                return Err(OpenUUError::Crypto("incomplete identity recovery copy".into()));
            }
            cfg.trusted_peers.clear();
            let restored = serde_json::to_vec_pretty(&cfg)
                .map_err(|e| OpenUUError::Crypto(e.to_string()))?;
            if fs::read(path)? != raw {
                return Err(OpenUUError::Crypto("identity changed during recovery".into()));
            }
            write_atomic(&path.with_extension("damaged.json"), &raw)?;
            write_atomic(path, &restored)?;
            tracing::warn!("Restored damaged identity.json; peers must pair again");
            Ok((restored, cfg))
        }
        Err(e) => Err(OpenUUError::Crypto(format!("invalid identity.json: {e}"))),
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TrustedPeer {
    pub device_id: String,
    pub device_name: String,
    #[serde(default)]
    pub cert_fingerprint: String,
    #[serde(default)]
    pub endpoint_id: String,
    #[serde(default)]
    pub device_code: String,
    #[serde(default)]
    pub last_relay_url: String,
    #[serde(default)]
    pub last_ticket: String,
    #[serde(default)]
    pub last_connected_ms: u64,
    #[serde(default)]
    pub last_tailscale_ip: String,
    #[serde(default)]
    pub last_lan_ip: String,
    /// Authenticated endpoint explicitly paired to this host using its PIN.
    #[serde(default)]
    pub inbound_endpoint_id: String,
}

#[derive(Debug, Clone)]
pub struct DeviceIdentity {
    pub device_id: String,
    pub device_name: String,
    pub cert_der: Vec<u8>,
    pub key_der: Vec<u8>,
    pub cert_fingerprint: String,
    pub iroh_secret: SecretKey,
    pub device_code: String,
    pub wan_config: WanConfig,
    pub(crate) live_wan: Arc<RwLock<WanConfig>>,
    pub config_path: PathBuf,
    pub trusted_peers: HashMap<String, TrustedPeer>,
    pub cloud_url: String,
    pub cloud_bearer_token: String,
    pub runtime_direct_domains: Option<Vec<String>>,
}

static GLOBAL_CONFIG_DIR: OnceLock<RwLock<Option<PathBuf>>> = OnceLock::new();
static GLOBAL_CACHE_DIR: OnceLock<RwLock<Option<PathBuf>>> = OnceLock::new();

/// Sets process-wide default config and cache directories (primarily for mobile sandboxes such as
/// iOS/Android where `dirs::config_dir()` and `std::env::temp_dir()` are unavailable or unwritable).
pub fn set_global_app_dirs(config_dir: Option<PathBuf>, cache_dir: Option<PathBuf>) {
    let cfg_lock = GLOBAL_CONFIG_DIR.get_or_init(|| RwLock::new(None));
    if let Ok(mut guard) = cfg_lock.write() {
        *guard = config_dir.filter(|p| !p.as_os_str().is_empty());
    }
    let cache_lock = GLOBAL_CACHE_DIR.get_or_init(|| RwLock::new(None));
    if let Ok(mut guard) = cache_lock.write() {
        *guard = cache_dir.filter(|p| !p.as_os_str().is_empty());
    }
}

/// Returns the configured cache directory override, falling back to `std::env::temp_dir()`.
pub fn default_cache_dir() -> PathBuf {
    if let Some(lock) = GLOBAL_CACHE_DIR.get() {
        if let Ok(guard) = lock.read() {
            if let Some(dir) = guard.as_ref() {
                if !dir.as_os_str().is_empty() {
                    return dir.clone();
                }
            }
        }
    }
    std::env::temp_dir()
}

impl DeviceIdentity {
    pub(crate) fn sync_live_wan(&self) {
        if let Ok(mut g) = self.live_wan.write() {
            *g = self.wan_config.clone();
        }
    }

    pub(crate) fn live_wan_config(&self) -> WanConfig {
        self.live_wan
            .read()
            .map(|g| g.clone())
            .unwrap_or_else(|_| self.wan_config.clone())
    }

    pub fn effective_direct_domains(&self) -> Vec<String> {
        self.runtime_direct_domains
            .clone()
            .unwrap_or_else(|| network::endpoints().direct_domains.clone())
    }

    pub fn has_manual_relay_override(&self) -> bool {
        let Some(dir) = self.config_path.parent() else {
            return false;
        };
        if dir.as_os_str().is_empty() {
            return false;
        }
        NetworkOverride::load(dir)
            .map(|ov| {
                let default_relay = default_relay_url();
                ov.relay_url != default_relay || !ov.relay_auth_token.trim().is_empty()
            })
            .unwrap_or(false)
    }

    pub fn default_config_dir() -> PathBuf {
        if let Some(lock) = GLOBAL_CONFIG_DIR.get() {
            if let Ok(guard) = lock.read() {
                if let Some(dir) = guard.as_ref() {
                    if !dir.as_os_str().is_empty() {
                        return dir.clone();
                    }
                }
            }
        }
        if let Ok(custom) = std::env::var("OPENUU_CONFIG_DIR") {
            if !custom.trim().is_empty() {
                return PathBuf::from(custom);
            }
        }
        dirs::config_dir()
            .unwrap_or_else(|| PathBuf::from("."))
            .join("openuu")
    }

    /// Returns the hex/base32 `EndpointId` (Ed25519 public key) used by `iroh`.
    pub fn endpoint_id_str(&self) -> String {
        self.iroh_secret.public().to_string()
    }

    /// Formats the 9-digit device code as `123 456 789` for human display.
    pub fn formatted_device_code(&self) -> String {
        format_device_code(&self.device_code)
    }

    /// Sign an arbitrary message with this device's Ed25519 `iroh::SecretKey`, returning hex signature.
    pub fn sign_hex(&self, message: &[u8]) -> String {
        let sig = self.iroh_secret.sign(message);
        hex::encode(sig.to_bytes())
    }

    /// Load existing device identity from disk (transparently upgrading legacy configs) or generate a new one.
    pub fn load_or_create(config_dir: Option<&Path>, device_name: Option<String>) -> Result<Self> {
        let dir = config_dir
            .map(PathBuf::from)
            .unwrap_or_else(Self::default_config_dir);
        fs::create_dir_all(&dir)?;
        let config_path = dir.join("identity.json");
        let network_override = NetworkOverride::load(&dir).unwrap_or_else(|error| {
            tracing::warn!(%error, "Falling back to default Tally network settings");
            NetworkOverride::default()
        });

        if config_path.try_exists()? {
            let (raw, mut cfg) = read_identity_config(&config_path)?;
            let cert_der = pem_to_der(&cfg.cert_pem)?;
            let key_der = pem_to_der(&cfg.key_pem)?;
            let cert_fingerprint = sha256_hex(&cert_der);

            let mut needs_save = false;
            let iroh_secret = match decode_secret_hex(&cfg.iroh_secret_hex) {
                Some(sk) => sk,
                // Only the legacy schema without a secret needs a new endpoint.
                None if cfg.iroh_secret_hex.is_empty() => {
                    let sk = generate_iroh_secret();
                    cfg.iroh_secret_hex = hex::encode(sk.to_bytes());
                    needs_save = true;
                    sk
                }
                None => return Err(OpenUUError::Crypto("invalid identity endpoint key".into())),
            };
            let normalized_code = normalize_device_code(&cfg.device_code);
            let device_code = if normalized_code.len() == 9 {
                normalized_code
            } else {
                let derived = derive_device_code(iroh_secret.public().as_bytes());
                cfg.device_code = derived.clone();
                needs_save = true;
                derived
            };

            let managed_wan = WanConfig::managed(cfg.wan_config.direct_only_no_relay);
            if cfg.wan_config != managed_wan {
                cfg.wan_config = managed_wan;
                needs_save = true;
            }
            if let Some(candidate) = device_name.as_deref().map(str::trim) {
                if !is_legacy_placeholder_device_name(candidate)
                    && is_legacy_placeholder_device_name(&cfg.device_name)
                {
                    cfg.device_name = candidate.to_string();
                    needs_save = true;
                }
            }

            if needs_save && fs::read(&config_path)? == raw {
                write_identity_config(&config_path, &cfg)?;
            } else if !config_path.with_extension("recovery.json").exists() {
                if let Err(error) = save_recovery_copy(&config_path, &cfg) {
                    tracing::warn!(%error, "Could not initialize identity recovery copy");
                }
            }

            let effective_wan = network_override.apply(cfg.wan_config.direct_only_no_relay);
            return Ok(Self {
                device_id: cfg.device_id,
                device_name: cfg.device_name,
                cert_der,
                key_der,
                cert_fingerprint,
                iroh_secret,
                device_code,
                live_wan: Arc::new(RwLock::new(effective_wan.clone())),
                wan_config: effective_wan,
                config_path,
                trusted_peers: cfg.trusted_peers,
                cloud_url: String::new(),
                cloud_bearer_token: String::new(),
                runtime_direct_domains: None,
            });
        }

        let device_id = Uuid::new_v4().to_string();
        let name = device_name.unwrap_or_else(default_hostname);
        let (cert_pem, key_pem, cert_der, key_der) = generate_self_signed(&device_id)?;
        let cert_fingerprint = sha256_hex(&cert_der);
        let iroh_secret = generate_iroh_secret();
        let device_code = derive_device_code(iroh_secret.public().as_bytes());
        let wan_config = WanConfig::default();

        let cfg = DeviceConfig {
            device_id: device_id.clone(),
            device_name: name.clone(),
            cert_pem,
            key_pem,
            iroh_secret_hex: hex::encode(iroh_secret.to_bytes()),
            device_code: device_code.clone(),
            wan_config: wan_config.clone(),
            trusted_peers: HashMap::new(),
        };
        write_identity_config(&config_path, &cfg)?;

        let effective_wan = network_override.apply(wan_config.direct_only_no_relay);
        Ok(Self {
            device_id,
            device_name: name,
            cert_der,
            key_der,
            cert_fingerprint,
            iroh_secret,
            device_code,
            live_wan: Arc::new(RwLock::new(effective_wan.clone())),
            wan_config: effective_wan,
            config_path,
            trusted_peers: HashMap::new(),
            cloud_url: String::new(),
            cloud_bearer_token: String::new(),
            runtime_direct_domains: None,
        })
    }

    /// Create an ephemeral in-memory identity (useful for tests).
    pub fn ephemeral(device_name: &str) -> Result<Self> {
        let device_id = Uuid::new_v4().to_string();
        let (_cert_pem, _key_pem, cert_der, key_der) = generate_self_signed(&device_id)?;
        let cert_fingerprint = sha256_hex(&cert_der);
        let iroh_secret = generate_iroh_secret();
        let device_code = derive_device_code(iroh_secret.public().as_bytes());
        let wan_config = WanConfig::default();
        Ok(Self {
            device_id,
            device_name: device_name.to_string(),
            cert_der,
            key_der,
            cert_fingerprint,
            iroh_secret,
            device_code,
            live_wan: Arc::new(RwLock::new(wan_config.clone())),
            wan_config,
            config_path: PathBuf::new(),
            trusted_peers: HashMap::new(),
            cloud_url: String::new(),
            cloud_bearer_token: String::new(),
            runtime_direct_domains: None,
        })
    }

    pub fn rustls_cert_and_key(&self) -> (Vec<CertificateDer<'static>>, PrivateKeyDer<'static>) {
        let cert = CertificateDer::from(self.cert_der.clone());
        let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(self.key_der.clone()));
        (vec![cert], key)
    }

    pub fn is_trusted_authenticated(&self, device_id: &str, verified_peer_key: &str) -> bool {
        !verified_peer_key.is_empty()
            && self.trusted_peers.get(device_id)
                .is_some_and(|peer| peer.inbound_endpoint_id == verified_peer_key)
    }

    pub fn find_trusted_by_code_or_id(&self, query: &str) -> Option<&TrustedPeer> {
        let norm_code = normalize_device_code(query);
        self.trusted_peers.values().find(|tp| {
            tp.device_id == query
                || (!tp.endpoint_id.is_empty() && tp.endpoint_id == query)
                || (norm_code.len() == 9 && tp.device_code == norm_code)
        })
    }

    pub fn trust_peer(&mut self, mut peer: TrustedPeer) -> Result<()> {
        if peer.last_connected_ms == 0 {
            peer.last_connected_ms = now_epoch_ms();
        }
        if let Some(existing) = self.trusted_peers.get(&peer.device_id) {
            if peer.inbound_endpoint_id.is_empty() {
                peer.inbound_endpoint_id = existing.inbound_endpoint_id.clone();
            }
            if peer.cert_fingerprint.is_empty() {
                peer.cert_fingerprint = existing.cert_fingerprint.clone();
            }
            if peer.endpoint_id.is_empty() {
                peer.endpoint_id = existing.endpoint_id.clone();
            }
            if peer.device_code.is_empty() {
                peer.device_code = existing.device_code.clone();
            }
            if peer.last_relay_url.is_empty() {
                peer.last_relay_url = existing.last_relay_url.clone();
            }
            if peer.last_ticket.is_empty() {
                peer.last_ticket = existing.last_ticket.clone();
            }
            if peer.last_tailscale_ip.is_empty() {
                peer.last_tailscale_ip = existing.last_tailscale_ip.clone();
            }
            if peer.last_lan_ip.is_empty() {
                peer.last_lan_ip = existing.last_lan_ip.clone();
            }
        }
        self.trusted_peers.insert(peer.device_id.clone(), peer);
        self.persist_to_disk()
    }

    pub fn remove_trusted_peer(&mut self, device_id: &str) -> Result<bool> {
        let removed_mem = self.trusted_peers.remove(device_id).is_some();
        let mut removed_disk = false;
        if !self.config_path.as_os_str().is_empty() && self.config_path.exists() {
            let raw = fs::read_to_string(&self.config_path)?;
            let mut cfg: DeviceConfig = serde_json::from_str(&raw)
                .map_err(|e| OpenUUError::Crypto(e.to_string()))?;
            removed_disk = cfg.trusted_peers.remove(device_id).is_some();
            for (k, v) in &self.trusted_peers {
                cfg.trusted_peers.insert(k.clone(), v.clone());
            }
            self.trusted_peers = cfg.trusted_peers.clone();
            write_identity_config(&self.config_path, &cfg)?;
        }
        Ok(removed_mem || removed_disk)
    }

    pub fn set_device_code(&mut self, new_code: String) -> Result<()> {
        let norm = normalize_device_code(&new_code);
        if norm.len() == 9 && norm != self.device_code {
            self.device_code = norm;
            self.persist_to_disk()?;
        }
        Ok(())
    }

    pub fn set_wan_config(&mut self, wan_config: WanConfig) -> Result<()> {
        let previous = std::mem::replace(&mut self.wan_config, wan_config);
        if let Err(error) = self.persist_to_disk() {
            self.wan_config = previous;
            return Err(error);
        }
        self.sync_live_wan();
        Ok(())
    }

    fn persist_to_disk(&mut self) -> Result<()> {
        if !self.config_path.as_os_str().is_empty() && self.config_path.exists() {
            let raw = fs::read_to_string(&self.config_path)?;
            let mut cfg: DeviceConfig = serde_json::from_str(&raw)
                .map_err(|e| OpenUUError::Crypto(e.to_string()))?;
            cfg.iroh_secret_hex = hex::encode(self.iroh_secret.to_bytes());
            cfg.device_code = self.device_code.clone();
            cfg.wan_config = WanConfig::managed(self.wan_config.direct_only_no_relay);
            // Merge rather than overwrite `trusted_peers` so concurrent runtimes never wipe paired peers!
            for (k, v) in &self.trusted_peers {
                let should_replace = cfg
                    .trusted_peers
                    .get(k)
                    .map(|old| v.last_connected_ms >= old.last_connected_ms)
                    .unwrap_or(true);
                if should_replace {
                    cfg.trusted_peers.insert(k.clone(), v.clone());
                }
            }
            self.trusted_peers = cfg.trusted_peers.clone();
            write_identity_config(&self.config_path, &cfg)?;
        }
        Ok(())
    }
}

pub fn now_epoch_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

pub fn generate_pairing_pin() -> String {
    let mut rng = rand::thread_rng();
    format!("{:06}", rng.gen_range(0..1_000_000))
}

/// Generates an 8-character unambiguous alphanumeric password suitable for WAN remote access.
pub fn generate_strong_access_code() -> String {
    const CHARSET: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
    let mut rng = rand::thread_rng();
    (0..8)
        .map(|_| CHARSET[rng.gen_range(0..CHARSET.len())] as char)
        .collect()
}

/// Deterministically derives a 9-digit numeric device code (`100000000`..=`999999999`) from a 32-byte Ed25519 public key.
pub fn derive_device_code(pubkey_bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(b"openuu-device-code-v1:");
    hasher.update(pubkey_bytes);
    let digest = hasher.finalize();
    let num = u64::from_be_bytes([
        digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
    ]);
    let code = 100_000_000 + (num % 900_000_000);
    format!("{code:09}")
}

/// Strips spaces and dashes from a user-entered 9-digit device code (`"839 201 475"` -> `"839201475"`).
pub fn normalize_device_code(raw: &str) -> String {
    let trimmed = raw.trim();
    if !trimmed
        .chars()
        .all(|c| c.is_ascii_digit() || c == ' ' || c == '-')
    {
        return String::new();
    }
    trimmed.chars().filter(|c| c.is_ascii_digit()).collect()
}

pub fn format_device_code(code: &str) -> String {
    let digits = normalize_device_code(code);
    if digits.len() == 9 {
        format!("{} {} {}", &digits[0..3], &digits[3..6], &digits[6..9])
    } else {
        code.to_string()
    }
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    let mut hasher = Sha256::new();
    hasher.update(bytes);
    hex::encode(hasher.finalize())
}

fn generate_iroh_secret() -> SecretKey {
    let mut rng = rand::thread_rng();
    let mut seed = [0u8; 32];
    rng.fill(&mut seed);
    SecretKey::from_bytes(&seed)
}

fn decode_secret_hex(hex_str: &str) -> Option<SecretKey> {
    let bytes = hex::decode(hex_str.trim()).ok()?;
    let arr: [u8; 32] = bytes.try_into().ok()?;
    Some(SecretKey::from_bytes(&arr))
}

fn generate_self_signed(device_id: &str) -> Result<(String, String, Vec<u8>, Vec<u8>)> {
    let key_pair = KeyPair::generate_for(&rcgen::PKCS_ED25519)
        .map_err(|e| OpenUUError::Crypto(format!("keygen failed: {e}")))?;
    let mut params = CertificateParams::new(vec![
        "openuu.local".to_string(),
        format!("{device_id}.openuu.local"),
        "localhost".to_string(),
    ])
    .map_err(|e| OpenUUError::Crypto(format!("cert params failed: {e}")))?;
    params
        .distinguished_name
        .push(rcgen::DnType::CommonName, format!("OpenUU-{device_id}"));

    let cert = params
        .self_signed(&key_pair)
        .map_err(|e| OpenUUError::Crypto(format!("self-sign failed: {e}")))?;

    let cert_der = cert.der().to_vec();
    let key_der = key_pair.serialize_der();
    Ok((cert.pem(), key_pair.serialize_pem(), cert_der, key_der))
}

fn pem_to_der(pem: &str) -> Result<Vec<u8>> {
    let b64: String = pem
        .lines()
        .filter(|l| !l.starts_with("-----"))
        .map(str::trim)
        .collect::<Vec<_>>()
        .join("");
    BASE64_STD
        .decode(b64)
        .map_err(|e| OpenUUError::Crypto(format!("invalid PEM base64: {e}")))
}

fn is_legacy_placeholder_device_name(name: &str) -> bool {
    let trimmed = name.trim();
    trimmed.is_empty()
        || matches!(
            trimmed.to_ascii_lowercase().as_str(),
            "dingpin-mac" | "dingpin-pc" | "tally-mac" | "tally-pc" | "openuu-mac" | "openuu-pc"
        )
}

fn default_hostname() -> String {
    std::env::var("HOSTNAME")
        .or_else(|_| std::env::var("COMPUTERNAME"))
        .unwrap_or_else(|_| {
            if cfg!(target_os = "windows") {
                "Tally-PC".to_string()
            } else {
                "Tally-Mac".to_string()
            }
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn truncated_identity_recovers_the_device_but_never_trust() {
        let dir = tempfile::tempdir().unwrap();
        let identity = DeviceIdentity::load_or_create(Some(dir.path()), None).unwrap();
        let path = &identity.config_path;
        let broken = b"{\"device_id\":";
        fs::write(path, broken).unwrap();
        let restored = DeviceIdentity::load_or_create(Some(dir.path()), None).unwrap();
        assert_eq!(identity.device_id, restored.device_id);
        assert_eq!(identity.device_code, restored.device_code);
        assert_eq!(identity.endpoint_id_str(), restored.endpoint_id_str());
        assert_eq!(identity.cert_fingerprint, restored.cert_fingerprint);
        assert!(restored.trusted_peers.is_empty());
        assert_eq!(fs::read(path.with_extension("damaged.json")).unwrap(), broken);
    }

    #[test]
    fn unsupported_or_unrecoverable_identity_is_not_overwritten() {
        let dir = tempfile::tempdir().unwrap();
        let path = DeviceIdentity::load_or_create(Some(dir.path()), None)
            .unwrap()
            .config_path;
        let mut cfg: DeviceConfig = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        cfg.iroh_secret_hex = "damaged".into();
        let damaged = serde_json::to_vec(&cfg).unwrap();
        fs::write(&path, &damaged).unwrap();
        assert!(DeviceIdentity::load_or_create(Some(dir.path()), None).is_err());
        assert_eq!(fs::read(&path).unwrap(), damaged);
        fs::write(&path, b"{}").unwrap();
        assert!(DeviceIdentity::load_or_create(Some(dir.path()), None).is_err());
        assert_eq!(fs::read(&path).unwrap(), b"{}");
        fs::write(path.with_extension("recovery.json"), b"bad").unwrap();
        fs::write(&path, b"{").unwrap();
        assert!(DeviceIdentity::load_or_create(Some(dir.path()), None).is_err());
        assert_eq!(fs::read(&path).unwrap(), b"{");
    }

    #[test]
    fn stored_wan_config_migrates_without_resetting_identity_or_trust() {
        let tmp = std::env::temp_dir().join(format!("tally_id_test_{}", Uuid::new_v4()));
        let mut identity = DeviceIdentity::load_or_create(Some(&tmp), Some("Test-Mac".into())).unwrap();
        assert_eq!(identity.wan_config, WanConfig::default());
        let device_code = identity.device_code.clone();
        let endpoint_id = identity.endpoint_id_str();
        let config_path = identity.config_path.clone();
        let peer = TrustedPeer {
            device_id: "saved-phone".into(),
            device_name: "Phone".into(),
            inbound_endpoint_id: "saved-authenticated-key".into(),
            last_ticket: "saved-ticket".into(),
            last_connected_ms: now_epoch_ms(),
            cert_fingerprint: String::new(),
            endpoint_id: String::new(),
            device_code: String::new(),
            last_relay_url: String::new(),
            last_tailscale_ip: String::new(),
            last_lan_ip: String::new(),
        };
        identity.trust_peer(peer).unwrap();
        let recovery: DeviceConfig = serde_json::from_slice(
            &fs::read(config_path.with_extension("recovery.json")).unwrap(),
        ).unwrap();
        assert!(recovery.trusted_peers.is_empty());

        // Write the shape saved by older clients, then load it twice to exercise migration.
        let legacy = WanConfig {
            coord_url: "https://legacy-coord.example.test".into(),
            relay_url: "https://custom-relay.example.org".into(),
            relay_auth_token: "legacy".into(),
            enable_public_fallback: true,
            allow_insecure_tls: true,
            direct_only_no_relay: true,
            ..WanConfig::default()
        };
        let mut stored: DeviceConfig = serde_json::from_slice(&fs::read(&config_path).unwrap()).unwrap();
        stored.wan_config = legacy;
        write_identity_config(&config_path, &stored).unwrap();
        for _ in 0..2 {
            let upgraded = DeviceIdentity::load_or_create(Some(&tmp), None).unwrap();
            assert_eq!(upgraded.wan_config, WanConfig::managed(true));
            assert_eq!(upgraded.device_code, device_code);
            assert_eq!(upgraded.endpoint_id_str(), endpoint_id);
            assert_eq!(upgraded.trusted_peers["saved-phone"].inbound_endpoint_id, "saved-authenticated-key");
            assert_eq!(upgraded.trusted_peers["saved-phone"].last_ticket, "saved-ticket");
            let disk: DeviceConfig = serde_json::from_slice(&fs::read(&config_path).unwrap()).unwrap();
            assert_eq!(disk.wan_config, WanConfig::managed(true));
        }

        let _ = fs::remove_dir_all(&tmp);
    }

    #[test]
    fn hidden_network_override_persists_separately_and_can_be_reset() {
        let dir = tempfile::tempdir().unwrap();
        let first = DeviceIdentity::load_or_create(Some(dir.path()), Some("Test host".into())).unwrap();
        let settings = NetworkOverride {
            coord_url: " https://coord.example.org:9443/ ".into(),
            relay_url: "https://relay.example.org/".into(),
            relay_auth_token: "test-relay-token".into(),
        }
        .normalized()
        .unwrap();
        settings.save(dir.path()).unwrap();
        let mut after = DeviceIdentity::load_or_create(Some(dir.path()), None).unwrap();
        assert_eq!(after.wan_config.coord_url, "https://coord.example.org:9443");
        assert_eq!(after.wan_config.relay_url, "https://relay.example.org");
        assert_eq!(after.wan_config.relay_auth_token, "test-relay-token");

        let mut preferences = after.wan_config.clone();
        preferences.direct_only_no_relay = true;
        after.set_wan_config(preferences).unwrap();
        assert!(!fs::read_to_string(&after.config_path).unwrap().contains("test-relay-token"));
        NetworkOverride::default().save(dir.path()).unwrap();
        assert_eq!(fs::read_to_string(dir.path().join("network-override.json")).unwrap(), "{}");

        let restored = DeviceIdentity::load_or_create(Some(dir.path()), None).unwrap();
        assert_eq!(restored.wan_config, WanConfig::managed(true));
        assert_eq!(restored.endpoint_id_str(), first.endpoint_id_str());
        assert_eq!(restored.device_code, first.device_code);

        for invalid in ["http://example.org", "https://user@example.org", "https://example.org?token=test"] {
            let settings = NetworkOverride { relay_url: invalid.into(), ..NetworkOverride::default() };
            assert!(settings.normalized().is_none());
        }
    }

    #[test]
    fn runtime_relay_auth_hot_updates_memory_and_respects_self_hosted_override() {
        let dir = tempfile::tempdir().unwrap();
        let mut id = DeviceIdentity::load_or_create(Some(dir.path()), Some("Mac Host".into())).unwrap();

        // Incremental coord + direct_domains patch
        let coord_patch = RuntimeRelayAuth {
            coord_url: Some("https://coord.example.test/".into()),
            direct_domains: Some(vec!["*.Example.Test.".into(), "example.test".into()]),
            cloud_url: Some("https://cloud.example.test/".into()),
            cloud_bearer_token: Some("test-bearer-token".into()),
            ..RuntimeRelayAuth::default()
        }
        .normalized()
        .unwrap();
        assert!(coord_patch.apply_in_memory(&mut id));
        assert_eq!(id.wan_config.coord_url, "https://coord.example.test");
        assert_eq!(id.effective_direct_domains(), vec!["example.test".to_string()]);
        assert_eq!(id.cloud_url, "https://cloud.example.test");
        assert_eq!(id.cloud_bearer_token, "test-bearer-token");
        assert!(!dir.path().join("network-override.json").exists());

        // Incremental relay lease patch preserves coord_url and direct_domains
        let snapshot_before_udp_toggle = id.clone();
        let long_token = "t".repeat(768);
        let relay_patch = RuntimeRelayAuth {
            relay_url: Some("https://pro-relay.example.test/".into()),
            relay_auth_token: Some(long_token.clone()),
            relay_profile: Some("PRO".into()),
            udp_relay_enabled: Some(false),
            udp_relay_port: Some(0),
            ..RuntimeRelayAuth::default()
        }
        .normalized()
        .unwrap();
        assert_eq!(relay_patch.relay_profile.as_deref(), Some("pro"));
        assert!(relay_patch.apply_in_memory(&mut id));
        assert_eq!(id.wan_config.coord_url, "https://coord.example.test");
        assert_eq!(id.wan_config.relay_url, "https://pro-relay.example.test");
        assert_eq!(id.wan_config.relay_auth_token, long_token);
        assert!(!id.wan_config.udp_relay_enabled);
        assert_eq!(id.wan_config.udp_relay_port, 0);
        // Cloned snapshots observe live UDP ops switch updates immediately via live_wan_config()
        assert!(!snapshot_before_udp_toggle.live_wan_config().udp_relay_enabled);
        assert_eq!(snapshot_before_udp_toggle.live_wan_config().udp_relay_port, 0);
        assert_eq!(id.effective_direct_domains(), vec!["example.test".to_string()]);

        // clear_relay removes relay lease while preserving coord_url and direct_domains
        let clear_relay = RuntimeRelayAuth {
            clear_relay: true,
            ..RuntimeRelayAuth::default()
        }
        .normalized()
        .unwrap();
        assert!(clear_relay.apply_in_memory(&mut id));
        assert_eq!(id.wan_config.coord_url, "https://coord.example.test");
        assert_eq!(id.wan_config.relay_url, default_relay_url());
        assert_eq!(id.wan_config.relay_auth_token, network::endpoints().relay_auth_token);
        assert!(id.wan_config.udp_relay_enabled);
        assert_eq!(id.wan_config.udp_relay_port, 7842);
        assert!(snapshot_before_udp_toggle.live_wan_config().udp_relay_enabled);
        assert_eq!(id.effective_direct_domains(), vec!["example.test".to_string()]);

        // clear_all resets everything on logout
        let clear_all = RuntimeRelayAuth {
            clear_all: true,
            ..RuntimeRelayAuth::default()
        }
        .normalized()
        .unwrap();
        assert!(clear_all.apply_in_memory(&mut id));
        assert_eq!(id.wan_config, WanConfig::managed(false));
        assert!(id.cloud_bearer_token.is_empty());
        assert!(id.runtime_direct_domains.is_none());

        // Self-hosted manual override strictly takes precedence over cloud-issued relay auth
        let manual = NetworkOverride {
            coord_url: "https://selfhosted.example.org".into(),
            relay_url: "https://selfhosted-relay.example.org".into(),
            relay_auth_token: "my-private-secret".into(),
        }
        .normalized()
        .unwrap();
        manual.save(dir.path()).unwrap();
        let mut self_hosted = DeviceIdentity::load_or_create(Some(dir.path()), None).unwrap();
        assert!(self_hosted.has_manual_relay_override());
        assert!(!relay_patch.apply_in_memory(&mut self_hosted));
        assert_eq!(self_hosted.wan_config.relay_url, "https://selfhosted-relay.example.org");
        assert_eq!(self_hosted.wan_config.relay_auth_token, "my-private-secret");
    }

    #[test]
    fn legacy_placeholder_device_name_upgrades_on_load() {
        let dir = tempfile::tempdir().unwrap();
        let initial = DeviceIdentity::load_or_create(Some(dir.path()), Some("DingPin-Mac".into())).unwrap();
        assert_eq!(initial.device_name, "DingPin-Mac");

        let upgraded = DeviceIdentity::load_or_create(
            Some(dir.path()),
            Some("Alice's MacBook Air".into()),
        )
        .unwrap();
        assert_eq!(upgraded.device_name, "Alice's MacBook Air");
        assert_eq!(upgraded.device_id, initial.device_id);
        assert_eq!(upgraded.device_code, initial.device_code);
        assert_eq!(upgraded.endpoint_id_str(), initial.endpoint_id_str());

        // Persisted on disk and not overwritten by subsequent placeholder or different names
        let reloaded = DeviceIdentity::load_or_create(Some(dir.path()), Some("Tally-Mac".into())).unwrap();
        assert_eq!(reloaded.device_name, "Alice's MacBook Air");
        let preserved = DeviceIdentity::load_or_create(Some(dir.path()), Some("Other Name".into())).unwrap();
        assert_eq!(preserved.device_name, "Alice's MacBook Air");
    }
}
