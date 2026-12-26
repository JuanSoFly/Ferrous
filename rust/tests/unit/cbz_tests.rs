use std::fs::File;
use std::io::{Cursor, Write};

use crate::api::cbz::{
    decode_and_process_image, evict_cbz_archive, get_archive_lock, get_cbz_page,
    get_cbz_page_names, get_cbz_page_raw, inspect_image_dimensions, is_image_file,
    prune_archive_locks, SolidRarByteCache, ARCHIVE_LOCKS,
};

fn make_test_image_bytes(w: u32, h: u32, format: image::ImageFormat) -> Vec<u8> {
    let img = image::RgbImage::from_fn(w, h, |x, y| {
        image::Rgb([(x % 256) as u8, (y % 256) as u8, 128])
    });
    let mut cursor = Cursor::new(Vec::new());
    image::DynamicImage::ImageRgb8(img)
        .write_to(&mut cursor, format)
        .expect("encode test image");
    cursor.into_inner()
}

#[test]
fn test_is_image_file() {
    assert!(is_image_file("page.jpg"));
    assert!(is_image_file("PAGE.PNG"));
    assert!(is_image_file("test.webp"));
    assert!(!is_image_file("readme.txt"));
    assert!(!is_image_file("folder/"));
}

#[test]
fn downscales_jpeg_and_png_to_requested_max_width() {
    let jpeg_bytes = make_test_image_bytes(800, 600, image::ImageFormat::Jpeg);
    let thumb = decode_and_process_image(&jpeg_bytes, Some(220)).expect("decode jpeg thumb");
    assert_eq!(thumb.width, 220);
    assert_eq!(thumb.height, 165);
    assert_eq!(thumb.rgba_bytes.len(), (220 * 165 * 4) as usize);

    let full = decode_and_process_image(&jpeg_bytes, None).expect("decode jpeg full");
    assert_eq!(full.width, 800);
    assert_eq!(full.height, 600);

    let no_upscale =
        decode_and_process_image(&jpeg_bytes, Some(1200)).expect("decode jpeg no upscale");
    assert_eq!(no_upscale.width, 800);
    assert_eq!(no_upscale.height, 600);

    let png_bytes = make_test_image_bytes(600, 400, image::ImageFormat::Png);
    let png_thumb = decode_and_process_image(&png_bytes, Some(220)).expect("decode png thumb");
    assert_eq!(png_thumb.width, 220);
    assert_eq!(png_thumb.height, 147);
    assert_eq!(png_thumb.rgba_bytes.len(), (220 * 147 * 4) as usize);

    let zero_max = decode_and_process_image(&png_bytes, Some(0)).expect("zero max width");
    assert_eq!(zero_max.width, 600);
    assert_eq!(zero_max.height, 400);
}

#[test]
fn empty_cbz_archive_returns_error_without_underflow() {
    let tmp_path = std::env::temp_dir().join(format!(
        "ferrous_empty_cbz_test_{}.cbz",
        std::process::id()
    ));
    {
        let file = File::create(&tmp_path).expect("create temp cbz");
        let mut zip = zip::ZipWriter::new(file);
        let options = zip::write::SimpleFileOptions::default();
        zip.start_file("readme.txt", options).expect("start file");
        zip.write_all(b"no images here").expect("write txt");
        zip.finish().expect("finish zip");
    }

    let err = get_cbz_page(tmp_path.to_string_lossy().into_owned(), 0, Some(220))
        .expect_err("empty archive must return Err instead of panicking");
    assert!(err.to_string().contains("no supported images"), "got: {err}");
    let _ = std::fs::remove_file(&tmp_path);
}

#[test]
fn archive_locks_prune_evicted_idle_entries() {
    let prefix = format!("__test_prune_{}_", std::process::id());
    let evicted = format!("{prefix}evicted.cbz");
    let active = format!("{prefix}active.cbz");
    let _ = get_archive_lock(&evicted);
    let _active_guard_ref = get_archive_lock(&active);

    prune_archive_locks(Some(&evicted), &active);

    let map = ARCHIVE_LOCKS.get().expect("locks initialized");
    let locks = map.lock().unwrap_or_else(|p| p.into_inner());
    assert!(!locks.contains_key(&evicted), "idle evicted lock must be pruned");
    assert!(locks.contains_key(&active), "active lock must be kept");
}

#[test]
fn rejects_jpeg_pixel_bomb_before_allocating_frame_buffer() {
    // Minimal JPEG stream declaring 65535x65535 progressive frame (SOF2) so IDCT scaling
    // cannot shrink it and full decode would otherwise attempt ~12.8 GiB allocation.
    let mut bomb_jpeg = Vec::new();
    bomb_jpeg.extend_from_slice(&[0xFF, 0xD8]); // SOI
    // SOF2 marker (progressive DCT), length = 17 (3 components)
    bomb_jpeg.extend_from_slice(&[
        0xFF, 0xC2, 0x00, 0x11, 0x08, // precision=8
        0xFF, 0xFF, // height = 65535
        0xFF, 0xFF, // width = 65535
        0x03, // 3 components
        0x01, 0x11, 0x00, // Y
        0x02, 0x11, 0x00, // Cb
        0x03, 0x11, 0x00, // Cr
    ]);
    bomb_jpeg.extend_from_slice(&[0xFF, 0xD9]); // EOI

    let err_full = decode_and_process_image(&bomb_jpeg, None)
        .expect_err("65535x65535 JPEG must be rejected when max_width is None");
    assert!(
        err_full.to_string().contains("exceed maximum allowed"),
        "got: {err_full}"
    );

    let err_scaled = decode_and_process_image(&bomb_jpeg, Some(1000))
        .expect_err("65535x65535 progressive JPEG must be rejected even with max_width");
    assert!(
        err_scaled.to_string().contains("exceed maximum allowed"),
        "got: {err_scaled}"
    );
}

#[test]
fn ultra_wide_thin_strip_jpeg_preserves_requested_width_during_idct_scale() {
    // Regression test for jpeg_decoder::choose_idct_size using `||`:
    // 4000x2 with max_width=2000 previously picked 1/8 scaling (500x1) instead of 1/2 (2000x1).
    let strip_bytes = make_test_image_bytes(4000, 2, image::ImageFormat::Jpeg);
    let decoded = decode_and_process_image(&strip_bytes, Some(2000))
        .expect("decode ultra-wide thin strip");
    assert_eq!(decoded.width, 2000);
    assert_eq!(decoded.height, 1);
}

#[test]
fn decodes_gif_and_ignores_macos_metadata_entries_in_cbz() {
    let gif_bytes = make_test_image_bytes(40, 20, image::ImageFormat::Gif);
    let decoded = decode_and_process_image(&gif_bytes, Some(20)).expect("decode gif");
    assert_eq!(decoded.width, 20);
    assert_eq!(decoded.height, 10);

    let tmp_path = std::env::temp_dir().join(format!(
        "ferrous_macos_gif_cbz_test_{}.cbz",
        std::process::id()
    ));
    {
        let file = File::create(&tmp_path).expect("create temp cbz");
        let mut zip = zip::ZipWriter::new(file);
        let options = zip::write::SimpleFileOptions::default();
        zip.add_directory("dir.png/", options).unwrap();
        zip.start_file("__MACOSX/._page01.gif", options).unwrap();
        zip.write_all(b"AppleDouble junk").unwrap();
        zip.start_file("._page01.gif", options).unwrap();
        zip.write_all(b"AppleDouble junk").unwrap();
        zip.start_file("page01.gif", options).unwrap();
        zip.write_all(&gif_bytes).unwrap();
        zip.finish().unwrap();
    }

    let path_str = tmp_path.to_string_lossy().into_owned();
    let names = get_cbz_page_names(path_str.clone()).expect("list page names");
    assert_eq!(names, vec!["page01.gif".to_string()]);

    let page = get_cbz_page(path_str.clone(), 0, None).expect("decode gif page from cbz");
    assert_eq!(page.width, 40);
    assert_eq!(page.height, 20);
    assert!(evict_cbz_archive(path_str));
    let _ = std::fs::remove_file(&tmp_path);
}

#[test]
fn pooled_cbz_stored_and_deflated_raw_extraction_and_eviction() {
    let page0_jpeg = make_test_image_bytes(320, 480, image::ImageFormat::Jpeg);
    let page1_png = make_test_image_bytes(640, 400, image::ImageFormat::Png);

    let tmp_path = std::env::temp_dir().join(format!(
        "ferrous_pooled_stored_deflated_{}.cbz",
        std::process::id()
    ));
    {
        let file = File::create(&tmp_path).expect("create temp cbz");
        let mut zip = zip::ZipWriter::new(file);
        let stored_opts = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Stored);
        let deflated_opts = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Deflated);

        // Write out of alphabetical order to verify sorted index mapping
        zip.start_file("02_deflated.png", deflated_opts).unwrap();
        zip.write_all(&page1_png).unwrap();
        zip.start_file("01_stored.jpg", stored_opts).unwrap();
        zip.write_all(&page0_jpeg).unwrap();
        zip.finish().unwrap();
    }

    let path_str = tmp_path.to_string_lossy().into_owned();
    let names = get_cbz_page_names(path_str.clone()).expect("list names");
    assert_eq!(
        names,
        vec!["01_stored.jpg".to_string(), "02_deflated.png".to_string()]
    );

    // Repeated and random reads hit pooled archive cleanly
    for _ in 0..3 {
        let raw1 = get_cbz_page_raw(path_str.clone(), 1).expect("read deflated page");
        assert_eq!(raw1.orig_width, 640);
        assert_eq!(raw1.orig_height, 400);
        assert_eq!(raw1.bytes, page1_png);

        let raw0 = get_cbz_page_raw(path_str.clone(), 0).expect("read stored page");
        assert_eq!(raw0.orig_width, 320);
        assert_eq!(raw0.orig_height, 480);
        assert_eq!(raw0.bytes, page0_jpeg);
    }

    // Eviction returns true once, then false, and releases file handles for removal
    assert!(evict_cbz_archive(path_str.clone()));
    assert!(!evict_cbz_archive(path_str));
    std::fs::remove_file(&tmp_path).expect("remove file after eviction");
}

#[test]
fn raw_header_inspection_rejects_jpeg_pixel_bomb_without_decoding() {
    let mut bomb_jpeg = Vec::new();
    bomb_jpeg.extend_from_slice(&[0xFF, 0xD8]);
    bomb_jpeg.extend_from_slice(&[
        0xFF, 0xC2, 0x00, 0x11, 0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0x03, 0x01, 0x11, 0x00, 0x02, 0x11,
        0x00, 0x03, 0x11, 0x00,
    ]);
    bomb_jpeg.extend_from_slice(&[0xFF, 0xD9]);

    let err = inspect_image_dimensions(&bomb_jpeg)
        .expect_err("65535x65535 JPEG header must be rejected before returning raw bytes");
    assert!(
        err.to_string().contains("exceed maximum allowed"),
        "got: {err}"
    );

    let tmp_path = std::env::temp_dir().join(format!(
        "ferrous_raw_bomb_cbz_{}.cbz",
        std::process::id()
    ));
    {
        let file = File::create(&tmp_path).expect("create temp cbz");
        let mut zip = zip::ZipWriter::new(file);
        let options = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Stored);
        zip.start_file("bomb.jpg", options).unwrap();
        zip.write_all(&bomb_jpeg).unwrap();
        zip.finish().unwrap();
    }

    let path_str = tmp_path.to_string_lossy().into_owned();
    let raw_err = get_cbz_page_raw(path_str.clone(), 0)
        .expect_err("get_cbz_page_raw must reject pixel bomb");
    assert!(
        raw_err.to_string().contains("exceed maximum allowed"),
        "got: {raw_err}"
    );
    let _ = evict_cbz_archive(path_str);
    let _ = std::fs::remove_file(&tmp_path);
}

#[test]
fn solid_rar_byte_cache_enforces_budget_and_protects_target_page() {
    let mut cache = SolidRarByteCache::new(100);

    // Insert 3 pages of 40 bytes each while advancing toward page 2
    cache.insert(0, vec![0u8; 40], 2);
    cache.insert(1, vec![1u8; 40], 2);
    assert_eq!(cache.cached_bytes(), 80);
    assert_eq!(cache.len(), 2);

    // Inserting page 2 (40 bytes -> 120 > 100) must evict oldest page 0
    cache.insert(2, vec![2u8; 40], 2);
    assert!(cache.cached_bytes() <= 100);
    assert!(cache.get(0).is_none());
    assert!(cache.get(1).is_some());
    assert!(cache.get(2).is_some());

    // Touching page 1 makes page 1 MRU; inserting page 3 with protect_page=2 evicts page 1, keeping protected page 2
    let _ = cache.get(1);
    cache.insert(3, vec![3u8; 40], 2);
    assert!(cache.cached_bytes() <= 100);
    assert!(cache.get(2).is_some(), "protected target page must survive eviction");
    assert!(cache.get(3).is_some());
}
