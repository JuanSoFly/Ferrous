use std::io::{self, Write};
use unrar_rs::Limits;

/// Maximum decompressed bytes allowed for a single archive image/cover entry (64 MiB).
pub(crate) const MAX_ARCHIVE_IMAGE_BYTES: u64 = 64 * 1024 * 1024;

/// Cap on upfront `Vec::with_capacity` from untrusted archive headers (8 MiB).
pub(crate) const MAX_INITIAL_CAPACITY_BYTES: usize = 8 * 1024 * 1024;

/// Mobile-safe upper bound for RAR LZ dictionary and PPMd arena allocations (32 MiB).
/// Covers standard RAR4 (4 MiB) and RAR5 (32 MiB) defaults while preventing
/// crafted archives from triggering 256 MiB OOM allocations on mobile devices.
const MAX_MOBILE_RAR_DICT_BYTES: u64 = 32 * 1024 * 1024;
const MAX_MOBILE_RAR_PPMD_ARENA_BYTES: u64 = 32 * 1024 * 1024;

/// Writer adapter that appends into a `Vec<u8>` up to a hard byte ceiling.
pub(crate) struct BoundedWriter<'a> {
    buf: &'a mut Vec<u8>,
    limit: usize,
}

impl<'a> BoundedWriter<'a> {
    pub(crate) fn new(buf: &'a mut Vec<u8>, limit: usize) -> Self {
        Self { buf, limit }
    }
}

impl Write for BoundedWriter<'_> {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        let new_len = self.buf.len().checked_add(data.len()).ok_or_else(|| {
            io::Error::new(io::ErrorKind::InvalidData, "Archive entry size overflow")
        })?;
        if new_len > self.limit {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                format!(
                    "Archive entry exceeds maximum allowed size of {} bytes",
                    self.limit
                ),
            ));
        }
        self.buf.extend_from_slice(data);
        Ok(data.len())
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

/// Returns `true` if `path` is a directory entry or a macOS archive metadata artifact
/// (`__MACOSX/...` or an AppleDouble resource fork `._*`).
pub(crate) fn is_ignored_archive_entry(path: &str) -> bool {
    if path.is_empty() || path.ends_with('/') || path.ends_with('\\') {
        return true;
    }
    let normalized = path.replace('\\', "/");
    if normalized
        .split('/')
        .any(|seg| seg.eq_ignore_ascii_case("__MACOSX"))
    {
        return true;
    }
    let file_name = normalized.rsplit('/').next().unwrap_or("");
    file_name.starts_with("._")
}

/// Returns mobile-safe `unrar_rs::Limits` constraining dictionary, PPMd arena,
/// and per-member sizes before decompression allocates buffers.
pub(crate) fn mobile_rar_limits() -> Limits {
    Limits {
        max_data_segment: MAX_ARCHIVE_IMAGE_BYTES,
        max_unpacked_size: MAX_ARCHIVE_IMAGE_BYTES,
        max_dict_size: MAX_MOBILE_RAR_DICT_BYTES,
        max_ppmd_arena_size: MAX_MOBILE_RAR_PPMD_ARENA_BYTES,
        ..Limits::default()
    }
}

fn push_percent_encoded_segment(out: &mut String, segment: &str) {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    for &b in segment.as_bytes() {
        let is_unreserved =
            b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~');
        if is_unreserved {
            out.push(b as char);
        } else {
            out.push('%');
            out.push(HEX[(b >> 4) as usize] as char);
            out.push(HEX[(b & 0x0F) as usize] as char);
        }
    }
}

fn is_windows_drive_segment(seg: &str) -> bool {
    let bytes = seg.as_bytes();
    bytes.len() == 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':'
}

/// Converts a local filesystem path (POSIX, Windows drive, or UNC) into a
/// properly percent-encoded RFC 8089 `file:///` URI.
///
/// - POSIX `/tmp/a #1.png` -> `file:///tmp/a%20%231.png`
/// - Windows `C:\dir\a #1.png` -> `file:///C:/dir/a%20%231.png`
/// - Windows UNC `\\host\share\a.png` -> `file://host/share/a.png`
pub(crate) fn path_to_file_uri(path: &str) -> String {
    let normalized = path.replace('\\', "/");

    // Windows UNC path: //host/share/...
    if let Some(rest) = normalized.strip_prefix("//") {
        if !rest.is_empty() && !rest.starts_with('/') {
            let mut out = String::with_capacity(normalized.len() + 16);
            out.push_str("file://");
            for (idx, seg) in rest.split('/').enumerate() {
                if idx > 0 {
                    out.push('/');
                }
                push_percent_encoded_segment(&mut out, seg);
            }
            return out;
        }
    }

    let trimmed = normalized.trim_start_matches('/');
    let mut out = String::with_capacity(trimmed.len() + 16);
    out.push_str("file:///");

    for (idx, seg) in trimmed.split('/').enumerate() {
        if idx > 0 {
            out.push('/');
        }
        if idx == 0 && is_windows_drive_segment(seg) {
            out.push_str(seg);
        } else {
            push_percent_encoded_segment(&mut out, seg);
        }
    }

    out
}
