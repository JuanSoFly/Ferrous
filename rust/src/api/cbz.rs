use crate::archive_utils::{
    is_ignored_archive_entry, mobile_rar_limits, BoundedWriter, MAX_ARCHIVE_IMAGE_BYTES,
    MAX_INITIAL_CAPACITY_BYTES,
};
use crate::timed;
use anyhow::{anyhow, Context, Result};
use image::GenericImageView;
use lru::LruCache;
use std::collections::HashMap;
use std::fs::File;
use std::io::{BufReader, Cursor, Read, Seek, SeekFrom};
use std::num::NonZeroUsize;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::SystemTime;
use unrar_rs::{CompressionMethod as RarCompressionMethod, RarArchive};
use zip::ZipArchive;

/// Threshold at which idle entries in `ARCHIVE_LOCKS` are swept.
const ARCHIVE_LOCKS_PRUNE_THRESHOLD: usize = 16;
/// Maximum number of open CBZ/CBR archives kept in the in-memory LRU pool.
const CBZ_ARCHIVE_POOL_CAPACITY: usize = 3;
/// Maximum compressed bytes retained per solid RAR archive (~50-80 comic pages).
const SOLID_RAR_CACHE_MAX_BYTES: usize = 24 * 1024 * 1024;
/// Maximum decoded pixel count allowed per comic page (50 MP -> <= 200 MiB RGBA).
const MAX_DECODED_IMAGE_PIXELS: u64 = 50_000_000;
/// Maximum internal buffer size `jpeg_decoder` may allocate for a single decode (200 MiB).
const MAX_JPEG_DECODING_BUFFER_BYTES: usize = 200 * 1024 * 1024;
/// Maximum heap allocation `image` crate decoders may make for non-JPEG pages (200 MiB).
const MAX_NON_JPEG_ALLOC_BYTES: u64 = 200 * 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct FileStamp {
    len: u64,
    modified: Option<SystemTime>,
}

impl FileStamp {
    fn from_path(path: &str) -> Result<Self> {
        let meta = std::fs::metadata(path)
            .with_context(|| format!("Failed to stat archive file: {path}"))?;
        Ok(Self {
            len: meta.len(),
            modified: meta.modified().ok(),
        })
    }
}

#[derive(Debug, Clone)]
struct ZipEntryMeta {
    zip_index: usize,
    size: u64,
    /// Offset in file for direct seek+read when `CompressionMethod::Stored` and unencrypted.
    data_start: Option<u64>,
}

#[derive(Debug, Clone)]
struct RarEntryMeta {
    member_index: usize,
    unpacked_size: Option<u64>,
    /// Direct `(data_offset, data_size)` in volume 0 for unencrypted single-segment `Store` members.
    direct_store: Option<(u64, u64)>,
}

/// Bounded LRU cache of compressed image bytes for solid RAR streams.
pub(crate) struct SolidRarByteCache {
    entries: LruCache<usize, Vec<u8>>,
    cached_bytes: usize,
    max_bytes: usize,
}

impl SolidRarByteCache {
    pub(crate) fn new(max_bytes: usize) -> Self {
        Self {
            entries: LruCache::unbounded(),
            cached_bytes: 0,
            max_bytes,
        }
    }

    pub(crate) fn get(&mut self, page_idx: usize) -> Option<&Vec<u8>> {
        self.entries.get(&page_idx)
    }

    #[cfg(test)]
    pub(crate) fn cached_bytes(&self) -> usize {
        self.cached_bytes
    }

    #[cfg(test)]
    pub(crate) fn len(&self) -> usize {
        self.entries.len()
    }

    pub(crate) fn insert(&mut self, page_idx: usize, bytes: Vec<u8>, protect_page: usize) {
        let entry_len = bytes.len();
        if entry_len > self.max_bytes {
            return;
        }
        if let Some(prev) = self.entries.put(page_idx, bytes) {
            self.cached_bytes = self.cached_bytes.saturating_sub(prev.len());
        }
        self.cached_bytes = self.cached_bytes.saturating_add(entry_len);

        while self.cached_bytes > self.max_bytes {
            let victim = self
                .entries
                .iter()
                .rev()
                .find(|(&k, _)| k != page_idx && k != protect_page)
                .map(|(&k, _)| k);
            let Some(victim_key) = victim else {
                break;
            };
            if let Some(evicted) = self.entries.pop(&victim_key) {
                self.cached_bytes = self.cached_bytes.saturating_sub(evicted.len());
            }
        }
    }
}

struct SolidRarState {
    archive: RarArchive,
    byte_cache: SolidRarByteCache,
    next_rar_index: usize,
}

impl SolidRarState {
    fn new(archive: RarArchive) -> Self {
        Self {
            archive,
            byte_cache: SolidRarByteCache::new(SOLID_RAR_CACHE_MAX_BYTES),
            next_rar_index: 0,
        }
    }

    fn insert_cached_page(&mut self, page_idx: usize, bytes: Vec<u8>, protect_page: usize) {
        self.byte_cache.insert(page_idx, bytes, protect_page);
    }

    fn reset_stream(&mut self) {
        self.archive.reset_solid_state();
        self.next_rar_index = 0;
    }
}

enum ArchiveBackend {
    Zip {
        metas: Vec<ZipEntryMeta>,
        name_to_page: HashMap<String, usize>,
        archive: Mutex<ZipArchive<BufReader<File>>>,
        direct_reader: Option<Mutex<File>>,
    },
    RarNonSolid {
        metas: Vec<RarEntryMeta>,
        name_to_page: HashMap<String, usize>,
        archive: Mutex<RarArchive>,
        direct_reader: Option<Mutex<File>>,
    },
    RarSolid {
        metas: Vec<RarEntryMeta>,
        name_to_page: HashMap<String, usize>,
        member_to_page: HashMap<usize, usize>,
        state: Mutex<SolidRarState>,
    },
}

struct PooledCbzArchive {
    stamp: FileStamp,
    entries: Arc<Vec<String>>,
    backend: ArchiveBackend,
}

static CBZ_ARCHIVE_POOL: OnceLock<Mutex<LruCache<String, Arc<PooledCbzArchive>>>> = OnceLock::new();
pub(crate) static ARCHIVE_LOCKS: OnceLock<Mutex<HashMap<String, Arc<Mutex<()>>>>> =
    OnceLock::new();

fn get_archive_pool() -> &'static Mutex<LruCache<String, Arc<PooledCbzArchive>>> {
    CBZ_ARCHIVE_POOL.get_or_init(|| {
        Mutex::new(LruCache::new(
            NonZeroUsize::new(CBZ_ARCHIVE_POOL_CAPACITY)
                .expect("CBZ archive pool capacity must be non-zero"),
        ))
    })
}

pub(crate) fn get_archive_lock(path: &str) -> Arc<Mutex<()>> {
    let map = ARCHIVE_LOCKS.get_or_init(|| Mutex::new(HashMap::new()));
    let mut lock = match map.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    };
    lock.entry(path.to_string())
        .or_insert_with(|| Arc::new(Mutex::new(())))
        .clone()
}

pub(crate) fn prune_archive_locks(evicted_path: Option<&str>, active_path: &str) {
    let Some(map) = ARCHIVE_LOCKS.get() else {
        return;
    };
    let mut locks = match map.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    };
    if let Some(evicted) = evicted_path {
        if evicted != active_path
            && locks
                .get(evicted)
                .is_some_and(|arc| Arc::strong_count(arc) == 1)
        {
            locks.remove(evicted);
        }
    }
    if locks.len() > ARCHIVE_LOCKS_PRUNE_THRESHOLD {
        locks.retain(|k, arc| k == active_path || Arc::strong_count(arc) > 1);
    }
}

fn is_rar_file(path: &str) -> bool {
    if let Ok(mut file) = File::open(path) {
        let mut magic = [0u8; 4];
        if file.read_exact(&mut magic).is_ok() {
            return &magic == b"Rar!";
        }
    }
    false
}

/// Check if a filename is a supported image format
pub(crate) fn is_image_file(name: &str) -> bool {
    let lower = name.to_lowercase();
    lower.ends_with(".jpg")
        || lower.ends_with(".jpeg")
        || lower.ends_with(".png")
        || lower.ends_with(".gif")
        || lower.ends_with(".webp")
}

fn build_name_lookup(entries: &[String]) -> HashMap<String, usize> {
    let mut map = HashMap::with_capacity(entries.len() * 2);
    for (idx, name) in entries.iter().enumerate() {
        map.entry(name.clone()).or_insert(idx);
        if name.contains('\\') {
            map.entry(name.replace('\\', "/")).or_insert(idx);
        }
        if name.contains('/') {
            map.entry(name.replace('/', "\\")).or_insert(idx);
        }
    }
    map
}

fn resolve_page_index_by_name(name_to_page: &HashMap<String, usize>, target: &str) -> Option<usize> {
    if let Some(&idx) = name_to_page.get(target) {
        return Some(idx);
    }
    if target.contains('\\') {
        if let Some(&idx) = name_to_page.get(&target.replace('\\', "/")) {
            return Some(idx);
        }
    }
    if target.contains('/') {
        if let Some(&idx) = name_to_page.get(&target.replace('/', "\\")) {
            return Some(idx);
        }
    }
    None
}

fn open_zip_pooled(path: &str, stamp: FileStamp) -> Result<PooledCbzArchive> {
    let file = File::open(path).with_context(|| format!("Failed to open file: {path}"))?;
    let reader = BufReader::new(file);
    let mut archive = ZipArchive::new(reader).with_context(|| "Failed to read ZIP archive")?;

    let mut indexed_entries: Vec<(String, ZipEntryMeta)> = Vec::new();
    let mut has_stored = false;

    for i in 0..archive.len() {
        let Ok(entry) = archive.by_index(i) else {
            continue;
        };
        let name = entry.name().to_string();
        if entry.is_dir() || is_ignored_archive_entry(&name) || !is_image_file(&name) {
            continue;
        }
        let size = entry.size();
        let data_start = if entry.compression() == zip::CompressionMethod::Stored
            && !entry.encrypted()
            && entry.compressed_size() == size
        {
            has_stored = true;
            Some(entry.data_start())
        } else {
            None
        };
        indexed_entries.push((
            name,
            ZipEntryMeta {
                zip_index: i,
                size,
                data_start,
            },
        ));
    }

    // Preserve exact sorted order so saved `book.currentPage` indices never drift.
    indexed_entries.sort_by(|a, b| a.0.cmp(&b.0));

    let mut names = Vec::with_capacity(indexed_entries.len());
    let mut metas = Vec::with_capacity(indexed_entries.len());
    for (name, meta) in indexed_entries {
        names.push(name);
        metas.push(meta);
    }

    let name_to_page = build_name_lookup(&names);
    let direct_reader = if has_stored {
        File::open(path).ok().map(Mutex::new)
    } else {
        None
    };

    Ok(PooledCbzArchive {
        stamp,
        entries: Arc::new(names),
        backend: ArchiveBackend::Zip {
            metas,
            name_to_page,
            archive: Mutex::new(archive),
            direct_reader,
        },
    })
}

fn open_rar_pooled(path: &str, stamp: FileStamp) -> Result<PooledCbzArchive> {
    let file = File::open(path).with_context(|| format!("Failed to open file: {path}"))?;
    let reader = BufReader::new(file);
    let mut archive = RarArchive::open(reader).with_context(|| "Failed to read RAR archive")?;
    archive.set_limits(mobile_rar_limits());

    let is_solid = archive.is_solid();
    let mut indexed_entries: Vec<(String, RarEntryMeta)> = Vec::new();
    let mut has_direct_store = false;

    for (member_index, entry) in archive.entries().enumerate() {
        if entry.is_directory || is_ignored_archive_entry(&entry.name) || !is_image_file(&entry.name)
        {
            continue;
        }

        let direct_store = if !is_solid
            && archive.member_compression(member_index) == Some(RarCompressionMethod::Store)
            && !archive.member_is_encrypted(member_index)
        {
            archive.member_segments(member_index).and_then(|segments| {
                if segments.len() == 1 && segments[0].volume_index == 0 {
                    let seg = &segments[0];
                    let matches_unpacked = match entry.unpacked_size {
                        Some(unpacked) => unpacked == seg.data_size,
                        None => true,
                    };
                    if matches_unpacked && seg.data_size > 0 {
                        has_direct_store = true;
                        Some((seg.data_offset, seg.data_size))
                    } else {
                        None
                    }
                } else {
                    None
                }
            })
        } else {
            None
        };

        indexed_entries.push((
            entry.name.clone(),
            RarEntryMeta {
                member_index,
                unpacked_size: entry.unpacked_size,
                direct_store,
            },
        ));
    }

    indexed_entries.sort_by(|a, b| a.0.cmp(&b.0));

    let mut names = Vec::with_capacity(indexed_entries.len());
    let mut metas = Vec::with_capacity(indexed_entries.len());
    for (name, meta) in indexed_entries {
        names.push(name);
        metas.push(meta);
    }

    let name_to_page = build_name_lookup(&names);

    let backend = if is_solid {
        let mut member_to_page = HashMap::with_capacity(metas.len());
        for (page_idx, meta) in metas.iter().enumerate() {
            member_to_page.insert(meta.member_index, page_idx);
        }
        ArchiveBackend::RarSolid {
            metas,
            name_to_page,
            member_to_page,
            state: Mutex::new(SolidRarState::new(archive)),
        }
    } else {
        let direct_reader = if has_direct_store {
            File::open(path).ok().map(Mutex::new)
        } else {
            None
        };
        ArchiveBackend::RarNonSolid {
            metas,
            name_to_page,
            archive: Mutex::new(archive),
            direct_reader,
        }
    };

    Ok(PooledCbzArchive {
        stamp,
        entries: Arc::new(names),
        backend,
    })
}

fn open_pooled_archive(path: &str, stamp: FileStamp) -> Result<PooledCbzArchive> {
    if is_rar_file(path) {
        if let Ok(rar) = open_rar_pooled(path, stamp) {
            return Ok(rar);
        }
    }

    match open_zip_pooled(path, stamp) {
        Ok(zip) => Ok(zip),
        Err(zip_err) => open_rar_pooled(path, stamp)
            .with_context(|| format!("Failed to read archive as ZIP ({zip_err}) or RAR")),
    }
}

fn get_or_open_archive(path: &str) -> Result<Arc<PooledCbzArchive>> {
    let stamp = FileStamp::from_path(path)?;

    {
        let pool = get_archive_pool();
        let mut cache = match pool.lock() {
            Ok(g) => g,
            Err(p) => p.into_inner(),
        };
        if let Some(existing) = cache.get(path) {
            if existing.stamp == stamp {
                return Ok(existing.clone());
            }
            cache.pop(path);
        }
    }

    let archive_lock = get_archive_lock(path);
    let _guard = match archive_lock.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    };

    // Double-check pool after acquiring per-path open lock.
    {
        let pool = get_archive_pool();
        let mut cache = match pool.lock() {
            Ok(g) => g,
            Err(p) => p.into_inner(),
        };
        if let Some(existing) = cache.get(path) {
            if existing.stamp == stamp {
                return Ok(existing.clone());
            }
            cache.pop(path);
        }
    }

    let opened = Arc::new(open_pooled_archive(path, stamp)?);
    let evicted_path = {
        let pool = get_archive_pool();
        let mut cache = match pool.lock() {
            Ok(g) => g,
            Err(p) => p.into_inner(),
        };
        cache
            .push(path.to_string(), opened.clone())
            .map(|(evicted_key, _)| evicted_key)
    };
    prune_archive_locks(evicted_path.as_deref(), path);
    Ok(opened)
}

fn read_direct_slice(file_mutex: &Mutex<File>, offset: u64, size: u64, entry_name: &str) -> Result<Vec<u8>> {
    if size > MAX_ARCHIVE_IMAGE_BYTES {
        return Err(anyhow!(
            "Archive entry '{entry_name}' exceeds maximum allowed size ({size} > {MAX_ARCHIVE_IMAGE_BYTES} bytes)"
        ));
    }
    let byte_len = usize::try_from(size)
        .map_err(|_| anyhow!("Archive entry '{entry_name}' size overflows addressable memory"))?;
    let mut file = match file_mutex.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    };
    file.seek(SeekFrom::Start(offset))
        .with_context(|| format!("Failed to seek to stored entry '{entry_name}'"))?;
    let mut buffer = vec![0u8; byte_len];
    file.read_exact(&mut buffer)
        .with_context(|| format!("Failed to read stored entry '{entry_name}'"))?;
    Ok(buffer)
}

fn extract_rar_member_bounded(
    archive: &mut RarArchive,
    member_index: usize,
    expected_size: Option<u64>,
    entry_name: &str,
) -> Result<Vec<u8>> {
    if let Some(size) = expected_size {
        if size > MAX_ARCHIVE_IMAGE_BYTES {
            return Err(anyhow!(
                "RAR entry '{entry_name}' exceeds maximum allowed size ({size} > {MAX_ARCHIVE_IMAGE_BYTES} bytes)"
            ));
        }
    }

    let entry = archive
        .by_index(member_index)
        .with_context(|| format!("Failed to access member at index {member_index} ({entry_name})"))?;

    let initial_cap = expected_size
        .and_then(|size| usize::try_from(size).ok())
        .unwrap_or(0)
        .min(MAX_INITIAL_CAPACITY_BYTES);
    let mut buffer = Vec::with_capacity(initial_cap);
    let max_bytes = usize::try_from(MAX_ARCHIVE_IMAGE_BYTES).unwrap_or(usize::MAX);
    let mut bounded = BoundedWriter::new(&mut buffer, max_bytes);
    entry
        .copy_to(&mut bounded)
        .with_context(|| format!("Failed to decompress RAR entry: {entry_name}"))?;

    if let Some(expected) = expected_size {
        if expected > 0 && buffer.len() as u64 != expected {
            return Err(anyhow!(
                "Decompressed byte size mismatch for '{entry_name}': got {} bytes, expected {expected} bytes",
                buffer.len()
            ));
        }
    }

    Ok(buffer)
}

impl PooledCbzArchive {
    fn page_index_by_name(&self, entry_name: &str) -> Option<usize> {
        match &self.backend {
            ArchiveBackend::Zip { name_to_page, .. }
            | ArchiveBackend::RarNonSolid { name_to_page, .. }
            | ArchiveBackend::RarSolid { name_to_page, .. } => {
                resolve_page_index_by_name(name_to_page, entry_name)
            }
        }
    }

    fn read_page_bytes(&self, page_idx: usize) -> Result<Vec<u8>> {
        if self.entries.is_empty() {
            return Err(anyhow!("Archive contains no supported images"));
        }
        if page_idx >= self.entries.len() {
            return Err(anyhow!(
                "Page index {page_idx} out of range (0-{})",
                self.entries.len() - 1
            ));
        }
        let entry_name = &self.entries[page_idx];

        let buffer = match &self.backend {
            ArchiveBackend::Zip {
                metas,
                archive,
                direct_reader,
                ..
            } => {
                let meta = &metas[page_idx];
                if meta.size > MAX_ARCHIVE_IMAGE_BYTES {
                    return Err(anyhow!(
                        "ZIP entry '{entry_name}' exceeds maximum allowed size ({} > {MAX_ARCHIVE_IMAGE_BYTES} bytes)",
                        meta.size
                    ));
                }

                if let (Some(offset), Some(reader_mutex)) = (meta.data_start, direct_reader.as_ref())
                {
                    read_direct_slice(reader_mutex, offset, meta.size, entry_name)?
                } else {
                    let mut guard = match archive.lock() {
                        Ok(g) => g,
                        Err(p) => p.into_inner(),
                    };
                    let entry = guard
                        .by_index(meta.zip_index)
                        .with_context(|| format!("Failed to read ZIP entry: {entry_name}"))?;
                    let initial_cap = usize::try_from(entry.size())
                        .unwrap_or(MAX_INITIAL_CAPACITY_BYTES)
                        .min(MAX_INITIAL_CAPACITY_BYTES);
                    let mut buf = Vec::with_capacity(initial_cap);
                    entry
                        .take(MAX_ARCHIVE_IMAGE_BYTES + 1)
                        .read_to_end(&mut buf)
                        .with_context(|| format!("Failed to read ZIP entry data: {entry_name}"))?;
                    if buf.len() as u64 > MAX_ARCHIVE_IMAGE_BYTES {
                        return Err(anyhow!(
                            "ZIP entry '{entry_name}' exceeded maximum allowed decompressed size ({MAX_ARCHIVE_IMAGE_BYTES} bytes)"
                        ));
                    }
                    buf
                }
            }
            ArchiveBackend::RarNonSolid {
                metas,
                archive,
                direct_reader,
                ..
            } => {
                let meta = &metas[page_idx];
                if let (Some((offset, size)), Some(reader_mutex)) =
                    (meta.direct_store, direct_reader.as_ref())
                {
                    read_direct_slice(reader_mutex, offset, size, entry_name)?
                } else {
                    let mut guard = match archive.lock() {
                        Ok(g) => g,
                        Err(p) => p.into_inner(),
                    };
                    extract_rar_member_bounded(
                        &mut guard,
                        meta.member_index,
                        meta.unpacked_size,
                        entry_name,
                    )?
                }
            }
            ArchiveBackend::RarSolid {
                metas,
                member_to_page,
                state,
                ..
            } => {
                let target_member = metas[page_idx].member_index;
                let mut guard = match state.lock() {
                    Ok(g) => g,
                    Err(p) => p.into_inner(),
                };

                if let Some(cached) = guard.byte_cache.get(page_idx) {
                    return Ok(cached.clone());
                }

                if target_member < guard.next_rar_index {
                    guard.reset_stream();
                }

                let mut result_bytes: Option<Vec<u8>> = None;
                let start_member = guard.next_rar_index;

                for m in start_member..=target_member {
                    if let Some(&m_page_idx) = member_to_page.get(&m) {
                        let m_meta = &metas[m_page_idx];
                        let m_name = &self.entries[m_page_idx];
                        let extracted = match extract_rar_member_bounded(
                            &mut guard.archive,
                            m,
                            m_meta.unpacked_size,
                            m_name,
                        ) {
                            Ok(buf) => buf,
                            Err(err) => {
                                guard.reset_stream();
                                return Err(err);
                            }
                        };
                        guard.next_rar_index = m + 1;

                        if m == target_member {
                            guard.insert_cached_page(m_page_idx, extracted.clone(), page_idx);
                            result_bytes = Some(extracted);
                        } else {
                            guard.insert_cached_page(m_page_idx, extracted, page_idx);
                        }
                    } else {
                        let skip_res = guard.archive.by_index(m).and_then(|e| e.skip());
                        if let Err(err) = skip_res {
                            guard.reset_stream();
                            return Err(err).with_context(|| {
                                format!("Failed to skip non-image solid RAR member {m}")
                            });
                        }
                        guard.next_rar_index = m + 1;
                    }
                }

                result_bytes.ok_or_else(|| {
                    anyhow!("Failed to extract solid RAR page {page_idx} ('{entry_name}')")
                })?
            }
        };

        if buffer.is_empty() {
            return Err(anyhow!(
                "Empty image data extracted for entry: {entry_name}"
            ));
        }

        Ok(buffer)
    }
}

fn compute_scaled_height(orig_w: u32, orig_h: u32, target_w: u32) -> u32 {
    ((f64::from(orig_h) * f64::from(target_w) / f64::from(orig_w))
        .round()
        .max(1.0)) as u32
}

/// Header-only image dimension inspection (zero pixel decoding).
/// Enforces `orig_w * orig_h <= MAX_DECODED_IMAGE_PIXELS` before passing raw bytes to Flutter.
pub(crate) fn inspect_image_dimensions(buffer: &[u8]) -> Result<(u32, u32)> {
    if buffer.is_empty() {
        return Err(anyhow!("Cannot inspect empty image buffer"));
    }

    let (orig_w, orig_h) = if buffer.len() >= 2 && buffer[0] == 0xFF && buffer[1] == 0xD8 {
        let mut decoder = jpeg_decoder::Decoder::new(buffer);
        decoder.set_max_decoding_buffer_size(MAX_JPEG_DECODING_BUFFER_BYTES);
        decoder
            .read_info()
            .with_context(|| "Failed to read JPEG metadata")?;
        let info = decoder
            .info()
            .ok_or_else(|| anyhow!("Failed to read JPEG metadata"))?;
        (u32::from(info.width), u32::from(info.height))
    } else {
        image::ImageReader::new(Cursor::new(buffer))
            .with_guessed_format()
            .with_context(|| "Failed to identify non-JPEG image format")?
            .into_dimensions()
            .with_context(|| "Failed to read non-JPEG image dimensions")?
    };

    if orig_w == 0 || orig_h == 0 {
        return Err(anyhow!("Invalid image dimensions: {orig_w}x{orig_h}"));
    }

    let total_pixels = u64::from(orig_w)
        .checked_mul(u64::from(orig_h))
        .ok_or_else(|| anyhow!("Image dimensions overflow pixel count"))?;
    if total_pixels > MAX_DECODED_IMAGE_PIXELS {
        return Err(anyhow!(
            "Image dimensions {orig_w}x{orig_h} ({total_pixels} pixels) exceed maximum allowed {MAX_DECODED_IMAGE_PIXELS} pixels"
        ));
    }

    Ok((orig_w, orig_h))
}

pub(crate) fn decode_and_process_image(buffer: &[u8], max_width: Option<i32>) -> Result<CbzPageData> {
    if buffer.is_empty() {
        return Err(anyhow!("Cannot decode empty image buffer"));
    }

    let target_max_width: Option<u32> = max_width.filter(|&w| w > 0).map(|w| w as u32);

    // Direct JPEG bypass: avoid zune-jpeg entirely by using jpeg-decoder
    if buffer.len() >= 2 && buffer[0] == 0xFF && buffer[1] == 0xD8 {
        let mut decoder = jpeg_decoder::Decoder::new(buffer);
        decoder.set_max_decoding_buffer_size(MAX_JPEG_DECODING_BUFFER_BYTES);
        decoder
            .read_info()
            .with_context(|| "Failed to read JPEG metadata")?;
        let orig_info = decoder
            .info()
            .ok_or_else(|| anyhow!("Failed to read JPEG metadata"))?;
        if orig_info.width == 0 || orig_info.height == 0 {
            return Err(anyhow!(
                "Invalid JPEG dimensions: {}x{}",
                orig_info.width,
                orig_info.height
            ));
        }

        let mut expected_w = u64::from(orig_info.width);
        let mut expected_h = u64::from(orig_info.height);
        if let Some(mw) = target_max_width.filter(|&mw| u32::from(orig_info.width) > mw) {
            let req_w = mw.min(u32::from(u16::MAX)) as u16;
            // Fast IDCT downscaling when supported (baseline JPEGs); falls back to full decode + resize otherwise.
            // Pass `u16::MAX` as requested height so `choose_idct_size` selects strictly on width
            // (`scaled(65535, 4) == 32768 < u16::MAX`), preventing 1/8 downscale on ultra-wide thin strips.
            if let Ok((scaled_w, scaled_h)) = decoder.scale(req_w, u16::MAX) {
                expected_w = u64::from(scaled_w);
                expected_h = u64::from(scaled_h);
            }
        }

        let expected_pixels = expected_w
            .checked_mul(expected_h)
            .ok_or_else(|| anyhow!("JPEG dimensions overflow pixel count"))?;
        if expected_pixels > MAX_DECODED_IMAGE_PIXELS {
            return Err(anyhow!(
                "JPEG dimensions {expected_w}x{expected_h} ({expected_pixels} pixels) exceed maximum allowed {MAX_DECODED_IMAGE_PIXELS} pixels"
            ));
        }

        let pixels = decoder.decode().with_context(|| "Failed to decode JPEG image")?;
        let info = decoder.info().ok_or_else(|| anyhow!("Failed to read JPEG metadata"))?;
        let decoded_w = u32::from(info.width);
        let decoded_h = u32::from(info.height);
        if decoded_w == 0 || decoded_h == 0 {
            return Err(anyhow!(
                "Invalid decoded JPEG dimensions: {decoded_w}x{decoded_h}"
            ));
        }

        let decoded_pixels = u64::from(decoded_w)
            .checked_mul(u64::from(decoded_h))
            .ok_or_else(|| anyhow!("Decoded JPEG dimensions overflow pixel count"))?;
        if decoded_pixels > MAX_DECODED_IMAGE_PIXELS {
            return Err(anyhow!(
                "Decoded JPEG dimensions {decoded_w}x{decoded_h} ({decoded_pixels} pixels) exceed maximum allowed {MAX_DECODED_IMAGE_PIXELS} pixels"
            ));
        }

        let rgba_capacity = (decoded_w as usize)
            .checked_mul(decoded_h as usize)
            .and_then(|px| px.checked_mul(4))
            .ok_or_else(|| anyhow!("JPEG dimensions overflow RGBA buffer size"))?;

        let rgba_bytes = match info.pixel_format {
            jpeg_decoder::PixelFormat::RGB24 => {
                let mut rgba = Vec::with_capacity(rgba_capacity);
                for &[r, g, b] in pixels.as_chunks::<3>().0 {
                    rgba.extend_from_slice(&[r, g, b, 255]);
                }
                rgba
            }
            jpeg_decoder::PixelFormat::L8 => {
                let mut rgba = Vec::with_capacity(rgba_capacity);
                for &l in &pixels {
                    rgba.extend_from_slice(&[l, l, l, 255]);
                }
                rgba
            }
            jpeg_decoder::PixelFormat::L16 => {
                let mut rgba = Vec::with_capacity(rgba_capacity);
                for &[l, _] in pixels.as_chunks::<2>().0 {
                    rgba.extend_from_slice(&[l, l, l, 255]);
                }
                rgba
            }
            jpeg_decoder::PixelFormat::CMYK32 => {
                let mut rgba = Vec::with_capacity(rgba_capacity);
                for &[c, m, y, k] in pixels.as_chunks::<4>().0 {
                    let c = c as u32;
                    let m = m as u32;
                    let y = y as u32;
                    let k = k as u32;
                    let r = ((255 - c) * (255 - k) / 255) as u8;
                    let g = ((255 - m) * (255 - k) / 255) as u8;
                    let b = ((255 - y) * (255 - k) / 255) as u8;
                    rgba.extend_from_slice(&[r, g, b, 255]);
                }
                rgba
            }
        };

        if let Some(mw) = target_max_width.filter(|&mw| decoded_w > mw) {
            let target_h = compute_scaled_height(decoded_w, decoded_h, mw);
            let rgba_img = image::RgbaImage::from_raw(decoded_w, decoded_h, rgba_bytes)
                .ok_or_else(|| anyhow!("Decoded JPEG RGBA buffer size mismatch"))?;
            let resized = image::imageops::resize(
                &rgba_img,
                mw,
                target_h,
                image::imageops::FilterType::CatmullRom,
            );
            return Ok(CbzPageData {
                width: i32::try_from(resized.width()).context("Image width exceeds i32")?,
                height: i32::try_from(resized.height()).context("Image height exceeds i32")?,
                rgba_bytes: resized.into_raw(),
            });
        }

        return Ok(CbzPageData {
            width: i32::try_from(decoded_w).context("Image width exceeds i32")?,
            height: i32::try_from(decoded_h).context("Image height exceeds i32")?,
            rgba_bytes,
        });
    }

    // Fallback for non-JPEG formats (PNG, WebP, GIF, etc.) with bounded dimensions and allocation
    let _ = inspect_image_dimensions(buffer)?;

    let mut reader = image::ImageReader::new(Cursor::new(buffer))
        .with_guessed_format()
        .with_context(|| "Failed to identify non-JPEG image format")?;
    let mut img_limits = image::Limits::default();
    img_limits.max_alloc = Some(MAX_NON_JPEG_ALLOC_BYTES);
    reader.limits(img_limits);
    let img = reader
        .decode()
        .with_context(|| "Failed to decode non-JPEG image")?;
    let (orig_w, orig_h) = img.dimensions();
    if orig_w == 0 || orig_h == 0 {
        return Err(anyhow!("Invalid image dimensions: {orig_w}x{orig_h}"));
    }

    let rgba = if let Some(mw) = target_max_width.filter(|&mw| orig_w > mw) {
        let target_h = compute_scaled_height(orig_w, orig_h, mw);
        img.resize_exact(mw, target_h, image::imageops::FilterType::CatmullRom)
            .to_rgba8()
    } else {
        img.to_rgba8()
    };
    let (width, height) = rgba.dimensions();

    Ok(CbzPageData {
        width: i32::try_from(width).context("Image width exceeds i32")?,
        height: i32::try_from(height).context("Image height exceeds i32")?,
        rgba_bytes: rgba.into_raw(),
    })
}

/// Decoded RGBA page data (fallback path for images SkCodec cannot decode).
#[derive(Debug)]
pub struct CbzPageData {
    pub width: i32,
    pub height: i32,
    pub rgba_bytes: Vec<u8>,
}

/// Compressed raw image bytes and header-inspected original dimensions for native Flutter decoding.
#[derive(Debug)]
pub struct CbzRawPageData {
    pub bytes: Vec<u8>,
    pub orig_width: u32,
    pub orig_height: u32,
}

/// Evict a CBZ/CBR archive from the in-memory pool immediately, closing file handles
/// and freeing any solid RAR decoder state and compressed-entry cache.
#[flutter_rust_bridge::frb]
pub fn evict_cbz_archive(path: String) -> bool {
    let evicted = {
        let pool = get_archive_pool();
        let mut cache = match pool.lock() {
            Ok(g) => g,
            Err(p) => p.into_inner(),
        };
        cache.pop(&path).is_some()
    };
    prune_archive_locks(Some(&path), "");
    evicted
}

/// Get total number of image pages in a CBZ/CBR archive.
#[flutter_rust_bridge::frb]
pub fn get_cbz_page_count(path: String) -> Result<i32> {
    timed!("get_cbz_page_count", {
        let archive = get_or_open_archive(&path)?;
        Ok(archive.entries.len() as i32)
    })
}

/// Get list of page names (sorted) for chapter detection and reader initialization.
#[flutter_rust_bridge::frb]
#[hotpath::measure]
pub fn get_cbz_page_names(path: String) -> Result<Vec<String>> {
    timed!("get_cbz_page_names", {
        let archive = get_or_open_archive(&path)?;
        Ok((*archive.entries).clone())
    })
}

/// Extract compressed raw bytes for a single page by index with header-only dimension validation.
#[flutter_rust_bridge::frb]
#[hotpath::measure]
pub fn get_cbz_page_raw(path: String, index: i32) -> Result<CbzRawPageData> {
    timed!("get_cbz_page_raw", {
        let archive = get_or_open_archive(&path)?;
        if archive.entries.is_empty() {
            return Err(anyhow!("Archive contains no supported images"));
        }
        if index < 0 || index as usize >= archive.entries.len() {
            return Err(anyhow!(
                "Page index {index} out of range (0-{})",
                archive.entries.len() - 1
            ));
        }

        let bytes = archive.read_page_bytes(index as usize)?;
        let (orig_width, orig_height) = inspect_image_dimensions(&bytes)?;
        Ok(CbzRawPageData {
            bytes,
            orig_width,
            orig_height,
        })
    })
}

/// Extract and optionally resize a single page by entry name (fallback path).
#[flutter_rust_bridge::frb]
#[hotpath::measure]
pub fn get_cbz_page_by_name(
    path: String,
    entry_name: String,
    max_width: Option<i32>,
) -> Result<CbzPageData> {
    timed!("get_cbz_page_by_name", {
        let archive = get_or_open_archive(&path)?;
        let page_idx = archive
            .page_index_by_name(&entry_name)
            .ok_or_else(|| anyhow!("Entry '{entry_name}' not found in archive"))?;
        let buffer = archive.read_page_bytes(page_idx)?;
        decode_and_process_image(&buffer, max_width)
    })
}

/// Extract and optionally resize a single page by index (fallback path).
#[flutter_rust_bridge::frb]
#[hotpath::measure]
pub fn get_cbz_page(
    path: String,
    index: i32,
    max_width: Option<i32>,
) -> Result<CbzPageData> {
    timed!("get_cbz_page", {
        let archive = get_or_open_archive(&path)?;
        if archive.entries.is_empty() {
            return Err(anyhow!("Archive contains no supported images"));
        }
        if index < 0 || index as usize >= archive.entries.len() {
            return Err(anyhow!(
                "Page index {index} out of range (0-{})",
                archive.entries.len() - 1
            ));
        }

        let buffer = archive.read_page_bytes(index as usize)?;
        decode_and_process_image(&buffer, max_width)
    })
}
