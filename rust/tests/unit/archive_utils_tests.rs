use std::io::{self, Write};

use crate::archive_utils::{
    is_ignored_archive_entry, mobile_rar_limits, path_to_file_uri, BoundedWriter,
    MAX_ARCHIVE_IMAGE_BYTES,
};

#[test]
fn bounded_writer_rejects_oversized_payload() {
    let mut buf = Vec::new();
    let mut writer = BoundedWriter::new(&mut buf, 8);
    writer.write_all(&[1, 2, 3, 4]).expect("within limit");
    let err = writer
        .write_all(&[5, 6, 7, 8, 9])
        .expect_err("must reject write exceeding limit");
    assert_eq!(err.kind(), io::ErrorKind::InvalidData);
    assert_eq!(buf.len(), 4);
}

#[test]
fn mobile_rar_limits_caps_dictionary_and_ppmd_arena() {
    let limits = mobile_rar_limits();
    assert_eq!(limits.max_dict_size, 32 * 1024 * 1024);
    assert_eq!(limits.max_ppmd_arena_size, 32 * 1024 * 1024);
    assert_eq!(limits.max_unpacked_size, MAX_ARCHIVE_IMAGE_BYTES);
    assert_eq!(limits.max_data_segment, MAX_ARCHIVE_IMAGE_BYTES);
}

#[test]
fn ignored_archive_entry_filters_macos_metadata_and_directories() {
    assert!(is_ignored_archive_entry("__MACOSX/._page01.jpg"));
    assert!(is_ignored_archive_entry("__MACOSX/comic/page01.jpg"));
    assert!(is_ignored_archive_entry("comic/__macosx/._001.png"));
    assert!(is_ignored_archive_entry("._page01.jpg"));
    assert!(is_ignored_archive_entry(r"vol1\._001.jpg"));
    assert!(is_ignored_archive_entry("folder/sub.jpg/"));
    assert!(is_ignored_archive_entry(r"folder\sub.jpg\"));
    assert!(is_ignored_archive_entry(""));

    assert!(!is_ignored_archive_entry("page01.jpg"));
    assert!(!is_ignored_archive_entry("_page01.jpg"));
    assert!(!is_ignored_archive_entry("vol1/001.gif"));
    assert!(!is_ignored_archive_entry("vol1/a._b.png"));
}

#[test]
fn path_to_file_uri_handles_posix_windows_unc_and_special_chars() {
    assert_eq!(
        path_to_file_uri("/tmp/docx_media/book1/word/media/image1.png"),
        "file:///tmp/docx_media/book1/word/media/image1.png"
    );
    assert_eq!(
        path_to_file_uri(r"C:\Users\me\docx_media\book1\word\media\fig #1?v=2.png"),
        "file:///C:/Users/me/docx_media/book1/word/media/fig%20%231%3Fv%3D2.png"
    );
    assert_eq!(
        path_to_file_uri(r"\\fileserver\books\my #1.png"),
        "file://fileserver/books/my%20%231.png"
    );
    assert_eq!(
        path_to_file_uri("/tmp/a%2e%2e/pic\" onerror=\"alert(1).png"),
        "file:///tmp/a%252e%252e/pic%22%20onerror%3D%22alert%281%29.png"
    );
}
