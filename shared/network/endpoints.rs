use std::sync::OnceLock;

use serde::Deserialize;

#[derive(Deserialize)]
pub struct Endpoints {
    pub coord_url: String,
    pub relay_url: String,
    pub relay_auth_token: String,
    #[serde(default)]
    pub cloud_url: String,
    #[serde(default)]
    pub cloud_entitlement_pubkey: String,
}

fn non_empty_env(raw: Option<&'static str>) -> Option<String> {
    raw.map(str::trim)
        .filter(|v| !v.is_empty())
        .map(ToOwned::to_owned)
}

pub fn endpoints() -> &'static Endpoints {
    static ENDPOINTS: OnceLock<Endpoints> = OnceLock::new();
    ENDPOINTS.get_or_init(|| {
        let mut cfg: Endpoints = serde_json::from_str(include_str!("default_endpoints.json"))
            .expect("invalid Tally network configuration");
        if let Some(v) = non_empty_env(option_env!("TALLY_COORD_URL")) {
            cfg.coord_url = v;
        }
        if let Some(v) = non_empty_env(option_env!("TALLY_RELAY_URL")) {
            cfg.relay_url = v;
        }
        if let Some(v) = non_empty_env(option_env!("TALLY_RELAY_AUTH_TOKEN")) {
            cfg.relay_auth_token = v;
        }
        if let Some(v) = non_empty_env(option_env!("TALLY_CLOUD_URL")) {
            cfg.cloud_url = v;
        }
        if let Some(v) = non_empty_env(option_env!("TALLY_CLOUD_ENTITLEMENT_PUBKEY")) {
            cfg.cloud_entitlement_pubkey = v;
        }
        cfg
    })
}
