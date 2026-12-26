#![cfg(all(unix, not(target_os = "ios"), not(target_os = "android")))]

use std::ffi::{CStr, CString};
use std::os::raw::{c_char, c_void};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use base64::Engine;
use openuu_core::ffi::{
    openuu_connect_client, openuu_disconnect, openuu_runtime_create_with_dir,
    openuu_runtime_destroy, openuu_send_fs_request_json, openuu_send_term_command_json,
    openuu_set_remote_tools_policy, openuu_start_host, openuu_stop_host,
};

struct Collector {
    events: Mutex<Vec<serde_json::Value>>,
    statuses: Mutex<Vec<String>>,
}

impl Collector {
    fn new() -> Arc<Self> {
        Arc::new(Self {
            events: Mutex::new(Vec::new()),
            statuses: Mutex::new(Vec::new()),
        })
    }

    fn wait_event<F>(&self, timeout: Duration, pred: F) -> Option<serde_json::Value>
    where
        F: Fn(&serde_json::Value) -> bool,
    {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            if let Some(found) = self.events.lock().unwrap().iter().find(|e| pred(e)).cloned() {
                return Some(found);
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        None
    }

    fn wait_status(&self, needle: &str, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        while Instant::now() < deadline {
            if self
                .statuses
                .lock()
                .unwrap()
                .iter()
                .any(|s| s.contains(needle))
            {
                return true;
            }
            std::thread::sleep(Duration::from_millis(20));
        }
        false
    }
}

extern "C" fn on_control(ctx: *mut c_void, json_ptr: *const c_char) {
    if ctx.is_null() || json_ptr.is_null() {
        return;
    }
    let col = unsafe { &*(ctx as *const Collector) };
    if let Ok(s) = unsafe { CStr::from_ptr(json_ptr) }.to_str() {
        if let Ok(v) = serde_json::from_str::<serde_json::Value>(s) {
            col.events.lock().unwrap().push(v);
        }
    }
}

extern "C" fn on_status(ctx: *mut c_void, msg_ptr: *const c_char) {
    if ctx.is_null() || msg_ptr.is_null() {
        return;
    }
    let col = unsafe { &*(ctx as *const Collector) };
    if let Ok(s) = unsafe { CStr::from_ptr(msg_ptr) }.to_str() {
        col.statuses.lock().unwrap().push(s.to_string());
    }
}

#[test]
fn remote_files_and_terminal_e2e_over_quic_loopback() {
    let host_dir = tempfile::tempdir().unwrap();
    let client_dir = tempfile::tempdir().unwrap();
    let sandbox_dir = tempfile::tempdir().unwrap();

    let host_col = Collector::new();
    let client_col = Collector::new();

    let host_name = CString::new("TallyHostE2E").unwrap();
    let host_cfg = CString::new(host_dir.path().to_string_lossy().as_ref()).unwrap();
    let client_name = CString::new("TallyClientE2E").unwrap();
    let client_cfg = CString::new(client_dir.path().to_string_lossy().as_ref()).unwrap();
    let root_c = CString::new(sandbox_dir.path().to_string_lossy().as_ref()).unwrap();

    unsafe {
        let host_rt = openuu_runtime_create_with_dir(host_name.as_ptr(), host_cfg.as_ptr());
        let client_rt = openuu_runtime_create_with_dir(client_name.as_ptr(), client_cfg.as_ptr());
        assert!(!host_rt.is_null());
        assert!(!client_rt.is_null());

        // Start host with both remote tools disabled initially.
        assert_eq!(openuu_set_remote_tools_policy(host_rt, false, false, root_c.as_ptr()), 0);
        let mut pin_buf = [0 as c_char; 16];
        let bound_port = openuu_start_host(
            host_rt,
            0,
            pin_buf.as_mut_ptr(),
            pin_buf.len(),
            Some(on_control),
            None,
            Some(on_status),
            Arc::as_ptr(&host_col) as *mut c_void,
        );
        assert!(bound_port > 0, "failed to start loopback host");
        let pin = CStr::from_ptr(pin_buf.as_ptr()).to_str().unwrap().to_string();
        assert!(!pin.is_empty());

        let host_ip = CString::new("127.0.0.1").unwrap();
        let pin_c = CString::new(pin).unwrap();
        let c_rc = openuu_connect_client(
            client_rt,
            host_ip.as_ptr(),
            bound_port,
            pin_c.as_ptr(),
            Some(on_control),
            None,
            Some(on_status),
            Arc::as_ptr(&client_col) as *mut c_void,
        );
        assert_eq!(c_rc, 0);
        assert!(client_col.wait_status("connected", Duration::from_secs(6)));

        // 1. Policy denial when both tools disabled
        let deny_fs = CString::new(r#"{"request_id":"deny1","op":"list_dir","path":""}"#).unwrap();
        assert_eq!(openuu_send_fs_request_json(client_rt, deny_fs.as_ptr()), 0);
        let ev = client_col
            .wait_event(Duration::from_secs(4), |e| {
                e["type"] == "fs_response" && e["request_id"] == "deny1"
            })
            .expect("expected fs denial");
        assert_eq!(ev["ok"], false);
        assert_eq!(ev["error"], "remote_files_disabled");

        let deny_term = CString::new(r#"{"cmd":"open","session_id":"t_deny","cols":80,"rows":24,"shell":"/bin/sh"}"#).unwrap();
        assert_eq!(openuu_send_term_command_json(client_rt, deny_term.as_ptr()), 0);
        let ev_t = client_col
            .wait_event(Duration::from_secs(4), |e| {
                e["type"] == "term_opened" && e["session_id"] == "t_deny"
            })
            .expect("expected term denial");
        assert_eq!(ev_t["ok"], false);
        assert_eq!(ev_t["error"], "remote_terminal_disabled");

        // 2. Enable both tools inside sandbox root
        assert_eq!(openuu_set_remote_tools_policy(host_rt, true, true, root_c.as_ptr()), 0);

        // FS write -> read -> list -> root delete denied
        let write_path = sandbox_dir.path().join("demo.txt");
        let b64 = base64::engine::general_purpose::STANDARD.encode(b"TallyRemoteFS");
        let write_req = serde_json::json!({
            "request_id": "w1",
            "op": "write_chunk",
            "path": write_path.to_string_lossy(),
            "offset": 0,
            "data_b64": b64,
            "truncate": true
        })
        .to_string();
        let write_c = CString::new(write_req).unwrap();
        assert_eq!(openuu_send_fs_request_json(client_rt, write_c.as_ptr()), 0);
        let ev_w = client_col
            .wait_event(Duration::from_secs(4), |e| {
                e["type"] == "fs_response" && e["request_id"] == "w1"
            })
            .expect("expected write response");
        assert_eq!(ev_w["ok"], true);

        let read_req = serde_json::json!({
            "request_id": "r1",
            "op": "read_chunk",
            "path": write_path.to_string_lossy(),
            "offset": 0,
            "length": 64
        })
        .to_string();
        let read_c = CString::new(read_req).unwrap();
        assert_eq!(openuu_send_fs_request_json(client_rt, read_c.as_ptr()), 0);
        let ev_r = client_col
            .wait_event(Duration::from_secs(4), |e| {
                e["type"] == "fs_response" && e["request_id"] == "r1"
            })
            .expect("expected read response");
        assert_eq!(ev_r["ok"], true);
        let decoded = base64::engine::general_purpose::STANDARD
            .decode(ev_r["data_b64"].as_str().unwrap())
            .unwrap();
        assert_eq!(decoded, b"TallyRemoteFS");

        let root_del = serde_json::json!({
            "request_id": "del_root",
            "op": "delete",
            "path": sandbox_dir.path().to_string_lossy()
        })
        .to_string();
        let root_del_c = CString::new(root_del).unwrap();
        assert_eq!(openuu_send_fs_request_json(client_rt, root_del_c.as_ptr()), 0);
        let ev_del = client_col
            .wait_event(Duration::from_secs(4), |e| {
                e["type"] == "fs_response" && e["request_id"] == "del_root"
            })
            .expect("expected delete root denial");
        assert_eq!(ev_del["ok"], false);
        assert_eq!(ev_del["error"], "protected_path");

        // 3. Remote Terminal open -> echo -> resize -> credit -> revoke kills PTY
        let open_term = serde_json::json!({
            "cmd": "open",
            "session_id": "term_live",
            "cwd": sandbox_dir.path().to_string_lossy(),
            "cols": 80,
            "rows": 24,
            "shell": "/bin/sh"
        })
        .to_string();
        let open_c = CString::new(open_term).unwrap();
        assert_eq!(openuu_send_term_command_json(client_rt, open_c.as_ptr()), 0);
        let ev_open = client_col
            .wait_event(Duration::from_secs(4), |e| {
                e["type"] == "term_opened" && e["session_id"] == "term_live"
            })
            .expect("expected term_opened");
        assert_eq!(ev_open["ok"], true);

        let cmd_b64 = base64::engine::general_purpose::STANDARD.encode(b"echo REMOTE_PTY_E2E_OK\n");
        let send_in = serde_json::json!({
            "cmd": "data",
            "session_id": "term_live",
            "data_b64": cmd_b64
        })
        .to_string();
        let in_c = CString::new(send_in).unwrap();
        assert_eq!(openuu_send_term_command_json(client_rt, in_c.as_ptr()), 0);

        let got_output = client_col.wait_event(Duration::from_secs(5), |e| {
            if e["type"] != "term_data" || e["session_id"] != "term_live" {
                return false;
            }
            let raw = e["data_b64"].as_str().unwrap_or("");
            base64::engine::general_purpose::STANDARD
                .decode(raw)
                .map(|b| String::from_utf8_lossy(&b).contains("REMOTE_PTY_E2E_OK"))
                .unwrap_or(false)
        });
        assert!(got_output.is_some(), "expected REMOTE_PTY_E2E_OK in term_data");

        // Revoking terminal policy must immediately terminate the active PTY and emit term_closed.
        assert_eq!(openuu_set_remote_tools_policy(host_rt, true, false, root_c.as_ptr()), 0);
        let ev_closed = client_col.wait_event(Duration::from_secs(5), |e| {
            e["type"] == "term_closed" && e["session_id"] == "term_live"
        });
        assert!(ev_closed.is_some(), "expected term_closed after policy revoke");

        openuu_disconnect(client_rt);
        openuu_stop_host(host_rt);
        openuu_runtime_destroy(client_rt);
        openuu_runtime_destroy(host_rt);
    }
}
