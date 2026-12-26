//! Host-side Remote File Manager service (`FsRequest` -> `FsResponse`) with policy gating,
//! optional `restricted_root` confinement, and root/home/system delete protection.
use std::fs::{self, OpenOptions};
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Component, Path, PathBuf};
use std::time::UNIX_EPOCH;

use crate::protocol::pb;

pub const MAX_READ_CHUNK_BYTES: usize = 256 * 1024;
pub const MAX_WRITE_CHUNK_BYTES: usize = 512 * 1024;
pub const MAX_LIST_ENTRIES: usize = 2_000;

#[derive(Debug, Clone, Default)]
pub struct RemoteToolsPolicy {
    pub host_enabled: bool,
    pub allow_files: bool,
    pub allow_terminal: bool,
    pub restricted_root: Option<PathBuf>,
}

impl RemoteToolsPolicy {
    pub fn files_allowed(&self) -> bool {
        self.host_enabled && self.allow_files
    }

    pub fn terminal_allowed(&self) -> bool {
        self.host_enabled && self.allow_terminal
    }
}

fn error_response(request_id: &str, code: impl Into<String>) -> pb::FsResponse {
    pb::FsResponse {
        request_id: request_id.to_string(),
        ok: false,
        error: code.into(),
        resolved_path: String::new(),
        parent_path: String::new(),
        entries: Vec::new(),
        entry: None,
        offset: 0,
        total_size: 0,
        eof: false,
        data: Vec::new(),
    }
}

fn default_home_dir() -> PathBuf {
    dirs::home_dir()
        .or_else(|| std::env::current_dir().ok())
        .unwrap_or_else(|| PathBuf::from("/"))
}

fn expand_tilde(raw: &str) -> PathBuf {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed == "~" {
        return default_home_dir();
    }
    if let Some(rest) = trimmed.strip_prefix("~/").or_else(|| trimmed.strip_prefix("~\\")) {
        return default_home_dir().join(rest);
    }
    PathBuf::from(trimmed)
}

/// Normalizes a path lexically without requiring the target to already exist.
fn lexical_normalize(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for comp in path.components() {
        match comp {
            Component::Prefix(p) => out.push(p.as_os_str()),
            Component::RootDir => out.push(comp.as_os_str()),
            Component::CurDir => {}
            Component::ParentDir => {
                if !out.pop() {
                    // Stay pinned at root
                }
            }
            Component::Normal(part) => out.push(part),
        }
    }
    if out.as_os_str().is_empty() {
        PathBuf::from("/")
    } else {
        out
    }
}

/// Resolves `raw_path` and enforces `policy.restricted_root` confinement if configured.
pub fn resolve_safe_path(
    raw_path: &str,
    policy: &RemoteToolsPolicy,
    must_exist: bool,
) -> std::result::Result<PathBuf, &'static str> {
    let trimmed = raw_path.trim();
    let candidate = if trimmed.is_empty() {
        if let Some(root) = &policy.restricted_root {
            root.clone()
        } else {
            default_home_dir()
        }
    } else {
        let expanded = expand_tilde(trimmed);
        if expanded.is_absolute() {
            expanded
        } else if let Some(root) = &policy.restricted_root {
            root.join(expanded)
        } else {
            default_home_dir().join(expanded)
        }
    };

    let resolved = if candidate.exists() {
        fs::canonicalize(&candidate).unwrap_or_else(|_| lexical_normalize(&candidate))
    } else if must_exist {
        return Err("path_not_found");
    } else {
        let Some(parent) = candidate.parent() else {
            return Err("invalid_path");
        };
        let Some(name) = candidate.file_name() else {
            return Err("invalid_path");
        };
        let canon_parent = if parent.exists() {
            fs::canonicalize(parent).unwrap_or_else(|_| lexical_normalize(parent))
        } else {
            lexical_normalize(parent)
        };
        canon_parent.join(name)
    };

    if let Some(root) = &policy.restricted_root {
        let canon_root = fs::canonicalize(root).unwrap_or_else(|_| lexical_normalize(root));
        if !resolved.starts_with(&canon_root) {
            return Err("path_outside_root");
        }
    }

    Ok(resolved)
}

fn is_protected_delete_target(target: &Path, policy: &RemoteToolsPolicy) -> bool {
    let canon = fs::canonicalize(target).unwrap_or_else(|_| lexical_normalize(target));

    // Never allow deleting filesystem root or drive root (e.g. `/` or `C:\`).
    if canon.parent().is_none() {
        return true;
    }

    // Never allow deleting the user's home directory or configured restricted root itself.
    if let Some(home) = dirs::home_dir() {
        let canon_home = fs::canonicalize(&home).unwrap_or(home);
        if canon == canon_home {
            return true;
        }
    }
    if let Some(root) = &policy.restricted_root {
        let canon_root = fs::canonicalize(root).unwrap_or_else(|_| lexical_normalize(root));
        if canon == canon_root {
            return true;
        }
    }

    // Block top-level critical OS directories.
    let s = canon.to_string_lossy();
    let lower = s.trim_end_matches(['/', '\\']).to_ascii_lowercase();
    matches!(
        lower.as_str(),
        "" | "/"
            | "/system"
            | "/library"
            | "/applications"
            | "/users"
            | "/usr"
            | "/bin"
            | "/sbin"
            | "/etc"
            | "/var"
            | "/private"
            | "/home"
            | "c:"
            | "c:\\windows"
            | "c:\\program files"
            | "c:\\program files (x86)"
            | "c:\\users"
    )
}

fn metadata_to_entry(path: &Path, meta: &fs::Metadata, sym_meta: Option<&fs::Metadata>) -> pb::FsEntry {
    let name = path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .filter(|n| !n.is_empty())
        .unwrap_or_else(|| path.to_string_lossy().into_owned());
    let modified_ms = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0);
    let is_symlink = sym_meta
        .map(|m| m.file_type().is_symlink())
        .unwrap_or(false);
    pb::FsEntry {
        name,
        path: path.to_string_lossy().into_owned(),
        is_dir: meta.is_dir(),
        size: if meta.is_dir() { 0 } else { meta.len() },
        modified_ms,
        is_symlink,
        read_only: meta.permissions().readonly(),
    }
}

fn compute_parent_path(path: &Path, policy: &RemoteToolsPolicy) -> String {
    if let Some(root) = &policy.restricted_root {
        let canon_root = fs::canonicalize(root).unwrap_or_else(|_| lexical_normalize(root));
        if path == canon_root {
            return String::new();
        }
    }
    match path.parent() {
        Some(p) if p != path => p.to_string_lossy().into_owned(),
        _ => {
            #[cfg(windows)]
            {
                if policy.restricted_root.is_none() {
                    return "/".to_string();
                }
            }
            String::new()
        }
    }
}

#[cfg(windows)]
fn list_windows_drives(request_id: &str) -> pb::FsResponse {
    let mut entries = Vec::new();
    for letter in b'A'..=b'Z' {
        let drive = format!("{}:\\", letter as char);
        let p = PathBuf::from(&drive);
        if p.exists() {
            entries.push(pb::FsEntry {
                name: format!("{}:", letter as char),
                path: drive,
                is_dir: true,
                size: 0,
                modified_ms: 0,
                is_symlink: false,
                read_only: false,
            });
        }
    }
    pb::FsResponse {
        request_id: request_id.to_string(),
        ok: true,
        error: String::new(),
        resolved_path: "/".to_string(),
        parent_path: String::new(),
        entries,
        entry: None,
        offset: 0,
        total_size: 0,
        eof: true,
        data: Vec::new(),
    }
}

pub fn handle_fs_request(req: &pb::FsRequest, policy: &RemoteToolsPolicy) -> pb::FsResponse {
    let req_id = req.request_id.as_str();
    if !policy.files_allowed() {
        return error_response(req_id, "remote_files_disabled");
    }

    let op = pb::fs_request::Op::try_from(req.op).unwrap_or(pb::fs_request::Op::ListDir);
    match op {
        pb::fs_request::Op::ListDir => {
            #[cfg(windows)]
            if req.path.trim() == "/" && policy.restricted_root.is_none() {
                return list_windows_drives(req_id);
            }
            let dir = match resolve_safe_path(&req.path, policy, true) {
                Ok(p) => p,
                Err(code) => return error_response(req_id, code),
            };
            let read_dir = match fs::read_dir(&dir) {
                Ok(rd) => rd,
                Err(e) => return error_response(req_id, format!("list_failed: {e}")),
            };
            let mut entries = Vec::new();
            for item in read_dir.flatten() {
                if entries.len() >= MAX_LIST_ENTRIES {
                    break;
                }
                let entry_path = item.path();
                let sym_meta = fs::symlink_metadata(&entry_path).ok();
                let meta = match fs::metadata(&entry_path) {
                    Ok(m) => m,
                    Err(_) => match &sym_meta {
                        Some(m) => m.clone(),
                        None => continue,
                    },
                };
                entries.push(metadata_to_entry(&entry_path, &meta, sym_meta.as_ref()));
            }
            entries.sort_by(|a, b| {
                b.is_dir
                    .cmp(&a.is_dir)
                    .then_with(|| a.name.to_ascii_lowercase().cmp(&b.name.to_ascii_lowercase()))
            });
            pb::FsResponse {
                request_id: req_id.to_string(),
                ok: true,
                error: String::new(),
                resolved_path: dir.to_string_lossy().into_owned(),
                parent_path: compute_parent_path(&dir, policy),
                entries,
                entry: None,
                offset: 0,
                total_size: 0,
                eof: true,
                data: Vec::new(),
            }
        }
        pb::fs_request::Op::Stat => {
            let path = match resolve_safe_path(&req.path, policy, true) {
                Ok(p) => p,
                Err(code) => return error_response(req_id, code),
            };
            let sym_meta = fs::symlink_metadata(&path).ok();
            let meta = match fs::metadata(&path) {
                Ok(m) => m,
                Err(e) => return error_response(req_id, format!("stat_failed: {e}")),
            };
            let entry = metadata_to_entry(&path, &meta, sym_meta.as_ref());
            pb::FsResponse {
                request_id: req_id.to_string(),
                ok: true,
                error: String::new(),
                resolved_path: path.to_string_lossy().into_owned(),
                parent_path: compute_parent_path(&path, policy),
                entries: Vec::new(),
                entry: Some(entry),
                offset: 0,
                total_size: meta.len(),
                eof: true,
                data: Vec::new(),
            }
        }
        pb::fs_request::Op::Mkdir => {
            let path = match resolve_safe_path(&req.path, policy, false) {
                Ok(p) => p,
                Err(code) => return error_response(req_id, code),
            };
            if let Err(e) = fs::create_dir_all(&path) {
                return error_response(req_id, format!("mkdir_failed: {e}"));
            }
            pb::FsResponse {
                request_id: req_id.to_string(),
                ok: true,
                error: String::new(),
                resolved_path: path.to_string_lossy().into_owned(),
                parent_path: compute_parent_path(&path, policy),
                entries: Vec::new(),
                entry: None,
                offset: 0,
                total_size: 0,
                eof: true,
                data: Vec::new(),
            }
        }
        pb::fs_request::Op::Delete => {
            let path = match resolve_safe_path(&req.path, policy, true) {
                Ok(p) => p,
                Err(code) => return error_response(req_id, code),
            };
            if is_protected_delete_target(&path, policy) {
                return error_response(req_id, "protected_path");
            }
            let sym_meta = match fs::symlink_metadata(&path) {
                Ok(m) => m,
                Err(e) => return error_response(req_id, format!("delete_failed: {e}")),
            };
            let res = if sym_meta.is_dir() && !sym_meta.file_type().is_symlink() {
                fs::remove_dir_all(&path)
            } else {
                fs::remove_file(&path)
            };
            if let Err(e) = res {
                return error_response(req_id, format!("delete_failed: {e}"));
            }
            pb::FsResponse {
                request_id: req_id.to_string(),
                ok: true,
                error: String::new(),
                resolved_path: path.to_string_lossy().into_owned(),
                parent_path: compute_parent_path(&path, policy),
                entries: Vec::new(),
                entry: None,
                offset: 0,
                total_size: 0,
                eof: true,
                data: Vec::new(),
            }
        }
        pb::fs_request::Op::Rename => {
            let src = match resolve_safe_path(&req.path, policy, true) {
                Ok(p) => p,
                Err(code) => return error_response(req_id, code),
            };
            if is_protected_delete_target(&src, policy) {
                return error_response(req_id, "protected_path");
            }
            let dst = match resolve_safe_path(&req.dest_path, policy, false) {
                Ok(p) => p,
                Err(code) => return error_response(req_id, code),
            };
            if let Err(e) = fs::rename(&src, &dst) {
                return error_response(req_id, format!("rename_failed: {e}"));
            }
            pb::FsResponse {
                request_id: req_id.to_string(),
                ok: true,
                error: String::new(),
                resolved_path: dst.to_string_lossy().into_owned(),
                parent_path: compute_parent_path(&dst, policy),
                entries: Vec::new(),
                entry: None,
                offset: 0,
                total_size: 0,
                eof: true,
                data: Vec::new(),
            }
        }
        pb::fs_request::Op::ReadChunk => {
            let path = match resolve_safe_path(&req.path, policy, true) {
                Ok(p) => p,
                Err(code) => return error_response(req_id, code),
            };
            let mut file = match fs::File::open(&path) {
                Ok(f) => f,
                Err(e) => return error_response(req_id, format!("read_failed: {e}")),
            };
            let total_size = file.metadata().map(|m| m.len()).unwrap_or(0);
            if req.offset >= total_size {
                return pb::FsResponse {
                    request_id: req_id.to_string(),
                    ok: true,
                    error: String::new(),
                    resolved_path: path.to_string_lossy().into_owned(),
                    parent_path: compute_parent_path(&path, policy),
                    entries: Vec::new(),
                    entry: None,
                    offset: req.offset,
                    total_size,
                    eof: true,
                    data: Vec::new(),
                };
            }
            if let Err(e) = file.seek(SeekFrom::Start(req.offset)) {
                return error_response(req_id, format!("seek_failed: {e}"));
            }
            let want = if req.length == 0 {
                MAX_READ_CHUNK_BYTES
            } else {
                (req.length as usize).min(MAX_READ_CHUNK_BYTES)
            };
            let mut buf = vec![0u8; want];
            let read_n = match file.read(&mut buf) {
                Ok(n) => n,
                Err(e) => return error_response(req_id, format!("read_failed: {e}")),
            };
            buf.truncate(read_n);
            let next_offset = req.offset.saturating_add(read_n as u64);
            let eof = read_n == 0 || next_offset >= total_size;
            pb::FsResponse {
                request_id: req_id.to_string(),
                ok: true,
                error: String::new(),
                resolved_path: path.to_string_lossy().into_owned(),
                parent_path: compute_parent_path(&path, policy),
                entries: Vec::new(),
                entry: None,
                offset: req.offset,
                total_size,
                eof,
                data: buf,
            }
        }
        pb::fs_request::Op::WriteChunk => {
            if req.data.len() > MAX_WRITE_CHUNK_BYTES {
                return error_response(req_id, "chunk_too_large");
            }
            let path = match resolve_safe_path(&req.path, policy, false) {
                Ok(p) => p,
                Err(code) => return error_response(req_id, code),
            };
            if let Some(parent) = path.parent() {
                if !parent.exists() {
                    if let Err(e) = fs::create_dir_all(parent) {
                        return error_response(req_id, format!("mkdir_parent_failed: {e}"));
                    }
                }
            }
            let mut opts = OpenOptions::new();
            opts.create(true).write(true);
            if req.truncate && req.offset == 0 {
                opts.truncate(true);
            }
            let mut file = match opts.open(&path) {
                Ok(f) => f,
                Err(e) => return error_response(req_id, format!("write_open_failed: {e}")),
            };
            if let Err(e) = file.seek(SeekFrom::Start(req.offset)) {
                return error_response(req_id, format!("seek_failed: {e}"));
            }
            if let Err(e) = file.write_all(&req.data) {
                return error_response(req_id, format!("write_failed: {e}"));
            }
            let total_size = file.metadata().map(|m| m.len()).unwrap_or(req.offset + req.data.len() as u64);
            pb::FsResponse {
                request_id: req_id.to_string(),
                ok: true,
                error: String::new(),
                resolved_path: path.to_string_lossy().into_owned(),
                parent_path: compute_parent_path(&path, policy),
                entries: Vec::new(),
                entry: None,
                offset: req.offset + req.data.len() as u64,
                total_size,
                eof: true,
                data: Vec::new(),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_policy(root: PathBuf, allow_files: bool) -> RemoteToolsPolicy {
        RemoteToolsPolicy {
            host_enabled: true,
            allow_files,
            allow_terminal: false,
            restricted_root: Some(root),
        }
    }

    #[test]
    fn denies_when_policy_disabled() {
        let dir = tempfile::tempdir().unwrap();
        let policy = test_policy(dir.path().to_path_buf(), false);
        let resp = handle_fs_request(
            &pb::FsRequest {
                request_id: "1".into(),
                op: pb::fs_request::Op::ListDir as i32,
                path: String::new(),
                ..Default::default()
            },
            &policy,
        );
        assert!(!resp.ok);
        assert_eq!(resp.error, "remote_files_disabled");
    }

    #[test]
    fn supports_crud_chunked_transfer_and_blocks_escape_and_root_delete() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().to_path_buf();
        let policy = test_policy(root.clone(), true);

        // Escape attempt blocked
        let esc = handle_fs_request(
            &pb::FsRequest {
                request_id: "esc".into(),
                op: pb::fs_request::Op::ListDir as i32,
                path: root.join("..").to_string_lossy().into_owned(),
                ..Default::default()
            },
            &policy,
        );
        assert!(!esc.ok);
        assert_eq!(esc.error, "path_outside_root");

        // Root delete blocked
        let root_del = handle_fs_request(
            &pb::FsRequest {
                request_id: "rdel".into(),
                op: pb::fs_request::Op::Delete as i32,
                path: root.to_string_lossy().into_owned(),
                ..Default::default()
            },
            &policy,
        );
        assert!(!root_del.ok);
        assert_eq!(root_del.error, "protected_path");

        // Mkdir + chunked write + chunked read + rename + list + delete
        let sub = root.join("notes");
        let mk = handle_fs_request(
            &pb::FsRequest {
                request_id: "mk".into(),
                op: pb::fs_request::Op::Mkdir as i32,
                path: sub.to_string_lossy().into_owned(),
                ..Default::default()
            },
            &policy,
        );
        assert!(mk.ok);

        let file_a = sub.join("hello.txt");
        let w1 = handle_fs_request(
            &pb::FsRequest {
                request_id: "w1".into(),
                op: pb::fs_request::Op::WriteChunk as i32,
                path: file_a.to_string_lossy().into_owned(),
                offset: 0,
                data: b"hello ".to_vec(),
                truncate: true,
                ..Default::default()
            },
            &policy,
        );
        assert!(w1.ok);
        let w2 = handle_fs_request(
            &pb::FsRequest {
                request_id: "w2".into(),
                op: pb::fs_request::Op::WriteChunk as i32,
                path: file_a.to_string_lossy().into_owned(),
                offset: 6,
                data: b"tally".to_vec(),
                truncate: false,
                ..Default::default()
            },
            &policy,
        );
        assert!(w2.ok);
        assert_eq!(w2.total_size, 11);

        let r1 = handle_fs_request(
            &pb::FsRequest {
                request_id: "r1".into(),
                op: pb::fs_request::Op::ReadChunk as i32,
                path: file_a.to_string_lossy().into_owned(),
                offset: 0,
                length: 5,
                ..Default::default()
            },
            &policy,
        );
        assert!(r1.ok);
        assert!(!r1.eof);
        assert_eq!(r1.data, b"hello");

        let r2 = handle_fs_request(
            &pb::FsRequest {
                request_id: "r2".into(),
                op: pb::fs_request::Op::ReadChunk as i32,
                path: file_a.to_string_lossy().into_owned(),
                offset: 5,
                length: 32,
                ..Default::default()
            },
            &policy,
        );
        assert!(r2.ok);
        assert!(r2.eof);
        assert_eq!(r2.data, b" tally");

        let file_b = sub.join("renamed.txt");
        let ren = handle_fs_request(
            &pb::FsRequest {
                request_id: "ren".into(),
                op: pb::fs_request::Op::Rename as i32,
                path: file_a.to_string_lossy().into_owned(),
                dest_path: file_b.to_string_lossy().into_owned(),
                ..Default::default()
            },
            &policy,
        );
        assert!(ren.ok);

        let list = handle_fs_request(
            &pb::FsRequest {
                request_id: "ls".into(),
                op: pb::fs_request::Op::ListDir as i32,
                path: sub.to_string_lossy().into_owned(),
                ..Default::default()
            },
            &policy,
        );
        assert!(list.ok);
        assert_eq!(list.entries.len(), 1);
        assert_eq!(list.entries[0].name, "renamed.txt");

        let del = handle_fs_request(
            &pb::FsRequest {
                request_id: "del".into(),
                op: pb::fs_request::Op::Delete as i32,
                path: file_b.to_string_lossy().into_owned(),
                ..Default::default()
            },
            &policy,
        );
        assert!(del.ok);
        assert!(!file_b.exists());
    }
}
