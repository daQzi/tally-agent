//! Host-side Remote Terminal service (`TermOpen`/`TermData`/`TermResize`/`TermClose`/`TermFlowCredit`)
//! backed by native POSIX `openpty` on macOS/Linux and native Win32 ConPTY on Windows,
//! with 256 KiB flow-control credit gating and automatic child-shell termination on disconnect.
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};

use crate::fs_service::{resolve_safe_path, RemoteToolsPolicy};
use crate::protocol::pb;

pub const INITIAL_FLOW_CREDIT_BYTES: i64 = 256 * 1024;
pub const MAX_FLOW_CREDIT_BYTES: i64 = 1024 * 1024;
pub const MAX_SESSIONS_PER_PEER: usize = 4;

pub type TermOutputSink = Arc<dyn Fn(pb::ControlEnvelope) + Send + Sync>;

struct CreditGate {
    state: Mutex<(i64, bool)>, // (credit_bytes, closed)
    cv: Condvar,
}

impl CreditGate {
    fn new(initial: i64) -> Self {
        Self {
            state: Mutex::new((initial, false)),
            cv: Condvar::new(),
        }
    }

    fn wait_and_consume(&self, bytes: i64) -> bool {
        let mut guard = self.state.lock().unwrap();
        while guard.0 <= 0 && !guard.1 {
            guard = self.cv.wait(guard).unwrap();
        }
        if guard.1 {
            return false;
        }
        guard.0 -= bytes;
        true
    }

    fn add_credit(&self, delta: u32) {
        let mut guard = self.state.lock().unwrap();
        if !guard.1 {
            guard.0 = (guard.0.saturating_add(delta as i64)).min(MAX_FLOW_CREDIT_BYTES);
            self.cv.notify_all();
        }
    }

    fn close(&self) {
        let mut guard = self.state.lock().unwrap();
        guard.1 = true;
        self.cv.notify_all();
    }
}

trait PtyBackend: Send + Sync {
    fn write_all(&self, data: &[u8]) -> std::io::Result<()>;
    fn resize(&self, cols: u16, rows: u16) -> std::io::Result<()>;
    fn kill(&self);
}

struct ActivePtySession {
    backend: Arc<dyn PtyBackend>,
    credit: Arc<CreditGate>,
    closed: Arc<AtomicBool>,
}

impl ActivePtySession {
    fn terminate(&self) {
        if !self.closed.swap(true, Ordering::SeqCst) {
            self.credit.close();
            self.backend.kill();
        }
    }
}

pub struct SessionPtyManager {
    sessions: Mutex<HashMap<String, Arc<ActivePtySession>>>,
}

impl Default for SessionPtyManager {
    fn default() -> Self {
        Self {
            sessions: Mutex::new(HashMap::new()),
        }
    }
}

impl SessionPtyManager {
    pub fn open(
        self: &Arc<Self>,
        req: &pb::TermOpen,
        policy: &RemoteToolsPolicy,
        sink: TermOutputSink,
    ) {
        let sid = if req.session_id.trim().is_empty() {
            "default".to_string()
        } else {
            req.session_id.trim().to_string()
        };

        if !policy.terminal_allowed() {
            sink(term_opened_env(&sid, false, "remote_terminal_disabled", "", ""));
            return;
        }

        let cwd = match resolve_safe_path(&req.cwd, policy, true) {
            Ok(p) if p.is_dir() => p,
            Ok(p) => p.parent().map(PathBuf::from).unwrap_or_else(default_cwd),
            Err("path_outside_root") => {
                sink(term_opened_env(&sid, false, "path_outside_root", "", ""));
                return;
            }
            Err(_) => {
                if let Some(root) = &policy.restricted_root {
                    root.clone()
                } else {
                    default_cwd()
                }
            }
        };

        // Close any existing session with the same ID, and cap concurrent PTYs.
        {
            let mut guard = self.sessions.lock().unwrap();
            if let Some(existing) = guard.remove(&sid) {
                existing.terminate();
            }
            if guard.len() >= MAX_SESSIONS_PER_PEER {
                sink(term_opened_env(&sid, false, "too_many_terminal_sessions", "", ""));
                return;
            }
        }

        let cols = (req.cols.clamp(20, 400)) as u16;
        let rows = (req.rows.clamp(6, 200)) as u16;
        let credit = Arc::new(CreditGate::new(INITIAL_FLOW_CREDIT_BYTES));
        let closed = Arc::new(AtomicBool::new(false));
        let mgr_weak = Arc::downgrade(self);
        let sid_clone = sid.clone();

        match spawn_platform_pty(
            &sid,
            &cwd,
            &req.shell,
            cols,
            rows,
            Arc::clone(&credit),
            Arc::clone(&closed),
            Arc::clone(&sink),
            Box::new(move || {
                if let Some(mgr) = mgr_weak.upgrade() {
                    mgr.sessions.lock().unwrap().remove(&sid_clone);
                }
            }),
        ) {
            Ok((backend, resolved_shell)) => {
                let handle = Arc::new(ActivePtySession {
                    backend,
                    credit,
                    closed,
                });
                self.sessions.lock().unwrap().insert(sid.clone(), handle);
                sink(term_opened_env(
                    &sid,
                    true,
                    "",
                    &cwd.to_string_lossy(),
                    &resolved_shell,
                ));
            }
            Err(err) => {
                sink(term_opened_env(&sid, false, &err, "", ""));
            }
        }
    }

    pub fn write_input(&self, session_id: &str, data: &[u8]) {
        if data.is_empty() {
            return;
        }
        let handle = self.sessions.lock().unwrap().get(session_id).cloned();
        if let Some(h) = handle {
            let _ = h.backend.write_all(data);
        }
    }

    pub fn resize(&self, session_id: &str, cols: u32, rows: u32) {
        let handle = self.sessions.lock().unwrap().get(session_id).cloned();
        if let Some(h) = handle {
            let _ = h.backend.resize(cols.clamp(20, 400) as u16, rows.clamp(6, 200) as u16);
        }
    }

    pub fn add_credit(&self, session_id: &str, add_bytes: u32) {
        let handle = self.sessions.lock().unwrap().get(session_id).cloned();
        if let Some(h) = handle {
            h.credit.add_credit(add_bytes);
        }
    }

    pub fn close(&self, session_id: &str) {
        if let Some(h) = self.sessions.lock().unwrap().remove(session_id) {
            h.terminate();
        }
    }

    pub fn close_all(&self) {
        let all: Vec<Arc<ActivePtySession>> = {
            let mut guard = self.sessions.lock().unwrap();
            guard.drain().map(|(_, v)| v).collect()
        };
        for h in all {
            h.terminate();
        }
    }

    pub fn active_count(&self) -> usize {
        self.sessions.lock().unwrap().len()
    }
}

impl Drop for SessionPtyManager {
    fn drop(&mut self) {
        self.close_all();
    }
}

fn default_cwd() -> PathBuf {
    dirs::home_dir()
        .or_else(|| std::env::current_dir().ok())
        .unwrap_or_else(|| PathBuf::from("/"))
}

fn term_opened_env(
    session_id: &str,
    ok: bool,
    error: &str,
    cwd: &str,
    shell: &str,
) -> pb::ControlEnvelope {
    pb::ControlEnvelope {
        seq: 0,
        payload: Some(pb::control_envelope::Payload::TermOpened(pb::TermOpened {
            session_id: session_id.to_string(),
            ok,
            error: error.to_string(),
            cwd: cwd.to_string(),
            shell: shell.to_string(),
        })),
    }
}

fn term_data_env(session_id: &str, data: Vec<u8>) -> pb::ControlEnvelope {
    pb::ControlEnvelope {
        seq: 0,
        payload: Some(pb::control_envelope::Payload::TermData(pb::TermData {
            session_id: session_id.to_string(),
            data,
        })),
    }
}

fn term_closed_env(session_id: &str, exit_code: i32, reason: &str) -> pb::ControlEnvelope {
    pb::ControlEnvelope {
        seq: 0,
        payload: Some(pb::control_envelope::Payload::TermClosed(pb::TermClosed {
            session_id: session_id.to_string(),
            exit_code,
            reason: reason.to_string(),
        })),
    }
}

// ---------------------------------------------------------------------------
// macOS / Linux POSIX `openpty` implementation
// ---------------------------------------------------------------------------
#[cfg(all(unix, not(target_os = "ios"), not(target_os = "android")))]
mod platform {
    use super::*;
    use std::ffi::CString;
    use std::os::fd::RawFd;
    use std::path::Path;

    struct UnixPtyBackend {
        master_fd: Mutex<Option<RawFd>>,
        child_pid: libc::pid_t,
    }

    impl PtyBackend for UnixPtyBackend {
        fn write_all(&self, data: &[u8]) -> std::io::Result<()> {
            let guard = self.master_fd.lock().unwrap();
            let Some(fd) = *guard else {
                return Err(std::io::Error::new(std::io::ErrorKind::BrokenPipe, "pty closed"));
            };
            let mut offset = 0;
            while offset < data.len() {
                let n = unsafe {
                    libc::write(
                        fd,
                        data[offset..].as_ptr() as *const libc::c_void,
                        data.len() - offset,
                    )
                };
                if n < 0 {
                    let err = std::io::Error::last_os_error();
                    if err.kind() == std::io::ErrorKind::Interrupted {
                        continue;
                    }
                    return Err(err);
                }
                offset += n as usize;
            }
            Ok(())
        }

        fn resize(&self, cols: u16, rows: u16) -> std::io::Result<()> {
            let guard = self.master_fd.lock().unwrap();
            let Some(fd) = *guard else {
                return Ok(());
            };
            let ws = libc::winsize {
                ws_row: rows,
                ws_col: cols,
                ws_xpixel: 0,
                ws_ypixel: 0,
            };
            let rc = unsafe { libc::ioctl(fd, libc::TIOCSWINSZ as _, &ws) };
            if rc != 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        }

        fn kill(&self) {
            unsafe {
                // Signal entire process group first so subcommands exit cleanly.
                let _ = libc::kill(-self.child_pid, libc::SIGHUP);
                let _ = libc::kill(self.child_pid, libc::SIGTERM);
            }
            if let Some(fd) = self.master_fd.lock().unwrap().take() {
                unsafe {
                    libc::close(fd);
                }
            }
        }
    }

    impl Drop for UnixPtyBackend {
        fn drop(&mut self) {
            if let Some(fd) = self.master_fd.lock().unwrap().take() {
                unsafe {
                    libc::close(fd);
                }
            }
        }
    }

    pub(super) fn spawn(
        session_id: &str,
        cwd: &Path,
        requested_shell: &str,
        cols: u16,
        rows: u16,
        credit: Arc<CreditGate>,
        closed: Arc<AtomicBool>,
        sink: TermOutputSink,
        on_exit: Box<dyn FnOnce() + Send>,
    ) -> Result<(Arc<dyn PtyBackend>, String), String> {
        let shell_path = if !requested_shell.trim().is_empty() && Path::new(requested_shell.trim()).exists() {
            requested_shell.trim().to_string()
        } else {
            std::env::var("SHELL")
                .ok()
                .filter(|s| !s.is_empty() && Path::new(s).exists())
                .unwrap_or_else(|| {
                    if Path::new("/bin/zsh").exists() {
                        "/bin/zsh".to_string()
                    } else {
                        "/bin/sh".to_string()
                    }
                })
        };

        let mut master: RawFd = -1;
        let mut slave: RawFd = -1;
        let mut ws = libc::winsize {
            ws_row: rows,
            ws_col: cols,
            ws_xpixel: 0,
            ws_ypixel: 0,
        };
        let rc = unsafe {
            libc::openpty(
                &mut master,
                &mut slave,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
                &mut ws,
            )
        };
        if rc != 0 || master < 0 || slave < 0 {
            return Err(format!("openpty_failed: {}", std::io::Error::last_os_error()));
        }

        // Prevent fd leak into unrelated child processes.
        unsafe {
            libc::fcntl(master, libc::F_SETFD, libc::FD_CLOEXEC);
        }

        let c_shell = CString::new(shell_path.as_str()).map_err(|_| "invalid_shell".to_string())?;
        let c_cwd = CString::new(cwd.to_string_lossy().as_bytes())
            .map_err(|_| "invalid_cwd".to_string())?;
        let c_arg0 = c_shell.clone();
        let c_flag = CString::new("-l").unwrap();
        let c_term_k = CString::new("TERM").unwrap();
        let c_term_v = CString::new("xterm-256color").unwrap();
        let c_color_k = CString::new("COLORTERM").unwrap();
        let c_color_v = CString::new("truecolor").unwrap();

        let pid = unsafe { libc::fork() };
        if pid < 0 {
            unsafe {
                libc::close(master);
                libc::close(slave);
            }
            return Err(format!("fork_failed: {}", std::io::Error::last_os_error()));
        }

        if pid == 0 {
            // Child process
            unsafe {
                libc::close(master);
                libc::setsid();
                let _ = libc::ioctl(slave, libc::TIOCSCTTY as _, 0);
                libc::dup2(slave, 0);
                libc::dup2(slave, 1);
                libc::dup2(slave, 2);
                if slave > 2 {
                    libc::close(slave);
                }
                let _ = libc::chdir(c_cwd.as_ptr());
                libc::setenv(c_term_k.as_ptr(), c_term_v.as_ptr(), 1);
                libc::setenv(c_color_k.as_ptr(), c_color_v.as_ptr(), 1);
                let argv: [*const libc::c_char; 3] = [
                    c_arg0.as_ptr(),
                    c_flag.as_ptr(),
                    std::ptr::null(),
                ];
                libc::execv(c_shell.as_ptr(), argv.as_ptr());
                libc::_exit(127);
            }
        }

        // Parent process
        unsafe {
            libc::close(slave);
        }

        // Duplicate master fd for the dedicated reader thread so write/close do not race with read().
        let read_fd = unsafe { libc::dup(master) };
        if read_fd < 0 {
            unsafe {
                libc::kill(pid, libc::SIGKILL);
                libc::close(master);
            }
            return Err("dup_master_failed".to_string());
        }
        unsafe {
            libc::fcntl(read_fd, libc::F_SETFD, libc::FD_CLOEXEC);
        }

        let backend = Arc::new(UnixPtyBackend {
            master_fd: Mutex::new(Some(master)),
            child_pid: pid,
        });

        let sid = session_id.to_string();
        let backend_for_reader = Arc::clone(&backend);
        std::thread::Builder::new()
            .name(format!("tally-pty-{}", &sid))
            .spawn(move || {
                let mut buf = [0u8; 8192];
                loop {
                    if closed.load(Ordering::Relaxed) {
                        break;
                    }
                    let n = unsafe {
                        libc::read(read_fd, buf.as_mut_ptr() as *mut libc::c_void, buf.len())
                    };
                    if n > 0 {
                        let chunk = buf[..n as usize].to_vec();
                        if !credit.wait_and_consume(chunk.len() as i64) {
                            break;
                        }
                        sink(term_data_env(&sid, chunk));
                    } else if n == 0 {
                        break;
                    } else {
                        let err = std::io::Error::last_os_error();
                        if err.kind() == std::io::ErrorKind::Interrupted {
                            continue;
                        }
                        break;
                    }
                }
                unsafe {
                    libc::close(read_fd);
                }

                // Reap child process cleanly (escalate to SIGKILL if shutting down and stubborn).
                let mut status: libc::c_int = 0;
                let mut reaped = false;
                for _ in 0..12 {
                    let r = unsafe { libc::waitpid(pid, &mut status, libc::WNOHANG) };
                    if r == pid {
                        reaped = true;
                        break;
                    }
                    if r < 0 {
                        reaped = true;
                        break;
                    }
                    std::thread::sleep(std::time::Duration::from_millis(25));
                }
                if !reaped {
                    unsafe {
                        let _ = libc::kill(-pid, libc::SIGKILL);
                        let _ = libc::kill(pid, libc::SIGKILL);
                        let _ = libc::waitpid(pid, &mut status, 0);
                    }
                }
                let exit_code = if libc::WIFEXITED(status) {
                    libc::WEXITSTATUS(status)
                } else {
                    -1
                };
                let was_closed = closed.swap(true, Ordering::SeqCst);
                let _ = backend_for_reader;
                on_exit();
                sink(term_closed_env(
                    &sid,
                    exit_code,
                    if was_closed { "closed" } else { "exited" },
                ));
            })
            .map_err(|e| format!("spawn_reader_failed: {e}"))?;

        Ok((backend, shell_path))
    }
}

// ---------------------------------------------------------------------------
// Windows native ConPTY implementation (CreatePseudoConsole)
// ---------------------------------------------------------------------------
#[cfg(windows)]
mod platform {
    use super::*;
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use std::path::Path;
    use std::ptr;

    type HANDLE = *mut std::ffi::c_void;
    type HPCON = *mut std::ffi::c_void;
    type BOOL = i32;
    type DWORD = u32;
    type HRESULT = i32;

    const INVALID_HANDLE_VALUE: HANDLE = -1isize as HANDLE;
    const EXTENDED_STARTUPINFO_PRESENT: DWORD = 0x0008_0000;
    const PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE: usize = 0x0002_0016;
    const INFINITE: DWORD = 0xFFFF_FFFF;

    #[repr(C)]
    #[derive(Clone, Copy)]
    struct COORD {
        x: i16,
        y: i16,
    }

    #[repr(C)]
    struct SECURITY_ATTRIBUTES {
        n_length: DWORD,
        lp_security_descriptor: *mut std::ffi::c_void,
        b_inherit_handle: BOOL,
    }

    #[repr(C)]
    struct STARTUPINFOW {
        cb: DWORD,
        lp_reserved: *mut u16,
        lp_desktop: *mut u16,
        lp_title: *mut u16,
        dw_x: DWORD,
        dw_y: DWORD,
        dw_x_size: DWORD,
        dw_y_size: DWORD,
        dw_x_count_chars: DWORD,
        dw_y_count_chars: DWORD,
        dw_fill_attribute: DWORD,
        dw_flags: DWORD,
        w_show_window: u16,
        cb_reserved2: u16,
        lp_reserved2: *mut u8,
        h_std_input: HANDLE,
        h_std_output: HANDLE,
        h_std_error: HANDLE,
    }

    #[repr(C)]
    struct STARTUPINFOEXW {
        startup_info: STARTUPINFOW,
        lp_attribute_list: *mut std::ffi::c_void,
    }

    #[repr(C)]
    struct PROCESS_INFORMATION {
        h_process: HANDLE,
        h_thread: HANDLE,
        dw_process_id: DWORD,
        dw_thread_id: DWORD,
    }

    extern "system" {
        fn CreatePipe(
            h_read_pipe: *mut HANDLE,
            h_write_pipe: *mut HANDLE,
            lp_pipe_attributes: *const SECURITY_ATTRIBUTES,
            n_size: DWORD,
        ) -> BOOL;
        fn CreatePseudoConsole(
            size: COORD,
            h_input: HANDLE,
            h_output: HANDLE,
            dw_flags: DWORD,
            ph_pc: *mut HPCON,
        ) -> HRESULT;
        fn ResizePseudoConsole(h_pc: HPCON, size: COORD) -> HRESULT;
        fn ClosePseudoConsole(h_pc: HPCON);
        fn InitializeProcThreadAttributeList(
            lp_attribute_list: *mut std::ffi::c_void,
            dw_attribute_count: DWORD,
            dw_flags: DWORD,
            lp_size: *mut usize,
        ) -> BOOL;
        fn UpdateProcThreadAttribute(
            lp_attribute_list: *mut std::ffi::c_void,
            dw_flags: DWORD,
            attribute: usize,
            lp_value: *const std::ffi::c_void,
            cb_size: usize,
            lp_previous_value: *mut std::ffi::c_void,
            lp_return_size: *mut usize,
        ) -> BOOL;
        fn DeleteProcThreadAttributeList(lp_attribute_list: *mut std::ffi::c_void);
        fn CreateProcessW(
            lp_application_name: *const u16,
            lp_command_line: *mut u16,
            lp_process_attributes: *const SECURITY_ATTRIBUTES,
            lp_thread_attributes: *const SECURITY_ATTRIBUTES,
            b_inherit_handles: BOOL,
            dw_creation_flags: DWORD,
            lp_environment: *mut std::ffi::c_void,
            lp_current_directory: *const u16,
            lp_startup_info: *const STARTUPINFOW,
            lp_process_information: *mut PROCESS_INFORMATION,
        ) -> BOOL;
        fn ReadFile(
            h_file: HANDLE,
            lp_buffer: *mut u8,
            n_number_of_bytes_to_read: DWORD,
            lp_number_of_bytes_read: *mut DWORD,
            lp_overlapped: *mut std::ffi::c_void,
        ) -> BOOL;
        fn WriteFile(
            h_file: HANDLE,
            lp_buffer: *const u8,
            n_number_of_bytes_to_write: DWORD,
            lp_number_of_bytes_written: *mut DWORD,
            lp_overlapped: *mut std::ffi::c_void,
        ) -> BOOL;
        fn CloseHandle(h_object: HANDLE) -> BOOL;
        fn TerminateProcess(h_process: HANDLE, u_exit_code: u32) -> BOOL;
        fn WaitForSingleObject(h_handle: HANDLE, dw_milliseconds: DWORD) -> DWORD;
        fn GetExitCodeProcess(h_process: HANDLE, lp_exit_code: *mut DWORD) -> BOOL;
    }

    fn wide_null(s: &OsStr) -> Vec<u16> {
        s.encode_wide().chain(std::iter::once(0)).collect()
    }

    struct WinConPtyState {
        hpc: HPCON,
        in_write: HANDLE,
        proc_handle: HANDLE,
    }
    unsafe impl Send for WinConPtyState {}

    struct WinConPtyBackend {
        state: Mutex<Option<WinConPtyState>>,
    }

    impl PtyBackend for WinConPtyBackend {
        fn write_all(&self, data: &[u8]) -> std::io::Result<()> {
            let guard = self.state.lock().unwrap();
            let Some(st) = guard.as_ref() else {
                return Err(std::io::Error::new(std::io::ErrorKind::BrokenPipe, "conpty closed"));
            };
            let mut offset = 0;
            while offset < data.len() {
                let mut written: DWORD = 0;
                let ok = unsafe {
                    WriteFile(
                        st.in_write,
                        data[offset..].as_ptr(),
                        (data.len() - offset) as DWORD,
                        &mut written,
                        ptr::null_mut(),
                    )
                };
                if ok == 0 || written == 0 {
                    return Err(std::io::Error::last_os_error());
                }
                offset += written as usize;
            }
            Ok(())
        }

        fn resize(&self, cols: u16, rows: u16) -> std::io::Result<()> {
            let guard = self.state.lock().unwrap();
            let Some(st) = guard.as_ref() else {
                return Ok(());
            };
            let hr = unsafe {
                ResizePseudoConsole(
                    st.hpc,
                    COORD {
                        x: cols as i16,
                        y: rows as i16,
                    },
                )
            };
            if hr < 0 {
                return Err(std::io::Error::other(format!("ResizePseudoConsole failed: 0x{:08x}", hr as u32)));
            }
            Ok(())
        }

        fn kill(&self) {
            if let Some(st) = self.state.lock().unwrap().take() {
                unsafe {
                    if !st.proc_handle.is_null() && st.proc_handle != INVALID_HANDLE_VALUE {
                        TerminateProcess(st.proc_handle, 1);
                    }
                    if !st.hpc.is_null() {
                        ClosePseudoConsole(st.hpc);
                    }
                    if !st.in_write.is_null() && st.in_write != INVALID_HANDLE_VALUE {
                        CloseHandle(st.in_write);
                    }
                    if !st.proc_handle.is_null() && st.proc_handle != INVALID_HANDLE_VALUE {
                        CloseHandle(st.proc_handle);
                    }
                }
            }
        }
    }

    impl Drop for WinConPtyBackend {
        fn drop(&mut self) {
            self.kill();
        }
    }

    struct SendHandle(HANDLE);
    unsafe impl Send for SendHandle {}

    pub(super) fn spawn(
        session_id: &str,
        cwd: &Path,
        requested_shell: &str,
        cols: u16,
        rows: u16,
        credit: Arc<CreditGate>,
        closed: Arc<AtomicBool>,
        sink: TermOutputSink,
        on_exit: Box<dyn FnOnce() + Send>,
    ) -> Result<(Arc<dyn PtyBackend>, String), String> {
        let shell_cmd = if !requested_shell.trim().is_empty() {
            requested_shell.trim().to_string()
        } else {
            "powershell.exe -NoLogo".to_string()
        };

        let mut in_read: HANDLE = ptr::null_mut();
        let mut in_write: HANDLE = ptr::null_mut();
        let mut out_read: HANDLE = ptr::null_mut();
        let mut out_write: HANDLE = ptr::null_mut();
        unsafe {
            if CreatePipe(&mut in_read, &mut in_write, ptr::null(), 0) == 0 {
                return Err("create_pipe_in_failed".to_string());
            }
            if CreatePipe(&mut out_read, &mut out_write, ptr::null(), 0) == 0 {
                CloseHandle(in_read);
                CloseHandle(in_write);
                return Err("create_pipe_out_failed".to_string());
            }
        }

        let mut hpc: HPCON = ptr::null_mut();
        let hr = unsafe {
            CreatePseudoConsole(
                COORD {
                    x: cols as i16,
                    y: rows as i16,
                },
                in_read,
                out_write,
                0,
                &mut hpc,
            )
        };
        unsafe {
            CloseHandle(in_read);
            CloseHandle(out_write);
        }
        if hr < 0 || hpc.is_null() {
            unsafe {
                CloseHandle(in_write);
                CloseHandle(out_read);
            }
            return Err(format!("create_pseudoconsole_failed: 0x{:08x}", hr as u32));
        }

        let mut attr_size: usize = 0;
        unsafe {
            InitializeProcThreadAttributeList(ptr::null_mut(), 1, 0, &mut attr_size);
        }
        let mut attr_buf = vec![0u8; attr_size.max(64)];
        let attr_list = attr_buf.as_mut_ptr() as *mut std::ffi::c_void;
        let attr_ok = unsafe {
            InitializeProcThreadAttributeList(attr_list, 1, 0, &mut attr_size) != 0
                && UpdateProcThreadAttribute(
                    attr_list,
                    0,
                    PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                    hpc as *const std::ffi::c_void,
                    std::mem::size_of::<HPCON>(),
                    ptr::null_mut(),
                    ptr::null_mut(),
                ) != 0
        };
        if !attr_ok {
            unsafe {
                ClosePseudoConsole(hpc);
                CloseHandle(in_write);
                CloseHandle(out_read);
            }
            return Err("init_proc_attr_failed".to_string());
        }

        let mut si_ex: STARTUPINFOEXW = unsafe { std::mem::zeroed() };
        si_ex.startup_info.cb = std::mem::size_of::<STARTUPINFOEXW>() as DWORD;
        si_ex.lp_attribute_list = attr_list;
        let mut pi: PROCESS_INFORMATION = unsafe { std::mem::zeroed() };
        let mut cmd_w = wide_null(OsStr::new(&shell_cmd));
        let cwd_w = wide_null(cwd.as_os_str());
        let created = unsafe {
            CreateProcessW(
                ptr::null(),
                cmd_w.as_mut_ptr(),
                ptr::null(),
                ptr::null(),
                0,
                EXTENDED_STARTUPINFO_PRESENT,
                ptr::null_mut(),
                cwd_w.as_ptr(),
                &si_ex.startup_info,
                &mut pi,
            )
        };
        unsafe {
            DeleteProcThreadAttributeList(attr_list);
        }
        if created == 0 {
            unsafe {
                ClosePseudoConsole(hpc);
                CloseHandle(in_write);
                CloseHandle(out_read);
            }
            return Err(format!("create_process_failed: {}", std::io::Error::last_os_error()));
        }
        unsafe {
            CloseHandle(pi.h_thread);
        }

        let backend = Arc::new(WinConPtyBackend {
            state: Mutex::new(Some(WinConPtyState {
                hpc,
                in_write,
                proc_handle: pi.h_process,
            })),
        });

        let sid = session_id.to_string();
        let out_read_send = SendHandle(out_read);
        let backend_for_reader = Arc::clone(&backend);
        std::thread::Builder::new()
            .name(format!("tally-conpty-{}", &sid))
            .spawn(move || {
                let mut buf = [0u8; 8192];
                loop {
                    if closed.load(Ordering::Relaxed) {
                        break;
                    }
                    let mut read_n: DWORD = 0;
                    let ok = unsafe {
                        ReadFile(
                            out_read_send.0,
                            buf.as_mut_ptr(),
                            buf.len() as DWORD,
                            &mut read_n,
                            ptr::null_mut(),
                        )
                    };
                    if ok == 0 || read_n == 0 {
                        break;
                    }
                    let chunk = buf[..read_n as usize].to_vec();
                    if !credit.wait_and_consume(chunk.len() as i64) {
                        break;
                    }
                    sink(term_data_env(&sid, chunk));
                }
                unsafe {
                    CloseHandle(out_read_send.0);
                }
                let mut exit_code: DWORD = 0;
                if let Some(st) = backend_for_reader.state.lock().unwrap().as_ref() {
                    unsafe {
                        let _ = WaitForSingleObject(st.proc_handle, 500);
                        let _ = GetExitCodeProcess(st.proc_handle, &mut exit_code);
                    }
                }
                let was_closed = closed.swap(true, Ordering::SeqCst);
                backend_for_reader.kill();
                on_exit();
                sink(term_closed_env(
                    &sid,
                    exit_code as i32,
                    if was_closed { "closed" } else { "exited" },
                ));
            })
            .map_err(|e| format!("spawn_reader_failed: {e}"))?;

        Ok((backend, shell_cmd))
    }
}

// ---------------------------------------------------------------------------
// Mobile (iOS / Android) client-only stub: mobile devices never act as PTY hosts
// ---------------------------------------------------------------------------
#[cfg(any(target_os = "ios", target_os = "android"))]
mod platform {
    use super::*;
    use std::path::Path;

    pub(super) fn spawn(
        _session_id: &str,
        _cwd: &Path,
        _requested_shell: &str,
        _cols: u16,
        _rows: u16,
        _credit: Arc<CreditGate>,
        _closed: Arc<AtomicBool>,
        _sink: TermOutputSink,
        _on_exit: Box<dyn FnOnce() + Send>,
    ) -> Result<(Arc<dyn PtyBackend>, String), String> {
        Err("pty_unsupported_on_mobile".to_string())
    }
}

fn spawn_platform_pty(
    session_id: &str,
    cwd: &std::path::Path,
    requested_shell: &str,
    cols: u16,
    rows: u16,
    credit: Arc<CreditGate>,
    closed: Arc<AtomicBool>,
    sink: TermOutputSink,
    on_exit: Box<dyn FnOnce() + Send>,
) -> Result<(Arc<dyn PtyBackend>, String), String> {
    platform::spawn(
        session_id,
        cwd,
        requested_shell,
        cols,
        rows,
        credit,
        closed,
        sink,
        on_exit,
    )
}

#[cfg(all(test, unix, not(target_os = "ios"), not(target_os = "android")))]
mod tests {
    use super::*;
    use std::sync::mpsc;
    use std::time::Duration;

    #[test]
    fn denies_when_terminal_policy_disabled() {
        let mgr = Arc::new(SessionPtyManager::default());
        let policy = RemoteToolsPolicy {
            host_enabled: true,
            allow_files: true,
            allow_terminal: false,
            restricted_root: None,
        };
        let (tx, rx) = mpsc::channel();
        let sink: TermOutputSink = Arc::new(move |env| {
            let _ = tx.send(env);
        });
        mgr.open(
            &pb::TermOpen {
                session_id: "s1".into(),
                cwd: String::new(),
                cols: 80,
                rows: 24,
                shell: "/bin/sh".into(),
            },
            &policy,
            sink,
        );
        let env = rx.recv_timeout(Duration::from_secs(2)).unwrap();
        match env.payload {
            Some(pb::control_envelope::Payload::TermOpened(opened)) => {
                assert!(!opened.ok);
                assert_eq!(opened.error, "remote_terminal_disabled");
            }
            other => panic!("unexpected payload: {other:?}"),
        }
        assert_eq!(mgr.active_count(), 0);
    }

    #[test]
    fn spawns_pty_runs_command_resizes_and_cleans_up_on_close() {
        let mgr = Arc::new(SessionPtyManager::default());
        let dir = tempfile::tempdir().unwrap();
        let policy = RemoteToolsPolicy {
            host_enabled: true,
            allow_files: false,
            allow_terminal: true,
            restricted_root: Some(dir.path().to_path_buf()),
        };
        let (tx, rx) = mpsc::channel();
        let sink: TermOutputSink = Arc::new(move |env| {
            let _ = tx.send(env);
        });
        mgr.open(
            &pb::TermOpen {
                session_id: "pty-1".into(),
                cwd: dir.path().to_string_lossy().into_owned(),
                cols: 80,
                rows: 24,
                shell: "/bin/sh".into(),
            },
            &policy,
            sink,
        );
        let first = rx.recv_timeout(Duration::from_secs(3)).unwrap();
        match first.payload {
            Some(pb::control_envelope::Payload::TermOpened(opened)) => {
                assert!(opened.ok, "open failed: {}", opened.error);
            }
            other => panic!("expected TermOpened, got {other:?}"),
        }
        assert_eq!(mgr.active_count(), 1);
        mgr.resize("pty-1", 100, 32);
        mgr.write_input("pty-1", b"echo TALLY_PTY_OK_99\n");

        let mut collected = String::new();
        let deadline = std::time::Instant::now() + Duration::from_secs(4);
        while std::time::Instant::now() < deadline {
            if let Ok(env) = rx.recv_timeout(Duration::from_millis(200)) {
                if let Some(pb::control_envelope::Payload::TermData(td)) = env.payload {
                    collected.push_str(&String::from_utf8_lossy(&td.data));
                    mgr.add_credit("pty-1", td.data.len() as u32);
                    if collected.contains("TALLY_PTY_OK_99") {
                        break;
                    }
                }
            }
        }
        assert!(
            collected.contains("TALLY_PTY_OK_99"),
            "did not observe command output in PTY stream: {collected:?}"
        );

        mgr.close_all();
        assert_eq!(mgr.active_count(), 0);
    }
}
