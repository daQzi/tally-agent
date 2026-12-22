use std::path::PathBuf;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    for env_key in [
        "TALLY_COORD_URL",
        "TALLY_RELAY_URL",
        "TALLY_RELAY_AUTH_TOKEN",
        "TALLY_CLOUD_URL",
        "TALLY_CLOUD_ENTITLEMENT_PUBKEY",
        "TALLY_CUSTOM_CA_PEM",
        "TALLY_RELEASES_PAGE",
        "TALLY_RELEASES_LIST_API",
        "TALLY_LATEST_RELEASE_API",
    ] {
        println!("cargo:rerun-if-env-changed={env_key}");
    }

    println!("cargo:rerun-if-changed=../../../../shared/network/default_endpoints.json");
    let out_dir = PathBuf::from(std::env::var("OUT_DIR")?);
    let custom_ca_rs = out_dir.join("custom_ip_ca.rs");
    if let Ok(ca_path) = std::env::var("TALLY_CUSTOM_CA_PEM") {
        let trimmed = ca_path.trim();
        if !trimmed.is_empty() {
            println!("cargo:rerun-if-changed={trimmed}");
            let pem_bytes = std::fs::read(trimmed)?;
            std::fs::write(
                &custom_ca_rs,
                format!("const CUSTOM_IP_CA: Option<&[u8]> = Some(&{pem_bytes:?});\n"),
            )?;
        } else {
            std::fs::write(&custom_ca_rs, "const CUSTOM_IP_CA: Option<&[u8]> = None;\n")?;
        }
    } else {
        std::fs::write(&custom_ca_rs, "const CUSTOM_IP_CA: Option<&[u8]> = None;\n")?;
    }

    let protoc = protoc_bin_vendored::protoc_bin_path()?;
    std::env::set_var("PROTOC", protoc);

    println!("cargo:rerun-if-changed=../../proto/openuu.proto");
    prost_build::Config::new()
        .compile_protos(&["../../proto/openuu.proto"], &["../../proto"])?;
    Ok(())
}
