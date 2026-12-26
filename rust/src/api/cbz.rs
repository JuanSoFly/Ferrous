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
use std::io::{BufReader, Cursor, Read};
use std::num::NonZeroUsize;
use std::sync::{Arc, Mutex, OnceLock};
use unrar_rs::RarArchive;
use zip::ZipArchive;

/// Threshold at which idle entries in `ARCHIVE_LOCKS` are swept.
const ARCHIVE_LOCKS_PRUNE_THRESHOLD: usize = 16;
/// Maximum decoded pixel count allowed per comic page (50 MP -> <= 200 MiB RGBA).
const MAX_DECODED_IMAGE_PIXELS: u64 = 50_000_000;
/// Maximum internal buffer size `jpeg_decoder` may allocate for a single decode (200 MiB).
const MAX_JPEG_DECODING_BUFFER_BYTES: usize = 200 * 1024 * 1024;
/// Maximum heap allocation `image` crate decoders may make for non-JPEG pages (200 MiB).
const MAX_NON_JPEG_ALLOC_BYTES: u64 = 200 * 1024 * 1024;

static CBZ_ENTRIES_CACHE: OnceLock<Mutex<LruCache<String, Arc<Vec<String>>>>> = OnceLock::new();
pub(crate) static ARCHIVE_LOCKS: OnceLock<Mutex<HashMap<String, Arc<Mutex<()>>>>> = OnceLock::new();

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

fn get_entries_cache() -> &'static Mutex<LruCache<String, Arc<Vec<String>>>> {
    CBZ_ENTRIES_CACHE.get_or_init(|| {
        Mutex::new(LruCache::new(NonZeroUsize::new(8).unwrap()))
    })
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
    lower.ends_with(".jpg") ||
    lower.ends_with(".jpeg") ||
    lower.ends_with(".png") ||
    lower.ends_with(".gif") ||
    lower.ends_with(".webp")
}

fn read_zip_image_entries(path: &str) -> Result<Vec<String>> {
    let file = File::open(path)
        .with_context(|| format!("Failed to open file: {}", path))?;
    let reader = BufReader::new(file);
    let mut archive = ZipArchive::new(reader)
        .with_context(|| "Failed to read ZIP archive")?;

    let mut entries: Vec<String> = (0..archive.len())
        .filter_map(|i| {
            let entry = archive.by_index(i).ok()?;
            let name = entry.name().to_string();
            if !entry.is_dir() && !is_ignored_archive_entry(&name) && is_image_file(&name) {
                Some(name)
            } else {
                None
            }
        })
        .collect();
    entries.sort();
    Ok(entries)
}

fn read_rar_image_entries(path: &str) -> Result<Vec<String>> {
    let file = File::open(path)
        .with_context(|| format!("Failed to open file: {}", path))?;
    let mut archive = RarArchive::open(file)
        .with_context(|| "Failed to read RAR archive")?;
    archive.set_limits(mobile_rar_limits());

    let mut entries: Vec<String> = archive
        .entries()
        .filter_map(|entry| {
            if entry.is_directory || is_ignored_archive_entry(&entry.name) {
                return None;
            }
            if is_image_file(&entry.name) {
                Some(entry.name.clone())
            } else {
                None
            }
        })
        .collect();
    entries.sort();
    Ok(entries)
}

fn get_archive_image_entries(path: &str) -> Result<Vec<String>> {
    let archive_lock = get_archive_lock(path);
    let _guard = match archive_lock.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    };

    if is_rar_file(path) {
        if let Ok(entries) = read_rar_image_entries(path) {
            return Ok(entries);
        }
    }

    match read_zip_image_entries(path) {
        Ok(entries) => Ok(entries),
        Err(zip_err) => {
            read_rar_image_entries(path)
                .with_context(|| format!("Failed to read archive as ZIP ({}) or RAR", zip_err))
        }
    }
}

fn get_cached_or_read_entries(path: &str) -> Result<Arc<Vec<String>>> {
    let cache = get_entries_cache();
    {
        let mut lock = match cache.lock() {
            Ok(g) => g,
            Err(p) => p.into_inner(),
        };
        if let Some(entries) = lock.get(path) {
            return Ok(entries.clone());
        }
    }

    let entries = Arc::new(get_archive_image_entries(path)?);
    let evicted_path = {
        let mut lock = match cache.lock() {
            Ok(g) => g,
            Err(p) => p.into_inner(),
        };
        lock.push(path.to_string(), entries.clone())
            .map(|(evicted_key, _)| evicted_key)
    };
    prune_archive_locks(evicted_path.as_deref(), path);
    Ok(entries)
}

fn find_zip_entry_name(archive: &ZipArchive<BufReader<File>>, target: &str) -> Option<String> {
    for name in archive.file_names() {
        if name == target
            || name.replace('\\', "/") == target
            || name.replace('/', "\\") == target
        {
            return Some(name.to_string());
        }
    }
    None
}

fn read_zip_image_bytes(path: &str, entry_name: &str) -> Result<Vec<u8>> {
    let file = File::open(path)?;
    let reader = BufReader::new(file);
    let mut archive = ZipArchive::new(reader)?;

    let resolved = find_zip_entry_name(&archive, entry_name)
        .unwrap_or_else(|| entry_name.to_string());

    let entry = archive.by_name(&resolved)
        .with_context(|| format!("Failed to read ZIP entry: {}", entry_name))?;

    if entry.size() > MAX_ARCHIVE_IMAGE_BYTES {
        return Err(anyhow!(
            "ZIP entry '{}' exceeds maximum allowed size ({} > {} bytes)",
            entry_name,
            entry.size(),
            MAX_ARCHIVE_IMAGE_BYTES
        ));
    }

    let initial_cap = usize::try_from(entry.size())
        .unwrap_or(MAX_INITIAL_CAPACITY_BYTES)
        .min(MAX_INITIAL_CAPACITY_BYTES);
    let mut buffer = Vec::with_capacity(initial_cap);
    entry
        .take(MAX_ARCHIVE_IMAGE_BYTES + 1)
        .read_to_end(&mut buffer)
        .with_context(|| "Failed to read image data")?;
    if buffer.len() as u64 > MAX_ARCHIVE_IMAGE_BYTES {
        return Err(anyhow!(
            "ZIP entry '{}' exceeded maximum allowed decompressed size ({} bytes)",
            entry_name,
            MAX_ARCHIVE_IMAGE_BYTES
        ));
    }
    Ok(buffer)
}

fn find_rar_member_index(archive: &RarArchive, target: &str) -> Option<usize> {
    // Tier 1: Match against sanitized path (what archive.entries() emits)
    if let Some(idx) = archive.find_member_sanitized(target) {
        return Some(idx);
    }
    // Tier 2: Match against raw file_header name
    if let Some(idx) = archive.find_member(target) {
        return Some(idx);
    }
    // Tier 3: Pre-compute normalized target once (avoids O(N) heap allocations)
    let target_norm = if target.contains('\\') {
        target.replace('\\', "/")
    } else {
        target.to_string()
    };
    for (idx, member) in archive.entries().enumerate() {
        if member.name == target {
            return Some(idx);
        }
        if member.name.contains('\\') {
            if member.name.replace('\\', "/") == target_norm {
                return Some(idx);
            }
        } else if member.name == target_norm {
            return Some(idx);
        }
    }
    None
}

fn read_rar_image_bytes(path: &str, entry_name: &str) -> Result<Vec<u8>> {
    let file = File::open(path)?;
    let mut archive = RarArchive::open(file)
        .with_context(|| format!("Failed to open RAR archive: {}", path))?;
    archive.set_limits(mobile_rar_limits());

    let index = find_rar_member_index(&archive, entry_name)
        .ok_or_else(|| anyhow!("Member '{}' not found in RAR archive", entry_name))?;

    let expected_size = archive.entries().nth(index).and_then(|m| m.unpacked_size);
    if let Some(size) = expected_size {
        if size > MAX_ARCHIVE_IMAGE_BYTES {
            return Err(anyhow!(
                "RAR entry '{}' exceeds maximum allowed size ({} > {} bytes)",
                entry_name,
                size,
                MAX_ARCHIVE_IMAGE_BYTES
            ));
        }
    }

    let entry = archive.by_index(index)
        .with_context(|| format!("Failed to access member at index {} ({})", index, entry_name))?;

    let initial_cap = expected_size
        .and_then(|size| usize::try_from(size).ok())
        .unwrap_or(0)
        .min(MAX_INITIAL_CAPACITY_BYTES);
    let mut buffer = Vec::with_capacity(initial_cap);
    let max_bytes = usize::try_from(MAX_ARCHIVE_IMAGE_BYTES).unwrap_or(usize::MAX);
    let mut bounded = BoundedWriter::new(&mut buffer, max_bytes);
    entry
        .copy_to(&mut bounded)
        .with_context(|| format!("Failed to decompress RAR entry: {}", entry_name))?;

    if let Some(expected) = expected_size {
        if expected > 0 && buffer.len() as u64 != expected {
            return Err(anyhow!(
                "Decompressed byte size mismatch for '{}': got {} bytes, expected {} bytes",
                entry_name,
                buffer.len(),
                expected
            ));
        }
    }

    Ok(buffer)
}

fn read_image_bytes(path: &str, entry_name: &str) -> Result<Vec<u8>> {
    let archive_lock = get_archive_lock(path);
    let _guard = match archive_lock.lock() {
        Ok(g) => g,
        Err(p) => p.into_inner(),
    };

    let buffer = if is_rar_file(path) {
        read_rar_image_bytes(path, entry_name)
            .with_context(|| format!("Failed to read RAR entry: {}", entry_name))?
    } else {
        match read_zip_image_bytes(path, entry_name) {
            Ok(bytes) => bytes,
            Err(zip_err) => {
                read_rar_image_bytes(path, entry_name)
                    .with_context(|| format!("Failed to read entry from ZIP ({}) or RAR", zip_err))?
            }
        }
    };

    if buffer.is_empty() {
        return Err(anyhow!("Empty image data extracted for entry: {}", entry_name));
    }

    Ok(buffer)
}

fn compute_scaled_height(orig_w: u32, orig_h: u32, target_w: u32) -> u32 {
    ((f64::from(orig_h) * f64::from(target_w) / f64::from(orig_w))
        .round()
        .max(1.0)) as u32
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
                "JPEG dimensions {}x{} ({} pixels) exceed maximum allowed {} pixels",
                expected_w,
                expected_h,
                expected_pixels,
                MAX_DECODED_IMAGE_PIXELS
            ));
        }

        let pixels = decoder.decode().with_context(|| "Failed to decode JPEG image")?;
        let info = decoder.info().ok_or_else(|| anyhow!("Failed to read JPEG metadata"))?;
        let decoded_w = u32::from(info.width);
        let decoded_h = u32::from(info.height);
        if decoded_w == 0 || decoded_h == 0 {
            return Err(anyhow!(
                "Invalid decoded JPEG dimensions: {}x{}",
                decoded_w,
                decoded_h
            ));
        }

        let decoded_pixels = u64::from(decoded_w)
            .checked_mul(u64::from(decoded_h))
            .ok_or_else(|| anyhow!("Decoded JPEG dimensions overflow pixel count"))?;
        if decoded_pixels > MAX_DECODED_IMAGE_PIXELS {
            return Err(anyhow!(
                "Decoded JPEG dimensions {}x{} ({} pixels) exceed maximum allowed {} pixels",
                decoded_w,
                decoded_h,
                decoded_pixels,
                MAX_DECODED_IMAGE_PIXELS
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
                image::imageops::FilterType::Triangle,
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
    let (header_w, header_h) = image::ImageReader::new(Cursor::new(buffer))
        .with_guessed_format()
        .with_context(|| "Failed to identify non-JPEG image format")?
        .into_dimensions()
        .with_context(|| "Failed to read non-JPEG image dimensions")?;
    if header_w == 0 || header_h == 0 {
        return Err(anyhow!("Invalid image dimensions: {}x{}", header_w, header_h));
    }
    let header_pixels = u64::from(header_w)
        .checked_mul(u64::from(header_h))
        .ok_or_else(|| anyhow!("Image dimensions overflow pixel count"))?;
    if header_pixels > MAX_DECODED_IMAGE_PIXELS {
        return Err(anyhow!(
            "Image dimensions {}x{} ({} pixels) exceed maximum allowed {} pixels",
            header_w,
            header_h,
            header_pixels,
            MAX_DECODED_IMAGE_PIXELS
        ));
    }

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
        return Err(anyhow!("Invalid image dimensions: {}x{}", orig_w, orig_h));
    }

    let rgba = if let Some(mw) = target_max_width.filter(|&mw| orig_w > mw) {
        let target_h = compute_scaled_height(orig_w, orig_h, mw);
        img.resize_exact(mw, target_h, image::imageops::FilterType::Triangle)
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

/// Struct to hold extracted page data
#[derive(Debug)]
pub struct CbzPageData {
    pub width: i32,
    pub height: i32,
    pub rgba_bytes: Vec<u8>,
}

/// Get total number of image pages in a CBZ/CBR archive
#[flutter_rust_bridge::frb]
pub fn get_cbz_page_count(path: String) -> Result<i32> {
    timed!("get_cbz_page_count", {
        let entries = get_cached_or_read_entries(&path)?;
        Ok(entries.len() as i32)
    })
}

/// Get list of page names (sorted) for chapter detection etc
#[flutter_rust_bridge::frb]
#[hotpath::measure]
pub fn get_cbz_page_names(path: String) -> Result<Vec<String>> {
    timed!("get_cbz_page_names", {
        let entries = get_cached_or_read_entries(&path)?;
        Ok((*entries).clone())
    })
}

#[flutter_rust_bridge::frb]
#[hotpath::measure]
pub fn get_cbz_page_by_name(
    path: String,
    entry_name: String,
    max_width: Option<i32>,
) -> Result<CbzPageData> {
    timed!("get_cbz_page_by_name", {
        let buffer = read_image_bytes(&path, &entry_name)?;
        decode_and_process_image(&buffer, max_width)
    })
}

/// Extract and optionally resize a single page by index.
#[flutter_rust_bridge::frb]
#[hotpath::measure]
pub fn get_cbz_page(
    path: String,
    index: i32,
    max_width: Option<i32>,
) -> Result<CbzPageData> {
    timed!("get_cbz_page", {
        let entries = get_cached_or_read_entries(&path)?;

        if entries.is_empty() {
            return Err(anyhow!("Archive contains no supported images"));
        }

        if index < 0 || index as usize >= entries.len() {
            return Err(anyhow!(
                "Page index {} out of range (0-{})",
                index,
                entries.len() - 1
            ));
        }

        let entry_name = &entries[index as usize];
        let buffer = read_image_bytes(&path, entry_name)?;
        decode_and_process_image(&buffer, max_width)
    })
}
