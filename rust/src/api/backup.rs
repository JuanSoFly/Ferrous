//! Cross-platform streaming `.ferrous` backup & restore engine for Desktop.
//!
//! Produces and consumes standard ZIP / ZIP64 archives identical to Android's
//! `BackupHandler.kt`:
//! - `manifest.json` is always ZIP Entry #1 (DEFLATED) for <10 ms inspection.
//! - Compressible text books (`.txt`) use fast DEFLATE (level 1).
//! - Covers and already-compressed binary books use `CompressionMethod::Stored`
//!   with `.large_file(true)` (ZIP64) streamed through a 256 KB reusable buffer.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{self, BufReader, BufWriter, Read, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use anyhow::{anyhow, bail, Context, Result};
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

use crate::frb_generated::StreamSink;

/// Fixed 256 KB RAM buffer reused across all streaming I/O operations.
const STREAM_BUFFER_SIZE: usize = 256 * 1024;

/// Buffer size for fast manifest-only inspection.
const INSPECT_BUFFER_SIZE: usize = 64 * 1024;

/// Maximum allowed uncompressed size of `manifest.json` (50 MB zip-bomb cap).
const MAX_MANIFEST_BYTES: u64 = 50 * 1024 * 1024;

/// Minimum interval between progress stream emissions during chunk streaming.
const PROGRESS_EMIT_INTERVAL: Duration = Duration::from_millis(100);

const RESTORE_TMP_SUFFIX: &str = ".restore_tmp";
const OLD_BOOKS_PREFIX: &str = "books_old_";
const OLD_COVERS_PREFIX: &str = "covers_old_";

static CANCEL_FLAG: AtomicBool = AtomicBool::new(false);
static OPERATION_ACTIVE: AtomicBool = AtomicBool::new(false);
static RESTORE_TOKEN_SEQ: AtomicU64 = AtomicU64::new(1);

#[derive(Debug, Clone)]
struct RestoreTransaction {
    books_dir: PathBuf,
    covers_dir: PathBuf,
    old_books_dir: Option<PathBuf>,
    old_covers_dir: Option<PathBuf>,
    created_files: Vec<PathBuf>,
}

fn pending_restores() -> &'static Mutex<HashMap<String, RestoreTransaction>> {
    static STORE: OnceLock<Mutex<HashMap<String, RestoreTransaction>>> = OnceLock::new();
    STORE.get_or_init(|| Mutex::new(HashMap::new()))
}

struct OperationGuard {}

impl OperationGuard {
    fn try_acquire() -> Result<Self> {
        if OPERATION_ACTIVE
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .is_err()
        {
            bail!("OPERATION_IN_PROGRESS: Another backup or restore is already running.");
        }
        CANCEL_FLAG.store(false, Ordering::Release);
        Ok(Self {})
    }
}

impl Drop for OperationGuard {
    fn drop(&mut self) {
        OPERATION_ACTIVE.store(false, Ordering::Release);
    }
}

/// Source file descriptor passed from Dart for streaming export.
#[derive(Debug, Clone)]
pub struct BackupEntryInput {
    pub archive_path: String,
    pub book_id: Option<String>,
    pub display_name: String,
    pub source_path: String,
    pub is_compressible: bool,
    pub expected_bytes: u64,
    pub is_cover: bool,
}

/// Live streaming progress update emitted during backup export or restore.
///
/// The terminal `"completed"` event carries either `export_summary` or
/// `restore_summary` so Dart receives the full result over the progress stream.
#[derive(Debug, Clone)]
pub struct BackupProgressEvent {
    pub phase: String,
    pub bytes_processed: u64,
    pub total_bytes: u64,
    pub items_processed: u32,
    pub total_items: u32,
    pub current_item_name: String,
    pub bytes_per_second: f64,
    pub export_summary: Option<BackupRustExportSummary>,
    pub restore_summary: Option<BackupRustRestoreSummary>,
}

/// File that could not be opened during export and was skipped non-fatally.
#[derive(Debug, Clone)]
pub struct BackupRustSkippedFile {
    pub book_id: Option<String>,
    pub title: String,
    pub archive_path: String,
    pub reason: String,
}

/// Summary returned after streaming export finishes.
#[derive(Debug, Clone)]
pub struct BackupRustExportSummary {
    pub bytes_written: u64,
    pub bundled_book_file_count: u32,
    pub cover_count: u32,
    pub skipped_files: Vec<BackupRustSkippedFile>,
}

/// Result of fast manifest-only inspection of a `.ferrous` archive.
#[derive(Debug, Clone)]
pub struct BackupRustInspectResult {
    pub manifest_json: String,
    pub backup_file_size: u64,
}

/// Result of streaming archive extraction before Dart commits Hive metadata.
#[derive(Debug, Clone)]
pub struct BackupRustRestoreSummary {
    pub restore_token: String,
    pub extracted_books: HashMap<String, String>,
    pub extracted_book_sizes: HashMap<String, u64>,
    pub extracted_covers: HashMap<String, String>,
}

/// Requests cancellation of any active backup export or restore operation.
pub fn cancel_backup_operation() {
    CANCEL_FLAG.store(true, Ordering::Release);
}

/// Streams a `.ferrous` ZIP/ZIP64 archive directly to `dest_path` with zero temp staging.
///
/// Emits progress events on `sink` and terminates with a `"completed"` event
/// carrying `export_summary`.
///
/// # Errors
/// Returns an error if another operation is active, the destination cannot be
/// created or written, or the operation is cancelled (error starts with `CANCELLED:`).
pub fn create_backup_archive(
    dest_path: String,
    manifest_json: String,
    entries: Vec<BackupEntryInput>,
    sink: StreamSink<BackupProgressEvent>,
) -> Result<()> {
    let total_items = (entries.len() + 1) as u32;
    let summary =
        create_backup_archive_with_progress(&dest_path, &manifest_json, &entries, |event| {
            let _ = sink.add(event);
        })?;
    let bytes = summary.bytes_written;
    let _ = sink.add(BackupProgressEvent {
        phase: "completed".to_string(),
        bytes_processed: bytes,
        total_bytes: bytes,
        items_processed: total_items,
        total_items,
        current_item_name: String::new(),
        bytes_per_second: 0.0,
        export_summary: Some(summary),
        restore_summary: None,
    });
    Ok(())
}

/// Reads only `manifest.json` from `archive_path` without extracting any books or covers.
///
/// # Errors
/// Returns an error if the file cannot be opened, is not a valid ZIP archive,
/// lacks `manifest.json`, or exceeds the 50 MB manifest safety cap.
pub fn inspect_backup_archive(archive_path: String) -> Result<BackupRustInspectResult> {
    inspect_backup_archive_path(Path::new(&archive_path))
}

/// Streams books and covers directly from `archive_path` into `books_dir` and `covers_dir`.
///
/// Emits progress events on `sink` and terminates with a `"completed"` event
/// carrying `restore_summary`.
///
/// # Errors
/// Returns an error if the archive is malformed, contains unsafe paths (Zip Slip),
/// fails I/O, or is cancelled. Any partial state is rolled back automatically.
#[allow(clippy::too_many_arguments)]
pub fn restore_backup_archive(
    archive_path: String,
    books_dir: String,
    covers_dir: String,
    mode: String,
    book_target_names: HashMap<String, String>,
    book_entry_ids: HashMap<String, String>,
    cover_entry_ids: HashMap<String, String>,
    skip_book_entries: Vec<String>,
    total_expected_bytes: u64,
    sink: StreamSink<BackupProgressEvent>,
) -> Result<()> {
    let skip_set: HashSet<String> = skip_book_entries.into_iter().collect();
    let total_items =
        (book_entry_ids.len().saturating_sub(skip_set.len()) + cover_entry_ids.len()) as u32;
    let summary = restore_backup_archive_with_progress(
        Path::new(&archive_path),
        Path::new(&books_dir),
        Path::new(&covers_dir),
        &mode,
        &book_target_names,
        &book_entry_ids,
        &cover_entry_ids,
        &skip_set,
        total_expected_bytes,
        |event| {
            let _ = sink.add(event);
        },
    )?;
    let _ = sink.add(BackupProgressEvent {
        phase: "completed".to_string(),
        bytes_processed: total_expected_bytes,
        total_bytes: total_expected_bytes,
        items_processed: total_items,
        total_items,
        current_item_name: String::new(),
        bytes_per_second: 0.0,
        export_summary: None,
        restore_summary: Some(summary),
    });
    Ok(())
}

/// Finalizes a restore after Hive metadata commits by deleting staged `*_old_<ts>` dirs.
pub fn commit_backup_restore_cleanup(restore_token: String) -> Result<bool> {
    let tx = pending_restores()
        .lock()
        .expect("pending_restores mutex poisoned")
        .remove(&restore_token);
    if let Some(tx) = tx {
        if let Some(old_books) = tx.old_books_dir {
            let _ = fs::remove_dir_all(old_books);
        }
        if let Some(old_covers) = tx.old_covers_dir {
            let _ = fs::remove_dir_all(old_covers);
        }
    }
    Ok(true)
}

/// Rolls back a pending restore transaction if Hive commit failed.
pub fn rollback_backup_restore(restore_token: String) -> Result<bool> {
    let tx = pending_restores()
        .lock()
        .expect("pending_restores mutex poisoned")
        .remove(&restore_token);
    if let Some(tx) = tx {
        rollback_transaction(&tx);
    }
    Ok(true)
}

/// Cleans orphaned `.restore_tmp` files and recovers or prunes abandoned `*_old_*` dirs.
pub fn cleanup_interrupted_backup_restore(books_dir: String, covers_dir: String) -> Result<u32> {
    Ok(cleanup_interrupted_restore_paths(
        Path::new(&books_dir),
        Path::new(&covers_dir),
    ))
}

pub(crate) fn create_backup_archive_with_progress<F>(
    dest_path: &str,
    manifest_json: &str,
    entries: &[BackupEntryInput],
    mut on_progress: F,
) -> Result<BackupRustExportSummary>
where
    F: FnMut(BackupProgressEvent),
{
    let _guard = OperationGuard::try_acquire()?;
    let dest = PathBuf::from(dest_path);
    if let Some(parent) = dest.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent)
                .with_context(|| format!("creating parent dir for {}", dest.display()))?;
        }
    }

    let manifest_bytes = manifest_json.as_bytes();
    let total_bytes: u64 = manifest_bytes.len() as u64
        + entries.iter().map(|e| e.expected_bytes).sum::<u64>();
    let total_items = (entries.len() + 1) as u32;

    let mut compressible: Vec<&BackupEntryInput> = Vec::new();
    let mut covers: Vec<&BackupEntryInput> = Vec::new();
    let mut binary_books: Vec<&BackupEntryInput> = Vec::new();
    for entry in entries {
        if entry.is_compressible {
            compressible.push(entry);
        } else if entry.is_cover {
            covers.push(entry);
        } else {
            binary_books.push(entry);
        }
    }

    let result = (|| -> Result<BackupRustExportSummary> {
        check_cancelled()?;
        let file = File::create(&dest)
            .with_context(|| format!("creating backup archive {}", dest.display()))?;
        let writer = BufWriter::with_capacity(STREAM_BUFFER_SIZE, file);
        let mut zip = ZipWriter::new(writer);

        let mut buffer = vec![0u8; STREAM_BUFFER_SIZE];
        let mut skipped_files: Vec<BackupRustSkippedFile> = Vec::new();
        let mut bundled_book_file_count: u32 = 0;
        let mut cover_count: u32 = 0;
        let mut bytes_processed: u64 = 0;
        let mut items_processed: u32 = 0;
        let start = Instant::now();
        let mut last_emit = Instant::now()
            .checked_sub(PROGRESS_EMIT_INTERVAL)
            .unwrap_or(start);

        let mut emit = |phase: &str, item_name: &str, bytes: u64, items: u32, force: bool| {
            let now = Instant::now();
            if !force && now.duration_since(last_emit) < PROGRESS_EMIT_INTERVAL {
                return;
            }
            last_emit = now;
            let elapsed = now.duration_since(start).as_secs_f64().max(0.001);
            on_progress(BackupProgressEvent {
                phase: phase.to_string(),
                bytes_processed: bytes,
                total_bytes,
                items_processed: items,
                total_items,
                current_item_name: item_name.to_string(),
                bytes_per_second: (bytes as f64) / elapsed,
                export_summary: None,
                restore_summary: None,
            });
        };

        // 1. Entry #1: manifest.json (DEFLATED)
        emit("writing_manifest", "manifest.json", bytes_processed, items_processed, true);
        let manifest_opts =
            SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
        zip.start_file("manifest.json", manifest_opts)
            .context("starting manifest.json entry")?;
        zip.write_all(manifest_bytes)
            .context("writing manifest.json bytes")?;
        bytes_processed = bytes_processed.saturating_add(manifest_bytes.len() as u64);
        items_processed = items_processed.saturating_add(1);
        emit("writing_manifest", "manifest.json", bytes_processed, items_processed, true);

        let txt_opts = SimpleFileOptions::default()
            .compression_method(CompressionMethod::Deflated)
            .compression_level(Some(1))
            .large_file(true);
        let stored_opts = SimpleFileOptions::default()
            .compression_method(CompressionMethod::Stored)
            .large_file(true);

        let ordered_batches: [(&[&BackupEntryInput], SimpleFileOptions); 3] = [
            (&compressible, txt_opts),
            (&covers, stored_opts),
            (&binary_books, stored_opts),
        ];

        for (batch, options) in ordered_batches {
            for entry in batch {
                check_cancelled()?;

                if !is_valid_archive_entry_path(&entry.archive_path) {
                    skipped_files.push(BackupRustSkippedFile {
                        book_id: entry.book_id.clone(),
                        title: entry.display_name.clone(),
                        archive_path: entry.archive_path.clone(),
                        reason: "Invalid archive entry path".to_string(),
                    });
                    items_processed = items_processed.saturating_add(1);
                    emit("streaming", &entry.display_name, bytes_processed, items_processed, true);
                    continue;
                }

                // Open source BEFORE starting ZIP entry so unreadable files skip cleanly.
                let mut src_file = match File::open(&entry.source_path) {
                    Ok(f) => f,
                    Err(e) => {
                        skipped_files.push(BackupRustSkippedFile {
                            book_id: entry.book_id.clone(),
                            title: entry.display_name.clone(),
                            archive_path: entry.archive_path.clone(),
                            reason: e.to_string(),
                        });
                        items_processed = items_processed.saturating_add(1);
                        emit("streaming", &entry.display_name, bytes_processed, items_processed, true);
                        continue;
                    }
                };

                emit("streaming", &entry.display_name, bytes_processed, items_processed, true);
                zip.start_file(&entry.archive_path, options)
                    .with_context(|| format!("starting ZIP entry {}", entry.archive_path))?;

                loop {
                    check_cancelled()?;
                    let n = src_file
                        .read(&mut buffer)
                        .with_context(|| format!("reading source file {}", entry.source_path))?;
                    if n == 0 {
                        break;
                    }
                    zip.write_all(&buffer[..n])
                        .with_context(|| format!("writing ZIP entry {}", entry.archive_path))?;
                    bytes_processed = bytes_processed.saturating_add(n as u64);
                    emit("streaming", &entry.display_name, bytes_processed, items_processed, false);
                }

                if entry.is_cover {
                    cover_count = cover_count.saturating_add(1);
                } else {
                    bundled_book_file_count = bundled_book_file_count.saturating_add(1);
                }
                items_processed = items_processed.saturating_add(1);
                emit("streaming", &entry.display_name, bytes_processed, items_processed, true);
            }
        }

        check_cancelled()?;
        let mut buf_writer = zip.finish().context("finalizing backup ZIP central directory")?;
        buf_writer.flush().context("flushing backup archive")?;
        drop(buf_writer);

        let bytes_written = fs::metadata(&dest).map(|m| m.len()).unwrap_or(0);
        Ok(BackupRustExportSummary {
            bytes_written,
            bundled_book_file_count,
            cover_count,
            skipped_files,
        })
    })();

    if result.is_err() {
        let _ = fs::remove_file(&dest);
    }

    result
}

pub(crate) fn inspect_backup_archive_path(archive_path: &Path) -> Result<BackupRustInspectResult> {
    let metadata = fs::metadata(archive_path)
        .with_context(|| format!("reading metadata for {}", archive_path.display()))?;
    let backup_file_size = metadata.len();

    let file = File::open(archive_path)
        .with_context(|| format!("opening backup archive {}", archive_path.display()))?;
    let reader = BufReader::with_capacity(INSPECT_BUFFER_SIZE, file);
    let mut archive = ZipArchive::new(reader)
        .map_err(|e| anyhow!("INVALID_ARCHIVE: This file is not a valid Ferrous backup ({e})"))?;

    let manifest_entry = archive.by_name("manifest.json").map_err(|_| {
        anyhow!("MISSING_MANIFEST: This file does not contain a Ferrous backup manifest.")
    })?;

    let mut raw = Vec::new();
    let mut limited = manifest_entry.take(MAX_MANIFEST_BYTES + 1);
    limited
        .read_to_end(&mut raw)
        .context("reading manifest.json from backup archive")?;

    if (raw.len() as u64) > MAX_MANIFEST_BYTES {
        bail!("MANIFEST_TOO_LARGE: Backup manifest exceeds the 50 MB safety limit.");
    }

    let manifest_json = String::from_utf8(raw)
        .map_err(|_| anyhow!("INVALID_MANIFEST: Backup manifest is not valid UTF-8."))?;

    Ok(BackupRustInspectResult {
        manifest_json,
        backup_file_size,
    })
}

#[allow(clippy::too_many_arguments)]
pub(crate) fn restore_backup_archive_with_progress<F>(
    archive_path: &Path,
    books_dir: &Path,
    covers_dir: &Path,
    mode: &str,
    book_target_names: &HashMap<String, String>,
    book_entry_ids: &HashMap<String, String>,
    cover_entry_ids: &HashMap<String, String>,
    skip_book_entries: &HashSet<String>,
    total_expected_bytes: u64,
    mut on_progress: F,
) -> Result<BackupRustRestoreSummary>
where
    F: FnMut(BackupProgressEvent),
{
    let _guard = OperationGuard::try_acquire()?;
    let timestamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);

    let mut old_books_dir: Option<PathBuf> = None;
    let mut old_covers_dir: Option<PathBuf> = None;

    if mode == "replace" {
        if dir_has_entries(books_dir) {
            let parent = books_dir
                .parent()
                .ok_or_else(|| anyhow!("books_dir has no parent directory"))?;
            let staged = parent.join(format!("{OLD_BOOKS_PREFIX}{timestamp}"));
            fs::rename(books_dir, &staged)
                .with_context(|| format!("staging existing books dir to {}", staged.display()))?;
            old_books_dir = Some(staged);
        }
        if dir_has_entries(covers_dir) {
            let parent = covers_dir
                .parent()
                .ok_or_else(|| anyhow!("covers_dir has no parent directory"))?;
            let staged = parent.join(format!("{OLD_COVERS_PREFIX}{timestamp}"));
            if let Err(e) = fs::rename(covers_dir, &staged) {
                if let Some(ref staged_books) = old_books_dir {
                    let _ = fs::rename(staged_books, books_dir);
                }
                return Err(e).with_context(|| {
                    format!("staging existing covers dir to {}", staged.display())
                });
            }
            old_covers_dir = Some(staged);
        }
    }

    fs::create_dir_all(books_dir)
        .with_context(|| format!("creating books dir {}", books_dir.display()))?;
    fs::create_dir_all(covers_dir)
        .with_context(|| format!("creating covers dir {}", covers_dir.display()))?;

    let books_canonical = fs::canonicalize(books_dir)
        .with_context(|| format!("canonicalizing books dir {}", books_dir.display()))?;
    let covers_canonical = fs::canonicalize(covers_dir)
        .with_context(|| format!("canonicalizing covers dir {}", covers_dir.display()))?;

    let seq = RESTORE_TOKEN_SEQ.fetch_add(1, Ordering::Relaxed);
    let token = format!("restore_{timestamp}_{seq}");
    let mut tx = RestoreTransaction {
        books_dir: books_dir.to_path_buf(),
        covers_dir: covers_dir.to_path_buf(),
        old_books_dir,
        old_covers_dir,
        created_files: Vec::new(),
    };

    let extraction = (|| -> Result<(HashMap<String, String>, HashMap<String, u64>, HashMap<String, String>)> {
        let file = File::open(archive_path)
            .with_context(|| format!("opening backup archive {}", archive_path.display()))?;
        let reader = BufReader::with_capacity(STREAM_BUFFER_SIZE, file);
        let mut archive = ZipArchive::new(reader)
            .map_err(|e| anyhow!("INVALID_ARCHIVE: This file is not a valid Ferrous backup ({e})"))?;

        let mut extracted_books: HashMap<String, String> = HashMap::new();
        let mut extracted_book_sizes: HashMap<String, u64> = HashMap::new();
        let mut extracted_covers: HashMap<String, String> = HashMap::new();

        let total_items =
            (book_entry_ids.len().saturating_sub(skip_book_entries.len()) + cover_entry_ids.len()) as u32;
        let mut bytes_processed: u64 = 0;
        let mut items_processed: u32 = 0;
        let mut buffer = vec![0u8; STREAM_BUFFER_SIZE];
        let start = Instant::now();
        let mut last_emit = Instant::now()
            .checked_sub(PROGRESS_EMIT_INTERVAL)
            .unwrap_or(start);

        let mut emit = |item_name: &str, bytes: u64, items: u32, force: bool| {
            let now = Instant::now();
            if !force && now.duration_since(last_emit) < PROGRESS_EMIT_INTERVAL {
                return;
            }
            last_emit = now;
            let elapsed = now.duration_since(start).as_secs_f64().max(0.001);
            on_progress(BackupProgressEvent {
                phase: "extracting".to_string(),
                bytes_processed: bytes,
                total_bytes: total_expected_bytes,
                items_processed: items,
                total_items,
                current_item_name: item_name.to_string(),
                bytes_per_second: (bytes as f64) / elapsed,
                export_summary: None,
                restore_summary: None,
            });
        };

        for idx in 0..archive.len() {
            check_cancelled()?;
            let mut entry = archive
                .by_index(idx)
                .with_context(|| format!("reading ZIP entry index {idx}"))?;
            if entry.is_dir() {
                continue;
            }

            let entry_name = entry.name().to_string();
            if entry.enclosed_name().is_none() || !is_valid_archive_entry_path(&entry_name) {
                bail!("INVALID_ARCHIVE_ENTRY: Unsafe or unexpected path inside archive: {entry_name}");
            }

            if entry_name == "manifest.json" || skip_book_entries.contains(&entry_name) {
                continue;
            }

            if let Some(segment) = entry_name.strip_prefix("books/") {
                let fallback_id = segment
                    .rsplit_once('.')
                    .map(|(stem, _)| stem)
                    .unwrap_or(segment);
                let book_id = book_entry_ids
                    .get(&entry_name)
                    .map(String::as_str)
                    .unwrap_or(fallback_id)
                    .to_string();
                let desired_raw = book_target_names
                    .get(&entry_name)
                    .map(String::as_str)
                    .unwrap_or(segment);
                let desired_name = sanitize_single_segment(desired_raw, segment);
                let final_path = resolve_unique_target_path(books_dir, &desired_name, &book_id);
                ensure_child_of_canonical(&books_canonical, &final_path)?;

                let tmp_name = format!(
                    "{}{RESTORE_TMP_SUFFIX}",
                    final_path
                        .file_name()
                        .and_then(|n| n.to_str())
                        .unwrap_or("book")
                );
                let tmp_path = books_dir.join(tmp_name);
                ensure_child_of_canonical(&books_canonical, &tmp_path)?;

                let display_name = final_path
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or(&desired_name)
                    .to_string();
                emit(&display_name, bytes_processed, items_processed, true);

                let written = extract_entry_atomic(
                    &mut entry,
                    &tmp_path,
                    &final_path,
                    &mut buffer,
                    |chunk| {
                        bytes_processed = bytes_processed.saturating_add(chunk);
                        emit(&display_name, bytes_processed, items_processed, false);
                    },
                )?;

                tx.created_files.push(final_path.clone());
                extracted_books.insert(book_id.clone(), final_path.to_string_lossy().to_string());
                extracted_book_sizes.insert(book_id, written);
                items_processed = items_processed.saturating_add(1);
                emit(&display_name, bytes_processed, items_processed, true);
            } else if let Some(segment) = entry_name.strip_prefix("covers/") {
                let fallback_id = segment
                    .rsplit_once('.')
                    .map(|(stem, _)| stem)
                    .unwrap_or(segment);
                let book_id = cover_entry_ids
                    .get(&entry_name)
                    .map(String::as_str)
                    .unwrap_or(fallback_id)
                    .to_string();
                let safe_cover_name = sanitize_single_segment(&format!("{book_id}.png"), segment);
                let final_path = covers_dir.join(&safe_cover_name);
                ensure_child_of_canonical(&covers_canonical, &final_path)?;
                let tmp_path = covers_dir.join(format!("{safe_cover_name}{RESTORE_TMP_SUFFIX}"));
                ensure_child_of_canonical(&covers_canonical, &tmp_path)?;
                let existed_before = final_path.exists();

                extract_entry_atomic(
                    &mut entry,
                    &tmp_path,
                    &final_path,
                    &mut buffer,
                    |chunk| {
                        bytes_processed = bytes_processed.saturating_add(chunk);
                        emit("Covers", bytes_processed, items_processed, false);
                    },
                )?;

                if !existed_before {
                    tx.created_files.push(final_path.clone());
                }
                extracted_covers.insert(book_id, final_path.to_string_lossy().to_string());
                items_processed = items_processed.saturating_add(1);
                emit("Covers", bytes_processed, items_processed, false);
            }
        }

        check_cancelled()?;
        Ok((extracted_books, extracted_book_sizes, extracted_covers))
    })();

    match extraction {
        Ok((extracted_books, extracted_book_sizes, extracted_covers)) => {
            pending_restores()
                .lock()
                .expect("pending_restores mutex poisoned")
                .insert(token.clone(), tx);
            Ok(BackupRustRestoreSummary {
                restore_token: token,
                extracted_books,
                extracted_book_sizes,
                extracted_covers,
            })
        }
        Err(e) => {
            rollback_transaction(&tx);
            Err(e)
        }
    }
}

fn extract_entry_atomic<R: Read, F: FnMut(u64)>(
    reader: &mut R,
    tmp_path: &Path,
    final_path: &Path,
    buffer: &mut [u8],
    mut on_chunk: F,
) -> Result<u64> {
    if tmp_path.exists() {
        let _ = fs::remove_file(tmp_path);
    }

    let write_result = (|| -> Result<u64> {
        let file = File::create(tmp_path)
            .with_context(|| format!("creating temp restore file {}", tmp_path.display()))?;
        let mut writer = BufWriter::with_capacity(STREAM_BUFFER_SIZE, file);
        let mut total_written: u64 = 0;

        loop {
            check_cancelled()?;
            let n = reader.read(buffer).context("reading compressed entry stream")?;
            if n == 0 {
                break;
            }
            writer
                .write_all(&buffer[..n])
                .with_context(|| format!("writing temp restore file {}", tmp_path.display()))?;
            total_written = total_written.saturating_add(n as u64);
            on_chunk(n as u64);
        }
        writer.flush().context("flushing temp restore file")?;
        drop(writer);
        Ok(total_written)
    })();

    match write_result {
        Ok(total_written) => {
            if final_path.exists() {
                let _ = fs::remove_file(final_path);
            }
            if let Err(e) = fs::rename(tmp_path, final_path) {
                let _ = fs::remove_file(tmp_path);
                return Err(e).with_context(|| {
                    format!(
                        "renaming {} to {}",
                        tmp_path.display(),
                        final_path.display()
                    )
                });
            }
            Ok(total_written)
        }
        Err(e) => {
            let _ = fs::remove_file(tmp_path);
            Err(e)
        }
    }
}

fn rollback_transaction(tx: &RestoreTransaction) {
    for file in &tx.created_files {
        let _ = fs::remove_file(file);
    }
    let _ = cleanup_tmp_files_in_dir(&tx.books_dir);
    let _ = cleanup_tmp_files_in_dir(&tx.covers_dir);

    if let Some(ref old_books) = tx.old_books_dir {
        if old_books.exists() {
            let _ = fs::remove_dir_all(&tx.books_dir);
            let _ = fs::rename(old_books, &tx.books_dir);
        }
    }
    if let Some(ref old_covers) = tx.old_covers_dir {
        if old_covers.exists() {
            let _ = fs::remove_dir_all(&tx.covers_dir);
            let _ = fs::rename(old_covers, &tx.covers_dir);
        }
    }
}

pub(crate) fn cleanup_interrupted_restore_paths(books_dir: &Path, covers_dir: &Path) -> u32 {
    let mut cleaned = 0u32;
    cleaned += cleanup_tmp_files_in_dir(books_dir);
    cleaned += cleanup_tmp_files_in_dir(covers_dir);

    if let Some(parent) = books_dir.parent() {
        cleaned += recover_or_prune_old_dirs(parent, books_dir, OLD_BOOKS_PREFIX);
    }
    if let Some(parent) = covers_dir.parent() {
        cleaned += recover_or_prune_old_dirs(parent, covers_dir, OLD_COVERS_PREFIX);
    }
    cleaned
}

fn cleanup_tmp_files_in_dir(dir: &Path) -> u32 {
    let Ok(entries) = fs::read_dir(dir) else {
        return 0;
    };
    let mut count = 0u32;
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_file() {
            if let Some(name) = path.file_name().and_then(|n| n.to_str()) {
                if name.ends_with(RESTORE_TMP_SUFFIX) && fs::remove_file(&path).is_ok() {
                    count += 1;
                }
            }
        }
    }
    count
}

fn recover_or_prune_old_dirs(parent: &Path, target_dir: &Path, prefix: &str) -> u32 {
    let Ok(entries) = fs::read_dir(parent) else {
        return 0;
    };
    let mut old_dirs: Vec<PathBuf> = entries
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.is_dir()
                && p.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(|n| n.starts_with(prefix))
        })
        .collect();
    if old_dirs.is_empty() {
        return 0;
    }
    old_dirs.sort_by(|a, b| b.file_name().cmp(&a.file_name()));

    let mut actions = 0u32;
    let target_is_empty = !dir_has_entries(target_dir);
    let mut start_idx = 0;
    if target_is_empty {
        if target_dir.exists() {
            let _ = fs::remove_dir(target_dir);
        }
        if fs::rename(&old_dirs[0], target_dir).is_ok() {
            actions += 1;
            start_idx = 1;
        }
    }
    for dir in &old_dirs[start_idx..] {
        if fs::remove_dir_all(dir).is_ok() {
            actions += 1;
        }
    }
    actions
}

fn dir_has_entries(dir: &Path) -> bool {
    fs::read_dir(dir)
        .ok()
        .and_then(|mut it| it.next())
        .is_some()
}

fn check_cancelled() -> Result<()> {
    if CANCEL_FLAG.load(Ordering::Acquire) {
        bail!("CANCELLED: Operation cancelled by user.");
    }
    Ok(())
}

pub(crate) fn is_valid_archive_entry_path(entry_path: &str) -> bool {
    if entry_path == "manifest.json" {
        return true;
    }
    if entry_path.contains('\\') || entry_path.contains("..") {
        return false;
    }
    if entry_path.starts_with('/') || entry_path.ends_with('/') {
        return false;
    }
    let mut parts = entry_path.split('/');
    let Some(folder) = parts.next() else {
        return false;
    };
    let Some(file_name) = parts.next() else {
        return false;
    };
    if parts.next().is_some() {
        return false;
    }
    if folder != "books" && folder != "covers" {
        return false;
    }
    !file_name.is_empty() && file_name != "." && file_name != ".."
}

fn sanitize_single_segment(name: &str, fallback: &str) -> String {
    let base_name = name
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or(name);
    let cleaned: String = base_name
        .chars()
        .map(|c| {
            if c.is_control() || matches!(c, '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|') {
                '_'
            } else {
                c
            }
        })
        .collect::<String>()
        .replace("..", "_");
    let trimmed = cleaned.trim().trim_start_matches('.').trim();
    if !trimmed.is_empty() {
        return trimmed.to_string();
    }
    let fb: String = fallback
        .chars()
        .map(|c| {
            if c.is_control() || matches!(c, '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|') {
                '_'
            } else {
                c
            }
        })
        .collect();
    let fb_trimmed = fb.trim().trim_start_matches('.').trim();
    if fb_trimmed.is_empty() {
        "file".to_string()
    } else {
        fb_trimmed.to_string()
    }
}

fn resolve_unique_target_path(dir: &Path, desired_name: &str, book_id: &str) -> PathBuf {
    let first = dir.join(desired_name);
    if !first.exists() {
        return first;
    }

    let (base, ext) = match desired_name.rfind('.') {
        Some(idx) if idx > 0 => (&desired_name[..idx], &desired_name[idx..]),
        _ => (desired_name, ""),
    };
    let short_id: String = book_id
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || *c == '_' || *c == '-')
        .take(8)
        .collect();

    let with_id = dir.join(format!("{base}_{short_id}{ext}"));
    if !with_id.exists() {
        return with_id;
    }

    let mut counter: u32 = 2;
    loop {
        let candidate = dir.join(format!("{base}_{short_id}_{counter}{ext}"));
        if !candidate.exists() {
            return candidate;
        }
        counter = counter.saturating_add(1);
    }
}

fn ensure_child_of_canonical(root_canonical: &Path, target: &Path) -> Result<()> {
    let parent = target
        .parent()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "target has no parent"))?;
    let parent_canonical = fs::canonicalize(parent)
        .with_context(|| format!("canonicalizing parent {}", parent.display()))?;
    if parent_canonical != root_canonical {
        bail!(
            "INVALID_PATH: Target {} escapes destination directory {}",
            target.display(),
            root_canonical.display()
        );
    }
    Ok(())
}
