use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::Write;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

use crate::api::backup::{
    cancel_backup_operation, cleanup_interrupted_restore_paths, commit_backup_restore_cleanup,
    create_backup_archive_with_progress, inspect_backup_archive_path,
    restore_backup_archive_with_progress, rollback_backup_restore, BackupEntryInput,
};

static TEST_DIR_COUNTER: AtomicU64 = AtomicU64::new(1);
static BACKUP_TEST_LOCK: Mutex<()> = Mutex::new(());

fn acquire_test_lock() -> std::sync::MutexGuard<'static, ()> {
    BACKUP_TEST_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

struct TempTestDir(PathBuf);

impl TempTestDir {
    fn new(label: &str) -> Self {
        let id = TEST_DIR_COUNTER.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!(
            "ferrous_backup_test_{label}_{}_{id}",
            std::process::id()
        ));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).expect("create temp test dir");
        Self(dir)
    }

    fn path(&self) -> &PathBuf {
        &self.0
    }
}

impl Drop for TempTestDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[test]
fn round_trip_export_inspect_and_restore_preserves_entry_order_and_bytes() {
    let _lock = acquire_test_lock();
    let tmp = TempTestDir::new("roundtrip");
    let src_dir = tmp.path().join("src");
    fs::create_dir_all(&src_dir).expect("create src dir");

    let epub_path = src_dir.join("Dune.epub");
    let txt_path = src_dir.join("Notes.txt");
    let cover_path = src_dir.join("book-1.png");

    let epub_bytes: Vec<u8> = (0..1024).map(|i| (i % 251) as u8).collect();
    let txt_bytes = b"Chapter 1\nThe spice must flow.\n".repeat(40);
    let cover_bytes = vec![0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4];

    fs::write(&epub_path, &epub_bytes).expect("write epub");
    fs::write(&txt_path, &txt_bytes).expect("write txt");
    fs::write(&cover_path, &cover_bytes).expect("write cover");

    let manifest_json = r#"{"schemaVersion":1,"books":[{"id":"book-1"},{"id":"book-2"}]}"#;
    let archive_path = tmp.path().join("backup.ferrous");

    let entries = vec![
        BackupEntryInput {
            archive_path: "books/book-1.epub".to_string(),
            book_id: Some("book-1".to_string()),
            display_name: "Dune.epub".to_string(),
            source_path: epub_path.to_string_lossy().to_string(),
            is_compressible: false,
            expected_bytes: epub_bytes.len() as u64,
            is_cover: false,
        },
        BackupEntryInput {
            archive_path: "books/book-2.txt".to_string(),
            book_id: Some("book-2".to_string()),
            display_name: "Notes.txt".to_string(),
            source_path: txt_path.to_string_lossy().to_string(),
            is_compressible: true,
            expected_bytes: txt_bytes.len() as u64,
            is_cover: false,
        },
        BackupEntryInput {
            archive_path: "covers/book-1.png".to_string(),
            book_id: Some("book-1".to_string()),
            display_name: "book-1.png".to_string(),
            source_path: cover_path.to_string_lossy().to_string(),
            is_compressible: false,
            expected_bytes: cover_bytes.len() as u64,
            is_cover: true,
        },
        BackupEntryInput {
            archive_path: "books/missing.epub".to_string(),
            book_id: Some("missing".to_string()),
            display_name: "Missing.epub".to_string(),
            source_path: src_dir.join("does_not_exist.epub").to_string_lossy().to_string(),
            is_compressible: false,
            expected_bytes: 100,
            is_cover: false,
        },
    ];

    let mut progress_count = 0usize;
    let summary = create_backup_archive_with_progress(
        &archive_path.to_string_lossy(),
        manifest_json,
        &entries,
        |_| progress_count += 1,
    )
    .expect("export backup");

    assert!(summary.bytes_written > 0);
    assert_eq!(summary.bundled_book_file_count, 2);
    assert_eq!(summary.cover_count, 1);
    assert_eq!(summary.skipped_files.len(), 1);
    assert_eq!(summary.skipped_files[0].archive_path, "books/missing.epub");
    assert!(progress_count >= 2);

    // Verify manifest.json is strictly ZIP Entry #1 and compression methods match spec
    {
        let f = File::open(&archive_path).expect("open zip");
        let mut zip = ZipArchive::new(f).expect("read zip");
        assert_eq!(zip.len(), 4);
        {
            let e0 = zip.by_index(0).expect("entry 0");
            assert_eq!(e0.name(), "manifest.json");
            assert_eq!(e0.compression(), CompressionMethod::Deflated);
        }
        {
            let e1 = zip.by_index(1).expect("entry 1");
            assert_eq!(e1.name(), "books/book-2.txt");
            assert_eq!(e1.compression(), CompressionMethod::Deflated);
        }
        {
            let e2 = zip.by_index(2).expect("entry 2");
            assert_eq!(e2.name(), "covers/book-1.png");
            assert_eq!(e2.compression(), CompressionMethod::Stored);
        }
        {
            let e3 = zip.by_index(3).expect("entry 3");
            assert_eq!(e3.name(), "books/book-1.epub");
            assert_eq!(e3.compression(), CompressionMethod::Stored);
        }
    }

    // Fast inspect
    let inspected = inspect_backup_archive_path(&archive_path).expect("inspect backup");
    assert_eq!(inspected.manifest_json, manifest_json);
    assert_eq!(inspected.backup_file_size, summary.bytes_written);

    // Streaming restore into clean target
    let dest_books = tmp.path().join("dest_books");
    let dest_covers = tmp.path().join("dest_covers");
    let mut target_names = HashMap::new();
    target_names.insert("books/book-1.epub".to_string(), "Dune.epub".to_string());
    target_names.insert("books/book-2.txt".to_string(), "Notes.txt".to_string());
    let mut book_ids = HashMap::new();
    book_ids.insert("books/book-1.epub".to_string(), "book-1".to_string());
    book_ids.insert("books/book-2.txt".to_string(), "book-2".to_string());
    let mut cover_ids = HashMap::new();
    cover_ids.insert("covers/book-1.png".to_string(), "book-1".to_string());

    let restored = restore_backup_archive_with_progress(
        &archive_path,
        &dest_books,
        &dest_covers,
        "replace",
        &target_names,
        &book_ids,
        &cover_ids,
        &HashSet::new(),
        (epub_bytes.len() + txt_bytes.len() + cover_bytes.len()) as u64,
        |_| {},
    )
    .expect("restore backup");

    let restored_epub = PathBuf::from(restored.extracted_books.get("book-1").expect("book-1 path"));
    let restored_txt = PathBuf::from(restored.extracted_books.get("book-2").expect("book-2 path"));
    let restored_cover = PathBuf::from(restored.extracted_covers.get("book-1").expect("cover path"));

    assert_eq!(fs::read(&restored_epub).expect("read epub"), epub_bytes);
    assert_eq!(fs::read(&restored_txt).expect("read txt"), txt_bytes);
    assert_eq!(fs::read(&restored_cover).expect("read cover"), cover_bytes);

    commit_backup_restore_cleanup(restored.restore_token).expect("commit cleanup");
}

#[test]
fn rejects_zip_slip_path_traversal_and_rolls_back_replace_mode() {
    let _lock = acquire_test_lock();
    let tmp = TempTestDir::new("zipslip");
    let archive_path = tmp.path().join("malicious.ferrous");
    let books_dir = tmp.path().join("books");
    let covers_dir = tmp.path().join("covers");
    fs::create_dir_all(&books_dir).expect("books dir");
    fs::create_dir_all(&covers_dir).expect("covers dir");
    let existing_book = books_dir.join("Existing.epub");
    fs::write(&existing_book, b"keep-me").expect("seed existing book");

    {
        let f = File::create(&archive_path).expect("create malicious zip");
        let mut zip = ZipWriter::new(f);
        let opts = SimpleFileOptions::default().compression_method(CompressionMethod::Stored);
        zip.start_file("manifest.json", opts).expect("manifest");
        zip.write_all(br#"{"schemaVersion":1}"#).expect("write manifest");
        zip.start_file("books/../../evil.epub", opts).expect("evil entry");
        zip.write_all(b"evil").expect("write evil");
        zip.finish().expect("finish zip");
    }

    let err = restore_backup_archive_with_progress(
        &archive_path,
        &books_dir,
        &covers_dir,
        "replace",
        &HashMap::new(),
        &HashMap::new(),
        &HashMap::new(),
        &HashSet::new(),
        10,
        |_| {},
    )
    .expect_err("zip slip must fail");

    assert!(
        err.to_string().contains("INVALID_ARCHIVE_ENTRY"),
        "unexpected error: {err}"
    );
    // Original book must be intact after automatic rollback
    assert_eq!(
        fs::read(&existing_book).expect("existing book restored"),
        b"keep-me"
    );
}

#[test]
fn rollback_restores_staged_books_and_removes_partial_files() {
    let _lock = acquire_test_lock();
    let tmp = TempTestDir::new("rollback");
    let src_book = tmp.path().join("New.epub");
    fs::write(&src_book, b"new-content").expect("write new book");
    let archive_path = tmp.path().join("valid.ferrous");

    let entries = vec![BackupEntryInput {
        archive_path: "books/b-new.epub".to_string(),
        book_id: Some("b-new".to_string()),
        display_name: "New.epub".to_string(),
        source_path: src_book.to_string_lossy().to_string(),
        is_compressible: false,
        expected_bytes: 11,
        is_cover: false,
    }];
    create_backup_archive_with_progress(
        &archive_path.to_string_lossy(),
        r#"{"schemaVersion":1}"#,
        &entries,
        |_| {},
    )
    .expect("create archive");

    let books_dir = tmp.path().join("books");
    let covers_dir = tmp.path().join("covers");
    fs::create_dir_all(&books_dir).expect("books dir");
    fs::create_dir_all(&covers_dir).expect("covers dir");
    let old_book = books_dir.join("Old.epub");
    fs::write(&old_book, b"old-content").expect("write old book");

    let mut target_names = HashMap::new();
    target_names.insert("books/b-new.epub".to_string(), "New.epub".to_string());
    let mut book_ids = HashMap::new();
    book_ids.insert("books/b-new.epub".to_string(), "b-new".to_string());

    let restored = restore_backup_archive_with_progress(
        &archive_path,
        &books_dir,
        &covers_dir,
        "replace",
        &target_names,
        &book_ids,
        &HashMap::new(),
        &HashSet::new(),
        11,
        |_| {},
    )
    .expect("restore");

    assert!(books_dir.join("New.epub").exists());
    assert!(!old_book.exists());

    rollback_backup_restore(restored.restore_token).expect("rollback");
    assert!(old_book.exists());
    assert_eq!(fs::read(&old_book).expect("read old"), b"old-content");
    assert!(!books_dir.join("New.epub").exists());
}

#[test]
fn cancellation_deletes_partial_export_archive() {
    let _lock = acquire_test_lock();
    let tmp = TempTestDir::new("cancel");
    let src_book = tmp.path().join("Large.epub");
    fs::write(&src_book, vec![42u8; 512 * 1024]).expect("write large book");
    let archive_path = tmp.path().join("cancelled.ferrous");

    let entries = vec![BackupEntryInput {
        archive_path: "books/b1.epub".to_string(),
        book_id: Some("b1".to_string()),
        display_name: "Large.epub".to_string(),
        source_path: src_book.to_string_lossy().to_string(),
        is_compressible: false,
        expected_bytes: 512 * 1024,
        is_cover: false,
    }];

    let err = create_backup_archive_with_progress(
        &archive_path.to_string_lossy(),
        r#"{"schemaVersion":1}"#,
        &entries,
        |evt| {
            if evt.phase == "writing_manifest" {
                cancel_backup_operation();
            }
        },
    )
    .expect_err("export should cancel");

    assert!(err.to_string().contains("CANCELLED"), "got: {err}");
    assert!(!archive_path.exists(), "partial archive must be removed");
}

#[test]
fn rejects_corrupted_archive_and_recovers_interrupted_restore_artifacts() {
    let _lock = acquire_test_lock();
    let tmp = TempTestDir::new("corrupt");
    let bad_path = tmp.path().join("not_a_zip.ferrous");
    fs::write(&bad_path, b"not a zip archive at all").expect("write junk");

    let err = inspect_backup_archive_path(&bad_path).expect_err("corrupt file must fail");
    assert!(err.to_string().contains("INVALID_ARCHIVE"), "got: {err}");

    let books_dir = tmp.path().join("books");
    let covers_dir = tmp.path().join("covers");
    let old_books = tmp.path().join("books_old_12345");
    fs::create_dir_all(&old_books).expect("old books");
    fs::create_dir_all(&covers_dir).expect("covers dir");
    fs::write(old_books.join("Recovered.epub"), b"saved").expect("seed old book");
    fs::write(covers_dir.join("orphan.png.restore_tmp"), b"tmp").expect("seed tmp");

    let cleaned = cleanup_interrupted_restore_paths(&books_dir, &covers_dir);
    assert!(cleaned >= 2);
    assert_eq!(
        fs::read(books_dir.join("Recovered.epub")).expect("recovered book"),
        b"saved"
    );
    assert!(!covers_dir.join("orphan.png.restore_tmp").exists());
}
