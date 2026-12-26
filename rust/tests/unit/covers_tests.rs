use std::fs::File;
use std::io::{Cursor, Write};

use image::ImageFormat;

use crate::api::covers::extract_cover;

fn make_pixel_bomb_jpeg() -> Vec<u8> {
    let mut bomb = Vec::new();
    bomb.extend_from_slice(&[0xFF, 0xD8]); // SOI
    bomb.extend_from_slice(&[
        0xFF, 0xC0, 0x00, 0x11, 0x08, // SOF0, precision=8
        0xFF, 0xFF, // height = 65535
        0xFF, 0xFF, // width = 65535
        0x03, // 3 components
        0x01, 0x11, 0x00,
        0x02, 0x11, 0x00,
        0x03, 0x11, 0x00,
    ]);
    bomb.extend_from_slice(&[0xFF, 0xD9]); // EOI
    bomb
}

#[test]
fn extract_cover_never_falls_back_to_raw_writes_for_pixel_bomb_cbz_or_epub() {
    let tmp_root = std::env::temp_dir().join(format!(
        "ferrous_cover_bomb_test_{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&tmp_root);
    std::fs::create_dir_all(&tmp_root).expect("create temp dir");

    let bomb_jpeg = make_pixel_bomb_jpeg();

    // CBZ with pixel-bomb cover
    let cbz_path = tmp_root.join("bomb.cbz");
    let cbz_out = tmp_root.join("cbz_cover.png");
    {
        let file = File::create(&cbz_path).expect("create cbz");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default();
        zip.start_file("001.jpg", opts).unwrap();
        zip.write_all(&bomb_jpeg).unwrap();
        zip.finish().unwrap();
    }
    let cbz_err = extract_cover(
        cbz_path.to_string_lossy().into_owned(),
        cbz_out.to_string_lossy().into_owned(),
    )
    .expect_err("pixel-bomb CBZ cover must be rejected");
    assert!(
        !cbz_out.exists(),
        "raw pixel-bomb bytes must never be written to save_path (err was: {cbz_err})"
    );

    // EPUB with pixel-bomb cover in OPF + root
    let epub_path = tmp_root.join("bomb.epub");
    let epub_out = tmp_root.join("epub_cover.png");
    {
        let file = File::create(&epub_path).expect("create epub");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default();
        zip.start_file("META-INF/container.xml", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#).unwrap();
        zip.start_file("content.opf", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><manifest><item id="c" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/></manifest><spine/></package>"#).unwrap();
        zip.start_file("cover.jpg", opts).unwrap();
        zip.write_all(&bomb_jpeg).unwrap();
        zip.finish().unwrap();
    }
    let epub_err = extract_cover(
        epub_path.to_string_lossy().into_owned(),
        epub_out.to_string_lossy().into_owned(),
    )
    .expect_err("pixel-bomb EPUB cover must be rejected");
    assert!(
        !epub_out.exists(),
        "raw pixel-bomb bytes must never be written for EPUB (err was: {epub_err})"
    );

    // Sanity check: valid small PNG cover succeeds and writes a thumbnail
    let valid_cbz = tmp_root.join("valid.cbz");
    let valid_out = tmp_root.join("valid_cover.png");
    let mut png_bytes = Cursor::new(Vec::new());
    image::DynamicImage::ImageRgb8(image::RgbImage::new(16, 16))
        .write_to(&mut png_bytes, ImageFormat::Png)
        .expect("encode png");
    {
        let file = File::create(&valid_cbz).expect("create valid cbz");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default();
        zip.start_file("001.png", opts).unwrap();
        zip.write_all(&png_bytes.into_inner()).unwrap();
        zip.finish().unwrap();
    }
    extract_cover(
        valid_cbz.to_string_lossy().into_owned(),
        valid_out.to_string_lossy().into_owned(),
    )
    .expect("valid CBZ cover must succeed");
    assert!(valid_out.exists());

    let _ = std::fs::remove_dir_all(&tmp_root);
}

#[test]
fn extract_cover_supports_gif_and_skips_macos_metadata_and_corrupt_cbz_candidates() {
    let tmp_root = std::env::temp_dir().join(format!(
        "ferrous_cover_gif_macos_test_{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&tmp_root);
    std::fs::create_dir_all(&tmp_root).expect("create temp dir");

    let mut gif_cursor = Cursor::new(Vec::new());
    image::DynamicImage::ImageRgb8(image::RgbImage::new(24, 16))
        .write_to(&mut gif_cursor, ImageFormat::Gif)
        .expect("encode gif cover");
    let gif_bytes = gif_cursor.into_inner();

    // Case 1: CBZ containing macOS __MACOSX/._*, root ._*, a directory ending in .jpg/,
    // a corrupt earlier candidate, and a valid GIF cover (lowercase filename sorting after '_').
    let cbz_path = tmp_root.join("macos_gif.cbz");
    let cbz_out = tmp_root.join("macos_gif_cover.png");
    {
        let file = File::create(&cbz_path).expect("create cbz");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default();
        zip.add_directory("folder.jpg/", opts).unwrap();
        zip.start_file("__MACOSX/._page01.jpg", opts).unwrap();
        zip.write_all(b"AppleDouble junk").unwrap();
        zip.start_file("._page01.jpg", opts).unwrap();
        zip.write_all(b"AppleDouble junk").unwrap();
        zip.start_file("000_corrupt.jpg", opts).unwrap();
        zip.write_all(b"not a valid jpeg").unwrap();
        zip.start_file("page01.gif", opts).unwrap();
        zip.write_all(&gif_bytes).unwrap();
        zip.finish().unwrap();
    }
    extract_cover(
        cbz_path.to_string_lossy().into_owned(),
        cbz_out.to_string_lossy().into_owned(),
    )
    .expect("GIF cover must decode and skip __MACOSX/._* and corrupt candidates");
    assert!(cbz_out.exists());

    // Case 2: EPUB with a valid GIF cover referenced by OPF.
    let epub_path = tmp_root.join("gif_cover.epub");
    let epub_out = tmp_root.join("epub_gif_cover.png");
    {
        let file = File::create(&epub_path).expect("create epub");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default();
        zip.start_file("META-INF/container.xml", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#).unwrap();
        zip.start_file("content.opf", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><manifest><item id="c" href="cover.gif" media-type="image/gif" properties="cover-image"/></manifest><spine/></package>"#).unwrap();
        zip.start_file("cover.gif", opts).unwrap();
        zip.write_all(&gif_bytes).unwrap();
        zip.finish().unwrap();
    }
    extract_cover(
        epub_path.to_string_lossy().into_owned(),
        epub_out.to_string_lossy().into_owned(),
    )
    .expect("EPUB GIF cover must succeed");
    assert!(epub_out.exists());

    let _ = std::fs::remove_dir_all(&tmp_root);
}
