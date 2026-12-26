pub mod discovery;
pub mod error;
pub mod ffi;
pub mod fs_service;
mod app_update;
pub mod holepunch;
pub mod identity;
#[cfg(feature = "adb")]
pub mod local_adb;
pub mod protocol;
pub mod pty_service;
pub mod transport;
pub mod udp_relay;
pub mod updater;
mod video_pacing;
pub mod wan;
#[cfg(feature = "webrtc")]
pub mod webrtc_p2p;
#[cfg(not(feature = "webrtc"))]
pub mod webrtc_p2p {
    use bytes::Bytes;
    use tokio::sync::mpsc;
    use crate::error::{OpenUUError, Result};
    use crate::protocol::pb;
    use crate::wan::LinkTelemetry;

    pub const DC_KIND_VIDEO: u8 = 0x01;
    pub const DC_KIND_AUDIO: u8 = 0x02;

    #[derive(Clone)]
    pub struct WebRtcBridgeHandle;

    impl WebRtcBridgeHandle {
        pub fn is_alive(&self) -> bool { false }
        pub fn is_media_ready(&self) -> bool { false }
        pub fn is_control_ready(&self) -> bool { false }
        pub fn add_remote_ice_candidate(&self, _candidate_sdp: String) {}
        pub fn try_send_control_payload(&self, _protobuf_bytes: Bytes) -> bool { false }
        pub fn try_send_media(&self, _kind: u8, _encoded_frame: Bytes) -> bool { false }
        pub fn link_telemetry(&self) -> Option<LinkTelemetry> { None }
        pub fn shutdown(&self) {}
    }

    pub async fn accept_browser_webrtc_offer(
        _offer_sdp: &str,
        _iroh_ctrl_in_tx: mpsc::Sender<Bytes>,
        _host_ctrl_out_tx: mpsc::Sender<pb::ControlEnvelope>,
        _enable_stun: bool,
    ) -> Result<(WebRtcBridgeHandle, String)> {
        Err(OpenUUError::Protocol("webrtc disabled in native build".into()))
    }
}

pub use identity::{default_cache_dir, set_global_app_dirs};
