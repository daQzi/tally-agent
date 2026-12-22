use std::path::{Path, PathBuf};

use serde_json::{json, Value};

fn normalize_https_origin(raw: &str) -> Result<String, Box<dyn std::error::Error>> {
    let value = raw.trim();
    if value.is_empty() {
        return Ok(String::new());
    }
    let Some(rest) = value.strip_prefix("https://") else {
        return Err(format!("Expected bare HTTPS origin, got: {raw:?}").into());
    };
    if rest.is_empty()
        || rest.contains('@')
        || rest.contains('?')
        || rest.contains('#')
        || rest.chars().any(|c| c.is_whitespace() || c == ',' || c == ';')
    {
        return Err(format!("Expected bare HTTPS origin, got: {raw:?}").into());
    }
    let authority = rest.trim_end_matches('/');
    if authority.is_empty() || authority.contains('/') {
        return Err(format!("Expected bare HTTPS origin without path, got: {raw:?}").into());
    }
    let (host, port) = if let Some(after_bracket) = authority.strip_prefix('[') {
        let Some((ipv6, tail)) = after_bracket.split_once(']') else {
            return Err(format!("Invalid IPv6 host in origin: {raw:?}").into());
        };
        if ipv6.is_empty() {
            return Err(format!("Empty IPv6 host in origin: {raw:?}").into());
        }
        if tail.is_empty() {
            (format!("[{ipv6}]"), None)
        } else if let Some(port_s) = tail.strip_prefix(':') {
            let p: u16 = port_s.parse()?;
            if p == 0 {
                return Err(format!("Invalid port 0 in origin: {raw:?}").into());
            }
            (format!("[{ipv6}]"), Some(p))
        } else {
            return Err(format!("Invalid authority suffix in origin: {raw:?}").into());
        }
    } else if let Some((h, port_s)) = authority.rsplit_once(':') {
        if h.is_empty() || h.contains(':') {
            return Err(format!("Invalid host in origin: {raw:?}").into());
        }
        let p: u16 = port_s.parse()?;
        if p == 0 {
            return Err(format!("Invalid port 0 in origin: {raw:?}").into());
        }
        (h.to_ascii_lowercase(), Some(p))
    } else {
        (authority.to_ascii_lowercase(), None)
    };
    match port {
        None | Some(443) => Ok(format!("https://{host}")),
        Some(p) => Ok(format!("https://{host}:{p}")),
    }
}

fn normalize_https_url(raw: &str) -> Result<String, Box<dyn std::error::Error>> {
    let value = raw.trim();
    if value.is_empty() {
        return Ok(String::new());
    }
    if !value.starts_with("https://") || value.len() <= "https://".len() {
        return Err(format!("Expected HTTPS URL, got: {raw:?}").into());
    }
    Ok(value.to_string())
}

fn split_csv(raw: &str) -> Vec<String> {
    raw.split(|c: char| c == ',' || c == ';' || c.is_whitespace())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned)
        .collect()
}

fn sanitize_domain(raw: &str) -> String {
    let mut item = raw.trim().to_ascii_lowercase();
    while item.ends_with('.') {
        item.pop();
    }
    while let Some(stripped) = item.strip_prefix("*.") {
        item = stripped.to_string();
    }
    item
}

fn value_str(map: &serde_json::Map<String, Value>, key: &str) -> String {
    map.get(key)
        .and_then(Value::as_str)
        .map(|s| s.trim().to_string())
        .unwrap_or_default()
}

fn value_str_vec(map: &serde_json::Map<String, Value>, key: &str) -> Vec<String> {
    map.get(key)
        .and_then(Value::as_array)
        .map(|arr| {
            arr.iter()
                .filter_map(Value::as_str)
                .map(|s| s.trim().to_string())
                .filter(|s| !s.is_empty())
                .collect()
        })
        .unwrap_or_default()
}

fn resolve_ca_path(raw: &str, repo_root: &Path) -> Option<PathBuf> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let p = PathBuf::from(trimmed);
    if p.is_absolute() {
        Some(p)
    } else {
        Some(repo_root.join(p))
    }
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    for env_key in [
        "TALLY_IGNORE_LOCAL_ENDPOINTS",
        "TALLY_CLOUD_URL",
        "TALLY_CLOUD_ENTITLEMENT_PUBKEY",
        "TALLY_COORD_URL",
        "TALLY_RELAY_URL",
        "TALLY_RELAY_AUTH_TOKEN",
        "TALLY_PINNED_CA_ORIGINS",
        "TALLY_DIRECT_DOMAINS",
        "TALLY_CUSTOM_CA_PEM",
        "TALLY_RELEASES_PAGE",
        "TALLY_RELEASES_LIST_API",
        "TALLY_LATEST_RELEASE_API",
        "TALLY_SU_FEED_URL",
    ] {
        println!("cargo:rerun-if-env-changed={env_key}");
    }

    let manifest_dir = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR")?);
    let repo_root = manifest_dir
        .ancestors()
        .nth(4)
        .ok_or("Could not resolve tally repository root")?
        .to_path_buf();
    let default_path = repo_root.join("shared/network/default_endpoints.json");
    let local_path = repo_root.join("shared/network/default_endpoints.local.json");

    println!("cargo:rerun-if-changed={}", default_path.display());
    println!("cargo:rerun-if-changed={}", local_path.display());

    let base_val: Value = serde_json::from_str(&std::fs::read_to_string(&default_path)?)?;
    let base_map = base_val
        .as_object()
        .ok_or("default_endpoints.json must be a JSON object")?;

    let mut cloud_url = value_str(base_map, "cloud_url");
    let mut cloud_entitlement_pubkey = value_str(base_map, "cloud_entitlement_pubkey");
    let mut coord_url = value_str(base_map, "coord_url");
    let mut relay_url = value_str(base_map, "relay_url");
    let mut relay_auth_token = value_str(base_map, "relay_auth_token");
    let mut pinned_ca_origins = value_str_vec(base_map, "pinned_ca_origins");
    let mut direct_domains = value_str_vec(base_map, "direct_domains");
    let mut custom_ca_pem_path = value_str(base_map, "custom_ca_pem_path");

    let base_rel = base_map.get("releases").and_then(Value::as_object);
    let mut page_url = base_rel.map(|m| value_str(m, "page_url")).unwrap_or_default();
    let mut list_api_url = base_rel.map(|m| value_str(m, "list_api_url")).unwrap_or_default();
    let mut latest_api_url = base_rel.map(|m| value_str(m, "latest_api_url")).unwrap_or_default();
    let mut sparkle_feed_url = base_rel.map(|m| value_str(m, "sparkle_feed_url")).unwrap_or_default();

    let ignore_local = std::env::var("TALLY_IGNORE_LOCAL_ENDPOINTS")
        .map(|v| v.trim() == "1")
        .unwrap_or(false);
    if !ignore_local && local_path.is_file() {
        let local_val: Value = serde_json::from_str(&std::fs::read_to_string(&local_path)?)?;
        let local_map = local_val
            .as_object()
            .ok_or("default_endpoints.local.json must be a JSON object")?;
        for (key, target) in [
            ("cloud_url", &mut cloud_url),
            ("cloud_entitlement_pubkey", &mut cloud_entitlement_pubkey),
            ("coord_url", &mut coord_url),
            ("relay_url", &mut relay_url),
            ("relay_auth_token", &mut relay_auth_token),
            ("custom_ca_pem_path", &mut custom_ca_pem_path),
        ] {
            if let Some(v) = local_map.get(key).and_then(Value::as_str) {
                *target = v.trim().to_string();
            }
        }
        if local_map.get("pinned_ca_origins").and_then(Value::as_array).is_some() {
            pinned_ca_origins = value_str_vec(local_map, "pinned_ca_origins");
        }
        if local_map.get("direct_domains").and_then(Value::as_array).is_some() {
            direct_domains = value_str_vec(local_map, "direct_domains");
        }
        if let Some(rel_map) = local_map.get("releases").and_then(Value::as_object) {
            for (key, target) in [
                ("page_url", &mut page_url),
                ("list_api_url", &mut list_api_url),
                ("latest_api_url", &mut latest_api_url),
                ("sparkle_feed_url", &mut sparkle_feed_url),
            ] {
                if let Some(v) = rel_map.get(key).and_then(Value::as_str) {
                    *target = v.trim().to_string();
                }
            }
        }
    }

    for (env_key, target) in [
        ("TALLY_CLOUD_URL", &mut cloud_url),
        ("TALLY_CLOUD_ENTITLEMENT_PUBKEY", &mut cloud_entitlement_pubkey),
        ("TALLY_COORD_URL", &mut coord_url),
        ("TALLY_RELAY_URL", &mut relay_url),
        ("TALLY_RELAY_AUTH_TOKEN", &mut relay_auth_token),
        ("TALLY_CUSTOM_CA_PEM", &mut custom_ca_pem_path),
        ("TALLY_RELEASES_PAGE", &mut page_url),
        ("TALLY_RELEASES_LIST_API", &mut list_api_url),
        ("TALLY_LATEST_RELEASE_API", &mut latest_api_url),
        ("TALLY_SU_FEED_URL", &mut sparkle_feed_url),
    ] {
        if let Ok(v) = std::env::var(env_key) {
            let trimmed = v.trim();
            if !trimmed.is_empty() {
                *target = trimmed.to_string();
            }
        }
    }
    if let Ok(v) = std::env::var("TALLY_PINNED_CA_ORIGINS") {
        if !v.trim().is_empty() {
            pinned_ca_origins = split_csv(&v);
        }
    }
    if let Ok(v) = std::env::var("TALLY_DIRECT_DOMAINS") {
        if !v.trim().is_empty() {
            direct_domains = split_csv(&v);
        }
    }

    let cloud_url = normalize_https_origin(&cloud_url)?;
    let coord_url = normalize_https_origin(&coord_url)?;
    let relay_urls: Vec<String> = if relay_url.is_empty() {
        Vec::new()
    } else {
        split_csv(&relay_url)
            .into_iter()
            .map(|item| normalize_https_origin(&item))
            .collect::<Result<Vec<_>, _>>()?
    };
    let relay_url = relay_urls.join(",");

    let mut normalized_pinned: Vec<String> = Vec::new();
    for item in pinned_ca_origins {
        let norm = normalize_https_origin(&item)?;
        if !norm.is_empty() && !normalized_pinned.contains(&norm) {
            normalized_pinned.push(norm);
        }
    }

    let mut normalized_domains: Vec<String> = Vec::new();
    for item in direct_domains {
        let d = sanitize_domain(&item);
        if !d.is_empty() && !normalized_domains.contains(&d) {
            normalized_domains.push(d);
        }
    }

    let page_url = normalize_https_url(&page_url)?;
    let list_api_url = normalize_https_url(&list_api_url)?;
    let latest_api_url = normalize_https_url(&latest_api_url)?;
    let sparkle_feed_url = normalize_https_url(&sparkle_feed_url)?;

    let out_dir = PathBuf::from(std::env::var("OUT_DIR")?);
    let custom_ca_rs = out_dir.join("custom_ip_ca.rs");
    let ca_path = resolve_ca_path(&custom_ca_pem_path, &repo_root);
    if let Some(ref path) = ca_path {
        println!("cargo:rerun-if-changed={}", path.display());
        let pem_bytes = std::fs::read(path)
            .map_err(|e| format!("Failed to read custom CA PEM at {}: {e}", path.display()))?;
        let pem_text = String::from_utf8_lossy(&pem_bytes);
        if !pem_text.contains("-----BEGIN CERTIFICATE-----") {
            return Err(format!("Custom CA file {} does not contain a PEM certificate", path.display()).into());
        }
        std::fs::write(
            &custom_ca_rs,
            format!("const CUSTOM_IP_CA: Option<&[u8]> = Some(&{pem_bytes:?});\n"),
        )?;
        if normalized_pinned.is_empty() {
            for candidate in std::iter::once(&cloud_url)
                .chain(std::iter::once(&coord_url))
                .chain(relay_urls.iter())
            {
                if !candidate.is_empty() && !normalized_pinned.contains(candidate) {
                    normalized_pinned.push(candidate.clone());
                }
            }
        }
    } else {
        std::fs::write(&custom_ca_rs, "const CUSTOM_IP_CA: Option<&[u8]> = None;\n")?;
    }

    let resolved = json!({
        "cloud_url": cloud_url,
        "cloud_entitlement_pubkey": cloud_entitlement_pubkey,
        "coord_url": coord_url,
        "relay_url": relay_url,
        "relay_auth_token": relay_auth_token,
        "pinned_ca_origins": normalized_pinned,
        "direct_domains": normalized_domains,
        "releases": {
            "page_url": page_url,
            "list_api_url": list_api_url,
            "latest_api_url": latest_api_url,
            "sparkle_feed_url": sparkle_feed_url,
        }
    });
    std::fs::write(
        out_dir.join("resolved_endpoints.json"),
        serde_json::to_string_pretty(&resolved)?,
    )?;

    let protoc = protoc_bin_vendored::protoc_bin_path()?;
    std::env::set_var("PROTOC", protoc);

    println!("cargo:rerun-if-changed=../../proto/openuu.proto");
    prost_build::Config::new()
        .compile_protos(&["../../proto/openuu.proto"], &["../../proto"])?;
    Ok(())
}
