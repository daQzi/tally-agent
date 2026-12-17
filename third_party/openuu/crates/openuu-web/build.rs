use std::path::PathBuf;

fn main() {
    let manifest_dir = PathBuf::from(std::env::var("CARGO_MANIFEST_DIR").unwrap());
    let proto_dir = manifest_dir.join("../../proto");
    let proto_file = proto_dir.join("openuu.proto");

    println!("cargo:rerun-if-env-changed=TALLY_WEB_GATEWAY");
    println!("cargo:rerun-if-changed={}", proto_file.display());

    let protoc_path = protoc_bin_vendored::protoc_bin_path()
        .expect("failed to locate vendored protoc binary");
    std::env::set_var("PROTOC", protoc_path);

    prost_build::Config::new()
        .compile_protos(&[proto_file], &[proto_dir])
        .expect("failed to compile proto/openuu.proto for openuu-web");
}
