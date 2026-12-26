use crate::timed;
use anyhow::{anyhow, Context, Result};
use lru::LruCache;
use pdfium_render::prelude::*;
use std::fs::File;
use std::io::Read;
use std::num::NonZeroUsize;
use std::path::Path;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

pub static GLOBAL_RENDER_EPOCH: AtomicU64 = AtomicU64::new(0);
pub static ACTIVE_VISUAL_RENDERS: AtomicUsize = AtomicUsize::new(0);

struct ActiveVisualRenderGuard;

impl ActiveVisualRenderGuard {
    fn new() -> Self {
        ACTIVE_VISUAL_RENDERS.fetch_add(1, Ordering::SeqCst);
        Self
    }
}

impl Drop for ActiveVisualRenderGuard {
    fn drop(&mut self) {
        ACTIVE_VISUAL_RENDERS.fetch_sub(1, Ordering::SeqCst);
    }
}

#[derive(Debug, Clone)]
pub struct PdfOutlineItem {
    pub title: String,
    pub page_index: Option<u32>,
    pub depth: u32,
}

#[derive(Debug, Clone, Copy)]
pub struct PdfPageDimension {
    pub width: f32,
    pub height: f32,
    pub aspect_ratio: f32,
}

#[derive(Debug, Clone)]
pub struct SanitizedPdfText {
    pub clean_text: String,
    pub clean_to_pdf_map: Vec<u32>,
}

#[derive(Debug, Clone, Copy)]
pub struct PdfTextRect {
    pub left: f32,
    pub top: f32,
    pub right: f32,
    pub bottom: f32,
}

#[derive(Debug, Clone)]
pub struct PdfPageRenderResult {
    pub data: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub page_width_pt: f32,
    pub page_height_pt: f32,
    pub aspect_ratio: f32,
    pub top_left_rgb: u32,
    pub top_right_rgb: u32,
    pub bottom_left_rgb: u32,
    pub bottom_right_rgb: u32,
}

pub(crate) static PDFIUM: OnceLock<Pdfium> = OnceLock::new();
static PDFIUM_INIT_LOCK: Mutex<()> = Mutex::new(());
static PDFIUM_PATH: Mutex<Option<String>> = Mutex::new(None);
static DOCUMENT_RENDER_EPOCHS: OnceLock<Mutex<LruCache<String, Arc<AtomicU64>>>> = OnceLock::new();

/// Maximum number of idle per-document render epoch entries retained in the LRU cache.
/// Active pooled documents and in-flight renders hold strong `Arc` clones (`strong_count > 1`)
/// and are never evicted by this bound.
pub(crate) const MAX_DOCUMENT_EPOCH_ENTRIES: usize = 64;

pub(crate) fn get_document_epochs() -> &'static Mutex<LruCache<String, Arc<AtomicU64>>> {
    DOCUMENT_RENDER_EPOCHS.get_or_init(|| Mutex::new(LruCache::unbounded()))
}

fn prune_idle_document_epochs(epochs: &mut LruCache<String, Arc<AtomicU64>>) {
    if epochs.len() <= MAX_DOCUMENT_EPOCH_ENTRIES {
        return;
    }
    let excess = epochs.len() - MAX_DOCUMENT_EPOCH_ENTRIES;
    let idle_oldest: Vec<String> = epochs
        .iter()
        .rev()
        .filter(|(_, counter)| Arc::strong_count(counter) == 1)
        .take(excess)
        .map(|(k, _)| k.clone())
        .collect();
    for key in idle_oldest {
        if epochs
            .peek(&key)
            .is_some_and(|counter| Arc::strong_count(counter) == 1)
        {
            epochs.pop(&key);
        }
    }
}

pub(crate) fn document_epoch_counter(path: &str) -> Arc<AtomicU64> {
    let mut epochs = get_document_epochs()
        .lock()
        .expect("DOCUMENT_RENDER_EPOCHS mutex poisoned");
    if let Some(existing) = epochs.get(path) {
        return existing.clone();
    }
    let counter = Arc::new(AtomicU64::new(0));
    epochs.put(path.to_owned(), counter.clone());
    prune_idle_document_epochs(&mut epochs);
    counter
}

pub(crate) fn checked_page_index(page_index: u32) -> Result<u16> {
    u16::try_from(page_index).map_err(|_| anyhow!("Page index out of range: {page_index}"))
}

fn check_render_epoch_superseded(
    doc_epoch_counter: &AtomicU64,
    expected_epoch: u32,
) -> Option<u64> {
    if expected_epoch == 0 {
        return None;
    }
    let expected = u64::from(expected_epoch);
    let doc_epoch = doc_epoch_counter.load(Ordering::Acquire);
    if doc_epoch > 0 {
        return (doc_epoch > expected).then_some(doc_epoch);
    }
    let global_epoch = GLOBAL_RENDER_EPOCH.load(Ordering::Acquire);
    (global_epoch > 0 && global_epoch != expected).then_some(global_epoch)
}

pub fn set_render_epoch(epoch: u32) {
    GLOBAL_RENDER_EPOCH.store(epoch as u64, Ordering::Release);
}

pub fn get_render_epoch() -> u32 {
    GLOBAL_RENDER_EPOCH.load(Ordering::Acquire) as u32
}

pub fn increment_render_epoch() -> u32 {
    GLOBAL_RENDER_EPOCH.fetch_add(1, Ordering::AcqRel) as u32 + 1
}

/// Set the render epoch for a specific PDF document path so stale renders
/// cancel only for that document without affecting other open PDFs.
pub fn set_document_render_epoch(path: String, epoch: u32) {
    let counter = document_epoch_counter(&path);
    if epoch == 0 {
        counter.store(0, Ordering::Release);
    } else {
        counter.fetch_max(u64::from(epoch), Ordering::AcqRel);
    }
}

/// Get the current render epoch for a specific PDF document path.
pub fn get_document_render_epoch(path: String) -> u32 {
    let epochs = get_document_epochs()
        .lock()
        .expect("DOCUMENT_RENDER_EPOCHS mutex poisoned");
    epochs
        .peek(&path)
        .map(|counter| counter.load(Ordering::Acquire) as u32)
        .unwrap_or(0)
}

/// Increment and return the render epoch for a specific PDF document path.
pub fn increment_document_render_epoch(path: String) -> u32 {
    let counter = document_epoch_counter(&path);
    (counter.fetch_add(1, Ordering::AcqRel) + 1) as u32
}

/// Evict a PDF document from the in-memory LRU pool immediately, releasing
/// its buffered bytes and PDFium handle once any in-flight call completes.
pub fn evict_pdf_document(path: String) -> bool {
    let evicted = {
        let pool = get_pool();
        let mut cache = pool.lock().expect("DOCUMENT_POOL mutex poisoned");
        cache.pop(&path).is_some()
    };
    // Increment the counter in-place instead of removing it so queued renders
    // waiting on the FRB thread pool still observe the cancellation epoch.
    let counter = document_epoch_counter(&path);
    counter.fetch_add(1, Ordering::AcqRel);
    evicted
}

pub fn init_pdfium(path: String) -> Result<()> {
    if !path.trim().is_empty() {
        let mut slot = PDFIUM_PATH.lock().expect("PDFIUM_PATH mutex poisoned");
        *slot = Some(path);
    }
    get_pdfium().map(|_| ())
}

fn get_pdfium() -> Result<&'static Pdfium> {
    if let Some(pdfium) = PDFIUM.get() {
        return Ok(pdfium);
    }

    let _init_guard = PDFIUM_INIT_LOCK
        .lock()
        .expect("PDFIUM_INIT_LOCK mutex poisoned");
    if let Some(pdfium) = PDFIUM.get() {
        return Ok(pdfium);
    }

    let custom_path = PDFIUM_PATH
        .lock()
        .expect("PDFIUM_PATH mutex poisoned")
        .clone();

    let bindings = if let Some(dir) = custom_path.as_deref() {
        let full_path = Path::new(dir).join("libpdfium.so");
        Pdfium::bind_to_library(&full_path).or_else(|_| Pdfium::bind_to_library("libpdfium.so"))
    } else {
        Pdfium::bind_to_library("libpdfium.so")
    }
    .or_else(|_| Pdfium::bind_to_system_library())
    .map_err(|e| {
        anyhow!("Failed to bind to pdfium library. Make sure libpdfium.so is in jniLibs: {e:?}")
    })?;

    let pdfium = Pdfium::new(bindings);
    let _ = PDFIUM.set(pdfium);
    Ok(PDFIUM
        .get()
        .expect("PDFIUM must be initialized immediately after set"))
}

const PDF_OPEN_ERROR_PREFIX: &str = "PDF_OPEN_ERROR";

fn ensure_pdf_header(path: &str) -> Result<()> {
    let metadata = std::fs::metadata(path)
        .with_context(|| format!("{PDF_OPEN_ERROR_PREFIX}::FILE: Missing PDF file at {path}"))?;
    if metadata.len() == 0 {
        return Err(anyhow!(
            "{PDF_OPEN_ERROR_PREFIX}::EMPTY: PDF file is empty at {path}"
        ));
    }

    let mut file = File::open(path)
        .with_context(|| format!("{PDF_OPEN_ERROR_PREFIX}::FILE: Unable to open PDF at {path}"))?;
    let mut buf = [0u8; 1024];
    let read = file
        .read(&mut buf)
        .with_context(|| format!("{PDF_OPEN_ERROR_PREFIX}::FILE: Unable to read PDF at {path}"))?;
    if read == 0 {
        return Err(anyhow!(
            "{PDF_OPEN_ERROR_PREFIX}::EMPTY: PDF file is empty at {path}"
        ));
    }

    let header_found = buf[..read].windows(5).any(|window| window == b"%PDF-");
    if !header_found {
        return Err(anyhow!(
            "{PDF_OPEN_ERROR_PREFIX}::HEADER: File does not look like a valid PDF at {path}"
        ));
    }

    Ok(())
}

fn map_pdfium_load_error(path: &str, error: PdfiumError) -> anyhow::Error {
    match error {
        PdfiumError::PdfiumLibraryInternalError(PdfiumInternalError::FormatError) => anyhow!(
            "{PDF_OPEN_ERROR_PREFIX}::FORMAT: PDF format error at {path}. The file may be corrupted or not a PDF."
        ),
        PdfiumError::PdfiumLibraryInternalError(PdfiumInternalError::PasswordError) => anyhow!(
            "{PDF_OPEN_ERROR_PREFIX}::PASSWORD: PDF is password-protected at {path}."
        ),
        PdfiumError::PdfiumLibraryInternalError(PdfiumInternalError::FileError) => anyhow!(
            "{PDF_OPEN_ERROR_PREFIX}::FILE: Unable to read PDF file at {path}."
        ),
        PdfiumError::PdfiumLibraryInternalError(PdfiumInternalError::SecurityError) => anyhow!(
            "{PDF_OPEN_ERROR_PREFIX}::SECURITY: PDF security settings prevent opening {path}."
        ),
        PdfiumError::PdfiumLibraryInternalError(PdfiumInternalError::PageError) => anyhow!(
            "{PDF_OPEN_ERROR_PREFIX}::PAGE: PDF page error while opening {path}."
        ),
        other => anyhow!("Failed to load PDF at {path}: {other:?}"),
    }
}

pub(crate) fn load_pdf_document<'a>(pdfium: &'a Pdfium, path: &str) -> Result<PdfDocument<'a>> {
    ensure_pdf_header(path)?;
    pdfium
        .load_pdf_from_file(path, None)
        .map_err(|e| map_pdfium_load_error(path, e))
}

const IN_MEMORY_PDF_MAX_BYTES: u64 = 16 * 1024 * 1024; // 16 MB

fn load_pooled_pdf_document(pdfium: &'static Pdfium, path: &str) -> Result<PdfDocument<'static>> {
    ensure_pdf_header(path)?;

    let file_size = std::fs::metadata(path).map(|m| m.len()).unwrap_or(u64::MAX);

    if file_size < IN_MEMORY_PDF_MAX_BYTES {
        if let Ok(mut file) = File::open(path) {
            let mut buffer = Vec::with_capacity(file_size as usize);
            if file.read_to_end(&mut buffer).is_ok() {
                match pdfium.load_pdf_from_byte_vec(buffer, None) {
                    Ok(doc) => return Ok(doc),
                    Err(e) => {
                        eprintln!(
                            "⚠️ In-memory PDF load failed ({:?}), falling back to file load",
                            e
                        );
                    }
                }
            }
        }
    }

    pdfium
        .load_pdf_from_file(path, None)
        .map_err(|e| map_pdfium_load_error(path, e))
}

#[derive(Clone)]
struct DocumentEntry {
    document: Arc<PdfDocument<'static>>,
    lock: Arc<Mutex<()>>,
    /// Keeps the per-document epoch counter alive (`strong_count > 1`) for as
    /// long as this document remains in `DOCUMENT_POOL`.
    _epoch: Arc<AtomicU64>,
}

// Global LRU cache for PDF documents with per-document execution serialization
static DOCUMENT_POOL: OnceLock<Mutex<LruCache<String, DocumentEntry>>> = OnceLock::new();

fn get_pool() -> &'static Mutex<LruCache<String, DocumentEntry>> {
    DOCUMENT_POOL.get_or_init(|| {
        Mutex::new(LruCache::new(
            NonZeroUsize::new(4).expect("pool capacity must be non-zero"),
        ))
    })
}

/// Execute a function with a pooled PDF document, serialized PER DOCUMENT
/// to guarantee single-threaded safety for that document's PDFium C++ structures
/// without blocking operations on other documents or global concurrency.
pub fn with_document<F, R>(path: &str, f: F) -> Result<R>
where
    F: FnOnce(&PdfDocument) -> Result<R>,
{
    // Obtain/touch the per-document epoch counter BEFORE locking `DOCUMENT_POOL`
    // to preserve a strict single-lock acquisition pattern.
    let doc_epoch = document_epoch_counter(path);

    // 1. Get or create the DocumentEntry with brief pool lock
    let entry = {
        let pool = get_pool();
        let mut cache = pool.lock().expect("DOCUMENT_POOL mutex poisoned");

        if let Some(existing) = cache.get(path) {
            existing.clone()
        } else {
            let pdfium = get_pdfium()?;
            let loaded_doc = Arc::new(load_pooled_pdf_document(pdfium, path)?);
            let new_entry = DocumentEntry {
                document: loaded_doc,
                lock: Arc::new(Mutex::new(())),
                _epoch: doc_epoch,
            };
            cache.push(path.to_string(), new_entry.clone());
            new_entry
        }
    };

    // 2. Lock ONLY this specific document's operations
    let _guard = entry.lock.lock().expect("PDF document entry mutex poisoned");

    f(&entry.document)
}

#[inline(always)]
fn extract_rgb(bytes: &[u8], offset: usize) -> u32 {
    if offset + 2 < bytes.len() {
        ((bytes[offset] as u32) << 16) | ((bytes[offset + 1] as u32) << 8) | (bytes[offset + 2] as u32)
    } else {
        0x00FFFFFF
    }
}

/// Execute a function with the global Pdfium instance
pub fn with_pdfium<F, R>(f: F) -> Result<R>
where
    F: FnOnce(&Pdfium) -> Result<R>,
{
    let pdfium = get_pdfium()?;
    f(pdfium)
}

/// Get the page count of a PDF file
pub fn get_pdf_page_count(path: String) -> Result<u32> {
    with_document(&path, |document| {
        Ok(document.pages().len() as u32)
    })
}

/// Get exact dimensions and aspect ratios for all pages without loading PdfPage objects.
/// Runs in under 3ms for a 1,000+ page document.
pub fn get_pdf_page_dimensions(path: String) -> Result<Vec<PdfPageDimension>> {
    timed!("get_pdf_page_dimensions", {
        with_document(&path, |document| {
            let pages = document.pages();
            let count = pages.len();
            let mut dims = Vec::with_capacity(count as usize);

            for i in 0..count {
                let rect = pages.page_size(i)?;
                let w = rect.width().value;
                let h = rect.height().value;
                let ar = if h > 0.0 { (w / h).clamp(0.2, 5.0) } else { 0.70 };
                dims.push(PdfPageDimension {
                    width: w,
                    height: h,
                    aspect_ratio: ar,
                });
            }
            Ok(dims)
        })
    })
}

const MAX_OUTLINE_DEPTH: u32 = 32;
const MAX_SIBLINGS_PER_LEVEL: u32 = 500;
const MAX_TOTAL_OUTLINE_ITEMS: usize = 2000;

/// Extract table of contents / bookmarks natively using PDFium C++ outline APIs.
/// Uses iterative sibling loops and depth bounds to prevent stack overflows,
/// with automatic parent page inheritance for container headings.
pub fn get_pdf_outline(path: String) -> Result<Vec<PdfOutlineItem>> {
    timed!("get_pdf_outline", {
        with_document(&path, |document| {
            let mut items = Vec::new();
            let bookmarks = document.bookmarks();
            
            if let Some(first_top_level) = bookmarks.root() {
                traverse_bookmark_level(first_top_level, 0, &mut items);
            }
            
            Ok(items)
        })
    })
}

fn traverse_bookmark_level(
    first_bookmark: PdfBookmark,
    depth: u32,
    out: &mut Vec<PdfOutlineItem>,
) {
    if depth >= MAX_OUTLINE_DEPTH || out.len() >= MAX_TOTAL_OUTLINE_ITEMS {
        return;
    }

    let mut current = Some(first_bookmark);
    let mut sibling_count = 0;
    while let Some(bookmark) = current {
        if sibling_count >= MAX_SIBLINGS_PER_LEVEL || out.len() >= MAX_TOTAL_OUTLINE_ITEMS {
            break;
        }
        sibling_count += 1;

        let title = bookmark.title().unwrap_or_default().trim().to_string();

        let target_page = bookmark
            .destination()
            .and_then(|d| d.page_index().ok())
            .or_else(|| {
                bookmark.action().and_then(|action| {
                    if let PdfAction::LocalDestination(local) = action {
                        local.destination().ok().and_then(|d| d.page_index().ok())
                    } else {
                        None
                    }
                })
            })
            .map(|idx| idx as u32);

        let parent_insert_idx = if !title.is_empty() {
            let idx = out.len();
            out.push(PdfOutlineItem {
                title,
                page_index: target_page,
                depth,
            });
            Some(idx)
        } else {
            None
        };

        // Recurse ONLY on child nodes
        if let Some(child) = bookmark.first_child() {
            let child_start_idx = out.len();
            traverse_bookmark_level(child, depth + 1, out);

            // Container Heading Fallback: If parent has no destination, inherit first child's page
            if let Some(p_idx) = parent_insert_idx {
                if out[p_idx].page_index.is_none() && child_start_idx < out.len() {
                    out[p_idx].page_index = out[child_start_idx].page_index;
                }
            }
        }

        // Advance to next sibling iteratively
        current = bookmark.next_sibling();
    }
}

/// Render a specific page of a PDF directly to raw RGBA bytes with O(1) corner sampling.
/// Uses set_reverse_byte_order(true) so PDFium normalizes to RGBA8888 with hardware SIMD.
pub fn render_pdf_page(
    path: String,
    page_index: u32,
    width: u32,
    height: u32,
    expected_epoch: u32,
) -> Result<PdfPageRenderResult> {
    let _visual_guard = ActiveVisualRenderGuard::new();
    let doc_epoch_counter = document_epoch_counter(&path);
    timed!("render_pdf_page", {
        with_document(&path, |document| {
            // STEP 1: Immediately upon acquiring lock, check if superseded!
            if let Some(current_epoch) =
                check_render_epoch_superseded(&doc_epoch_counter, expected_epoch)
            {
                return Err(anyhow!(
                    "RENDER_CANCELLED::EPOCH_MISMATCH: Page {page_index} epoch {expected_epoch} superseded by {current_epoch}"
                ));
            }

            let page = document.pages().get(checked_page_index(page_index)?)?;
            let page_rect = page.page_size();
            let page_w = page_rect.width().value;
            let page_h = page_rect.height().value;
            let ar = if page_h > 0.0 { (page_w / page_h).clamp(0.2, 5.0) } else { 0.70 };

            // STEP 2: Check epoch before heavy rasterization
            if check_render_epoch_superseded(&doc_epoch_counter, expected_epoch).is_some() {
                return Err(anyhow!("RENDER_CANCELLED::EPOCH_MISMATCH_PRE_RASTER"));
            }

            let target_width =
                i32::try_from(width.max(1)).map_err(|_| anyhow!("Render width out of range: {width}"))?;
            let max_height =
                i32::try_from(height.max(1)).map_err(|_| anyhow!("Render height out of range: {height}"))?;
            let bitmap = page.render_with_config(
                &PdfRenderConfig::new()
                    .set_target_width(target_width)
                    .set_maximum_height(max_height)
                    .set_reverse_byte_order(true)
                    .render_form_data(true),
            )?;

            let actual_width = bitmap.width() as u32;
            let actual_height = bitmap.height() as u32;
            let raw_bytes = bitmap.as_raw_bytes();

            let tl = extract_rgb(&raw_bytes, 0);
            let tr = extract_rgb(&raw_bytes, (actual_width.saturating_sub(1)) as usize * 4);
            let bl = extract_rgb(&raw_bytes, (actual_height.saturating_sub(1)) as usize * actual_width as usize * 4);
            let br = extract_rgb(&raw_bytes, (actual_height as usize * actual_width as usize).saturating_sub(1) * 4);

            Ok(PdfPageRenderResult {
                data: raw_bytes,
                width: actual_width,
                height: actual_height,
                page_width_pt: page_w,
                page_height_pt: page_h,
                aspect_ratio: ar,
                top_left_rgb: tl,
                top_right_rgb: tr,
                bottom_left_rgb: bl,
                bottom_right_rgb: br,
            })
        })
    })
}

/// Maximum single pixel dimension for zoomed PDF region tiles (2160 px).
pub(crate) const MAX_ZOOM_TILE_DIMENSION: u32 = 2160;
/// Maximum pixel count for a zoomed PDF region tile (4.5 MP -> <= 18 MiB RGBA).
pub(crate) const MAX_ZOOM_TILE_PIXELS: u64 = 4_500_000;

/// Validated geometry and PDFium transform parameters for rendering a zoomed sub-region.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct PdfRegionRenderParams {
    pub tile_width: i32,
    pub tile_height: i32,
    pub scale_x: f32,
    pub scale_y: f32,
    pub translate_x: f32,
    pub translate_y: f32,
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn compute_region_render_params(
    page_width_pt: f32,
    page_height_pt: f32,
    viewport_width: u32,
    viewport_height: u32,
    norm_left: f32,
    norm_top: f32,
    norm_right: f32,
    norm_bottom: f32,
) -> Result<PdfRegionRenderParams> {
    if !page_width_pt.is_finite()
        || !page_height_pt.is_finite()
        || page_width_pt <= 0.0
        || page_height_pt <= 0.0
    {
        return Err(anyhow!(
            "Invalid PDF page dimensions: {page_width_pt}x{page_height_pt}"
        ));
    }

    if !norm_left.is_finite()
        || !norm_top.is_finite()
        || !norm_right.is_finite()
        || !norm_bottom.is_finite()
    {
        return Err(anyhow!("Normalized region coordinates must be finite"));
    }

    let left = norm_left.clamp(0.0, 1.0);
    let top = norm_top.clamp(0.0, 1.0);
    let right = norm_right.clamp(0.0, 1.0);
    let bottom = norm_bottom.clamp(0.0, 1.0);

    let region_w = right - left;
    let region_h = bottom - top;
    if region_w <= 1e-4 || region_h <= 1e-4 {
        return Err(anyhow!(
            "Invalid PDF region bounds: ({left}, {top})..({right}, {bottom})"
        ));
    }

    let mut w = f64::from(viewport_width.max(1));
    let mut h = f64::from(viewport_height.max(1));
    let max_dim = f64::from(MAX_ZOOM_TILE_DIMENSION);

    let mut dim_scale = 1.0_f64;
    if w > max_dim {
        dim_scale = dim_scale.min(max_dim / w);
    }
    if h > max_dim {
        dim_scale = dim_scale.min(max_dim / h);
    }
    w *= dim_scale;
    h *= dim_scale;

    let total_pixels = w * h;
    if total_pixels > MAX_ZOOM_TILE_PIXELS as f64 {
        let px_scale = (MAX_ZOOM_TILE_PIXELS as f64 / total_pixels).sqrt();
        w *= px_scale;
        h *= px_scale;
    }

    let tile_w = (w.round() as u32).clamp(1, MAX_ZOOM_TILE_DIMENSION);
    let tile_h = (h.round() as u32).clamp(1, MAX_ZOOM_TILE_DIMENSION);

    let scale_x = (tile_w as f32) / (region_w * page_width_pt);
    let scale_y = (tile_h as f32) / (region_h * page_height_pt);
    if !scale_x.is_finite() || !scale_y.is_finite() || scale_x <= 0.0 || scale_y <= 0.0 {
        return Err(anyhow!(
            "Invalid PDF region scale factors: {scale_x}x{scale_y}"
        ));
    }

    let translate_x = -left * page_width_pt;
    let translate_y = -top * page_height_pt;

    Ok(PdfRegionRenderParams {
        tile_width: i32::try_from(tile_w).context("Zoom tile width exceeds i32")?,
        tile_height: i32::try_from(tile_h).context("Zoom tile height exceeds i32")?,
        scale_x,
        scale_y,
        translate_x,
        translate_y,
    })
}

/// Render a viewport-sized cropped region of a PDF page for crisp zoomed display.
///
/// Maps the normalized sub-rectangle `[norm_left, norm_right] x [norm_top, norm_bottom]`
/// (in top-left `[0, 1]` page space) into a bounded bitmap of at most `2160px` per axis
/// and `4.5 MP` total pixels using PDFium's matrix rendering path.
#[allow(clippy::too_many_arguments)]
pub fn render_pdf_page_region(
    path: String,
    page_index: u32,
    viewport_width: u32,
    viewport_height: u32,
    norm_left: f32,
    norm_top: f32,
    norm_right: f32,
    norm_bottom: f32,
    expected_epoch: u32,
) -> Result<PdfPageRenderResult> {
    let _visual_guard = ActiveVisualRenderGuard::new();
    let doc_epoch_counter = document_epoch_counter(&path);
    timed!("render_pdf_page_region", {
        with_document(&path, |document| {
            if let Some(current_epoch) =
                check_render_epoch_superseded(&doc_epoch_counter, expected_epoch)
            {
                return Err(anyhow!(
                    "RENDER_CANCELLED::EPOCH_MISMATCH: Page {page_index} zoom epoch {expected_epoch} superseded by {current_epoch}"
                ));
            }

            let page = document.pages().get(checked_page_index(page_index)?)?;
            let page_rect = page.page_size();
            let page_w = page_rect.width().value;
            let page_h = page_rect.height().value;
            let ar = if page_h > 0.0 {
                (page_w / page_h).clamp(0.2, 5.0)
            } else {
                0.70
            };

            let params = compute_region_render_params(
                page_w,
                page_h,
                viewport_width,
                viewport_height,
                norm_left,
                norm_top,
                norm_right,
                norm_bottom,
            )?;

            if check_render_epoch_superseded(&doc_epoch_counter, expected_epoch).is_some() {
                return Err(anyhow!("RENDER_CANCELLED::EPOCH_MISMATCH_PRE_RASTER"));
            }

            let config = PdfRenderConfig::new()
                .set_fixed_size(params.tile_width, params.tile_height)
                .scale_page_width_by_factor(params.scale_x)
                .scale_page_height_by_factor(params.scale_y)
                .translate(
                    PdfPoints::new(params.translate_x),
                    PdfPoints::new(params.translate_y),
                )?
                .set_reverse_byte_order(true);

            let bitmap = page.render_with_config(&config)?;
            let actual_width = bitmap.width() as u32;
            let actual_height = bitmap.height() as u32;
            let raw_bytes = bitmap.as_raw_bytes();

            let tl = extract_rgb(&raw_bytes, 0);
            let tr = extract_rgb(&raw_bytes, (actual_width.saturating_sub(1)) as usize * 4);
            let bl = extract_rgb(
                &raw_bytes,
                (actual_height.saturating_sub(1)) as usize * actual_width as usize * 4,
            );
            let br = extract_rgb(
                &raw_bytes,
                (actual_height as usize * actual_width as usize).saturating_sub(1) * 4,
            );

            Ok(PdfPageRenderResult {
                data: raw_bytes,
                width: actual_width,
                height: actual_height,
                page_width_pt: page_w,
                page_height_pt: page_h,
                aspect_ratio: ar,
                top_left_rgb: tl,
                top_right_rgb: tr,
                bottom_left_rgb: bl,
                bottom_right_rgb: br,
            })
        })
    })
}

/// Extract sanitized page text with guarded de-hyphenation and UTF-16 code unit offset mapping.
/// Guarantees that Dart UTF-16 text offsets translate 1:1 to original PDFium glyph bounds without drift.
pub fn extract_sanitized_page_text(path: String, page_index: u32) -> Result<SanitizedPdfText> {
    timed!("extract_sanitized_page_text", {
        with_document(&path, |doc| {
            if ACTIVE_VISUAL_RENDERS.load(Ordering::Acquire) > 0 {
                return Err(anyhow!("PREEMPTED_BY_VISUAL_RENDER"));
            }

            let page = doc.pages().get(checked_page_index(page_index)?)?;
            let text = page.text()?;
            let chars = text.chars();
            let total = chars.len();

            let mut clean_text = String::with_capacity(total);
            let mut clean_to_pdf_map = Vec::with_capacity(total);

            let mut i = 0;
            let mut prev_char: Option<char> = None;

            while i < total {
                if i.is_multiple_of(50) && ACTIVE_VISUAL_RENDERS.load(Ordering::Acquire) > 0 {
                    return Err(anyhow!("PREEMPTED_BY_VISUAL_RENDER"));
                }

                let ch = chars.get(i).ok().and_then(|c| c.unicode_char()).unwrap_or(' ');

                // Guarded De-Hyphenation Check
                if ch == '-' && i + 2 < total {
                    let prev_is_alpha = prev_char.map(|c| c.is_alphabetic()).unwrap_or(false);
                    let next1 = chars.get(i + 1).ok().and_then(|c| c.unicode_char()).unwrap_or(' ');
                    let next2 = chars.get(i + 2).ok().and_then(|c| c.unicode_char()).unwrap_or(' ');

                    let is_crlf_break = next1 == '\r' && next2 == '\n' && i + 3 < total;
                    let after_break_char = if is_crlf_break {
                        chars.get(i + 3).ok().and_then(|c| c.unicode_char()).unwrap_or(' ')
                    } else if next1 == '\n' {
                        next2
                    } else {
                        ' '
                    };

                    if prev_is_alpha && after_break_char.is_lowercase() {
                        // True wrapped word: drop hyphen and line break
                        let skip = if is_crlf_break { 3 } else { 2 };
                        i += skip;
                        continue;
                    }
                }

                // Normalize line breaks to a single space
                if ch == '\r' || ch == '\n' {
                    if !clean_text.ends_with(' ') {
                        clean_text.push(' ');
                        clean_to_pdf_map.push(i as u32);
                    }
                    prev_char = Some(' ');
                    i += 1;
                    continue;
                }

                clean_text.push(ch);
                // Push index for each UTF-16 code unit (surrogate pairs push twice)
                for _ in 0..ch.len_utf16() {
                    clean_to_pdf_map.push(i as u32);
                }

                prev_char = Some(ch);
                i += 1;
            }

            Ok(SanitizedPdfText {
                clean_text,
                clean_to_pdf_map,
            })
        })
    })
}

/// Extract the text of a specific page of a PDF file.
pub fn extract_pdf_page_text(path: String, page_index: u32) -> Result<String> {
    timed!("extract_pdf_page_text", {
        with_document(&path, |document| {
            let page = document.pages().get(checked_page_index(page_index)?)?;
            let text = page.text()?;
            Ok(text.all())
        })
    })
}

/// Extract page text starting near a normalized point on the rendered page.
pub fn extract_pdf_page_text_from_point(
    path: String,
    page_index: u32,
    x_norm: f64,
    y_norm: f64,
) -> Result<String> {
    timed!("extract_pdf_page_text_from_point", {
        with_document(&path, |document| {
            let page = document.pages().get(checked_page_index(page_index)?)?;

            let page_rect = page.page_size();
            let width = page_rect.width().value as f64;
            let height = page_rect.height().value as f64;

            let x_norm = x_norm.clamp(0.0, 1.0);
            let y_norm = y_norm.clamp(0.0, 1.0);

            let x_points = (page_rect.left().value as f64 + (width * x_norm)) as f32;
            let y_points = (page_rect.top().value as f64 - (height * y_norm)) as f32;

            let text = page.text()?;
            let chars = text.chars();

            let mut tolerance = PdfPoints::new(6.0);
            let mut picked = None;

            for _ in 0..4 {
                picked = chars.get_char_near_point(
                    PdfPoints::new(x_points),
                    tolerance,
                    PdfPoints::new(y_points),
                    tolerance,
                );
                if picked.is_some() {
                    break;
                }
                tolerance = tolerance * 2.0;
            }

            let Some(picked_char) = picked else {
                return Ok(String::new());
            };

            let total = text.len().max(0) as usize;
            if total == 0 {
                return Ok(String::new());
            }

            let mut start_index = picked_char.index().min(total.saturating_sub(1));
            for _ in 0..32 {
                if start_index == 0 {
                    break;
                }

                let prev = chars.get(start_index - 1);
                let Ok(prev_char) = prev else { break };

                let Some(c) = prev_char.unicode_char() else { break };
                if c.is_whitespace() {
                    break;
                }

                start_index -= 1;
            }

            let mut out = String::new();
            for i in start_index..total {
                let Ok(ch) = chars.get(i) else { continue };
                if let Some(c) = ch.unicode_char() {
                    out.push(c);
                }
            }

            Ok(out)
        })
    })
}

/// Extract normalized character bounding boxes for a text range on the page.
pub fn extract_pdf_page_text_bounds(
    path: String,
    page_index: u32,
    start_index: u32,
    end_index: u32,
) -> Result<Vec<PdfTextRect>> {
    timed!("extract_pdf_page_text_bounds", {
        with_document(&path, |document| {
            if ACTIVE_VISUAL_RENDERS.load(Ordering::Acquire) > 0 {
                return Err(anyhow!("PREEMPTED_BY_VISUAL_RENDER"));
            }

            let page = document.pages().get(checked_page_index(page_index)?)?;
            let text = page.text()?;
            let chars = text.chars();

            let total = text.len().max(0) as usize;
            if total == 0 {
                return Ok(Vec::new());
            }

            let start = start_index as usize;
            let end = end_index as usize;
            if start >= end || start >= total {
                return Ok(Vec::new());
            }

            let end = end.min(total);
            let page_rect = page.page_size();
            let page_left = page_rect.left().value;
            let page_bottom = page_rect.bottom().value;
            let width = page_rect.width().value;
            let height = page_rect.height().value;

            if width <= 0.0 || height <= 0.0 {
                return Ok(Vec::new());
            }

            let mut rects = Vec::new();
            for i in start..end {
                if (i - start).is_multiple_of(50) && ACTIVE_VISUAL_RENDERS.load(Ordering::Acquire) > 0 {
                    return Err(anyhow!("PREEMPTED_BY_VISUAL_RENDER"));
                }

                let ch = match chars.get(i) {
                    Ok(ch) => ch,
                    Err(_) => continue,
                };

                let Some(c) = ch.unicode_char() else {
                    continue;
                };

                if c.is_whitespace() {
                    continue;
                }

                let bounds = ch.tight_bounds();
                let Ok(bounds) = bounds else { continue };
                let mut left = (bounds.left().value - page_left) / width;
                let mut right = (bounds.right().value - page_left) / width;
                let mut top = 1.0 - ((bounds.top().value - page_bottom) / height);
                let mut bottom = 1.0 - ((bounds.bottom().value - page_bottom) / height);

                if left > right {
                    std::mem::swap(&mut left, &mut right);
                }
                if top > bottom {
                    std::mem::swap(&mut top, &mut bottom);
                }

                rects.push(PdfTextRect {
                    left: left.clamp(0.0, 1.0),
                    top: top.clamp(0.0, 1.0),
                    right: right.clamp(0.0, 1.0),
                    bottom: bottom.clamp(0.0, 1.0),
                });
            }

            Ok(rects)
        })
    })
}

/// Pre-compute ALL character bounds for a page.
pub fn extract_all_page_character_bounds(
    path: String,
    page_index: u32,
) -> Result<Vec<PdfTextRect>> {
    timed!("extract_all_page_character_bounds", {
        with_document(&path, |document| {
            if ACTIVE_VISUAL_RENDERS.load(Ordering::Acquire) > 0 {
                return Err(anyhow!("PREEMPTED_BY_VISUAL_RENDER"));
            }

            let page = document.pages().get(checked_page_index(page_index)?)?;
            let text = page.text()?;
            let chars = text.chars();

            let total = text.len().max(0) as usize;
            if total == 0 {
                return Ok(Vec::new());
            }

            let page_rect = page.page_size();
            let page_left = page_rect.left().value;
            let page_bottom = page_rect.bottom().value;
            let width = page_rect.width().value;
            let height = page_rect.height().value;

            if width <= 0.0 || height <= 0.0 {
                return Ok(Vec::new());
            }

            let mut rects = Vec::with_capacity(total);
            
            for i in 0..total {
                if i.is_multiple_of(50) && ACTIVE_VISUAL_RENDERS.load(Ordering::Acquire) > 0 {
                    return Err(anyhow!("PREEMPTED_BY_VISUAL_RENDER"));
                }

                let ch = match chars.get(i) {
                    Ok(ch) => ch,
                    Err(_) => {
                        rects.push(PdfTextRect { left: 0.0, top: 0.0, right: 0.0, bottom: 0.0 });
                        continue;
                    }
                };

                let Some(c) = ch.unicode_char() else {
                    rects.push(PdfTextRect { left: 0.0, top: 0.0, right: 0.0, bottom: 0.0 });
                    continue;
                };

                if c.is_whitespace() {
                    rects.push(PdfTextRect { left: 0.0, top: 0.0, right: 0.0, bottom: 0.0 });
                    continue;
                }

                let bounds = ch.tight_bounds();
                let Ok(bounds) = bounds else {
                    rects.push(PdfTextRect { left: 0.0, top: 0.0, right: 0.0, bottom: 0.0 });
                    continue;
                };

                let mut left = (bounds.left().value - page_left) / width;
                let mut right = (bounds.right().value - page_left) / width;
                let mut top = 1.0 - ((bounds.top().value - page_bottom) / height);
                let mut bottom = 1.0 - ((bounds.bottom().value - page_bottom) / height);

                if left > right { std::mem::swap(&mut left, &mut right); }
                if top > bottom { std::mem::swap(&mut top, &mut bottom); }

                rects.push(PdfTextRect {
                    left: left.clamp(0.0, 1.0),
                    top: top.clamp(0.0, 1.0),
                    right: right.clamp(0.0, 1.0),
                    bottom: bottom.clamp(0.0, 1.0),
                });
            }

            Ok(rects)
        })
    })
}

pub fn test_pdf_module() -> String {
    "PDF module loaded successfully".to_string()
}
