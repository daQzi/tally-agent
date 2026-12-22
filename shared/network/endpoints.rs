use std::sync::OnceLock;

use serde::Deserialize;

#[derive(Debug, Clone, Deserialize)]
pub struct ReleaseEndpoints {
    #[serde(default)]
    pub page_url: String,
    #[serde(default)]
    pub list_api_url: String,
    #[serde(default)]
    pub latest_api_url: String,
    #[serde(default)]
    pub sparkle_feed_url: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct Endpoints {
    #[serde(default)]
    pub cloud_url: String,
    #[serde(default)]
    pub cloud_entitlement_pubkey: String,
    #[serde(default)]
    pub coord_url: String,
    #[serde(default)]
    pub relay_url: String,
    #[serde(default)]
    pub relay_auth_token: String,
    #[serde(default)]
    pub pinned_ca_origins: Vec<String>,
    #[serde(default)]
    pub direct_domains: Vec<String>,
    pub releases: ReleaseEndpoints,
}

pub fn endpoints() -> &'static Endpoints {
    static ENDPOINTS: OnceLock<Endpoints> = OnceLock::new();
    ENDPOINTS.get_or_init(|| {
        serde_json::from_str(include_str!(concat!(env!("OUT_DIR"), "/resolved_endpoints.json")))
            .expect("invalid resolved Tally network configuration")
    })
}
