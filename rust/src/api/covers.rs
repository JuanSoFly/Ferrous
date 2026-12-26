use crate::api::pdf::{load_pdf_document, with_pdfium};
use crate::archive_utils::{
    is_ignored_archive_entry, mobile_rar_limits, BoundedWriter, MAX_ARCHIVE_IMAGE_BYTES,
    MAX_INITIAL_CAPACITY_BYTES,
};
use crate::timed;
use anyhow::{Context, Result};
use image::{imageops::FilterType, GenericImageView, ImageFormat};
use regex::Regex;
use std::fs::File;
use std::io::{BufReader, Cursor, Read, Seek};
use std::path::Path;
use std::sync::LazyLock;
use unrar_rs::RarArchive;
use zip::ZipArchive;

/// Maximum decoded pixel count allowed for cover thumbnails (50 MP).
const MAX_COVER_IMAGE_PIXELS: u64 = 50_000_000;
/// Maximum heap allocation `image` crate decoders may make for cover thumbnails (200 MiB).
const MAX_COVER_IMAGE_ALLOC_BYTES: u64 = 200 * 1024 * 1024;

static HTML_IMG_SELECTOR: LazyLock<scraper::Selector> =
    LazyLock::new(|| scraper::Selector::parse("img").expect("valid img selector"));
static HTML_SVG_IMAGE_SELECTOR: LazyLock<scraper::Selector> =
    LazyLock::new(|| scraper::Selector::parse("image").expect("valid image selector"));
static HTML_OBJECT_SELECTOR: LazyLock<scraper::Selector> =
    LazyLock::new(|| scraper::Selector::parse("object").expect("valid object selector"));
static HTML_IMAGE_REF_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?i)<(?:img|image)\s+[^>]*?(?:src|href|xlink:href)\s*=\s*["']([^"']+)["']"#)
        .expect("valid HTML image ref regex")
});

fn read_bounded_zip_entry(entry: zip::read::ZipFile<'_>) -> Result<Vec<u8>> {
    let entry_name = entry.name().to_string();
    let declared_size = entry.size();
    if declared_size > MAX_ARCHIVE_IMAGE_BYTES {
        return Err(anyhow::anyhow!(
            "Zip entry '{}' exceeds maximum allowed size ({} > {} bytes)",
            entry_name,
            declared_size,
            MAX_ARCHIVE_IMAGE_BYTES
        ));
    }
    let initial_cap = usize::try_from(declared_size)
        .unwrap_or(MAX_INITIAL_CAPACITY_BYTES)
        .min(MAX_INITIAL_CAPACITY_BYTES);
    let mut buffer = Vec::with_capacity(initial_cap);
    entry
        .take(MAX_ARCHIVE_IMAGE_BYTES + 1)
        .read_to_end(&mut buffer)
        .with_context(|| format!("Failed to read zip entry: {entry_name}"))?;
    if buffer.len() as u64 > MAX_ARCHIVE_IMAGE_BYTES {
        return Err(anyhow::anyhow!(
            "Zip entry '{}' exceeded maximum allowed size ({} bytes)",
            entry_name,
            MAX_ARCHIVE_IMAGE_BYTES
        ));
    }
    Ok(buffer)
}

fn percent_decode_to_string(input: &str) -> String {
    let bytes = input.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let Ok(hex) = std::str::from_utf8(&bytes[i + 1..i + 3]) {
                if let Ok(value) = u8::from_str_radix(hex, 16) {
                    out.push(value);
                    i += 3;
                    continue;
                }
            }
        }
        if bytes[i] == b'+' {
            out.push(b' ');
        } else {
            out.push(bytes[i]);
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).to_string()
}

fn normalize_zip_path(path: &str) -> String {
    let mut parts: Vec<&str> = Vec::new();
    let normalized = path.replace('\\', "/");
    for segment in normalized.split('/') {
        if segment.is_empty() || segment == "." {
            continue;
        }
        if segment == ".." {
            parts.pop();
            continue;
        }
        parts.push(segment);
    }
    parts.join("/")
}

fn strip_fragment_and_query(href: &str) -> &str {
    href.split('#')
        .next()
        .unwrap_or(href)
        .split('?')
        .next()
        .unwrap_or(href)
}

fn resolve_epub_href(base_file: &str, href: &str) -> String {
    let cleaned = percent_decode_to_string(strip_fragment_and_query(href).trim());
    if cleaned.starts_with("http://") || cleaned.starts_with("https://") {
        return cleaned;
    }

    let joined = if cleaned.starts_with('/') {
        cleaned.trim_start_matches('/').to_string()
    } else {
        let base_dir = Path::new(base_file)
            .parent()
            .and_then(|p| p.to_str())
            .unwrap_or("");
        if base_dir.is_empty() {
            cleaned
        } else {
            format!("{base_dir}/{cleaned}")
        }
    };

    normalize_zip_path(&joined)
}

fn is_supported_image_path(path: &str) -> bool {
    let name = path.to_lowercase();
    name.ends_with(".jpg")
        || name.ends_with(".jpeg")
        || name.ends_with(".png")
        || name.ends_with(".webp")
        || name.ends_with(".gif")
}

fn find_zip_entry_case_insensitive<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    wanted: &str,
) -> Option<String> {
    let wanted_lower = wanted.to_lowercase();
    for i in 0..archive.len() {
        let entry = match archive.by_index(i) {
            Ok(entry) => entry,
            Err(_) => continue,
        };
        let name = entry.name().to_string();
        if name.to_lowercase() == wanted_lower {
            return Some(name);
        }
    }
    None
}

fn read_zip_bytes<R: Read + Seek>(archive: &mut ZipArchive<R>, name: &str) -> Result<Vec<u8>> {
    if let Ok(file) = archive.by_name(name) {
        return read_bounded_zip_entry(file);
    }

    if let Some(actual) = find_zip_entry_case_insensitive(archive, name) {
        let file = archive
            .by_name(&actual)
            .with_context(|| format!("Failed to open zip entry: {actual}"))?;
        return read_bounded_zip_entry(file);
    }

    Err(anyhow::anyhow!("Zip entry not found: {}", name))
}

fn read_zip_string<R: Read + Seek>(archive: &mut ZipArchive<R>, name: &str) -> Result<String> {
    let bytes = read_zip_bytes(archive, name)?;
    Ok(String::from_utf8_lossy(&bytes).to_string())
}

fn extract_first_image_ref_from_html(html: &str) -> Option<String> {
    let doc = scraper::Html::parse_document(html);

    for img in doc.select(&HTML_IMG_SELECTOR) {
        for (name, val) in img.value().attrs() {
            if name.eq_ignore_ascii_case("src") {
                let s = val.trim();
                if !s.is_empty() {
                    return Some(s.to_string());
                }
            }
        }
    }

    for img in doc.select(&HTML_SVG_IMAGE_SELECTOR) {
        for (name, val) in img.value().attrs() {
            let name_lower = name.to_ascii_lowercase();
            if name_lower == "href" || name_lower.ends_with("href") || name_lower == "src" {
                let s = val.trim();
                if !s.is_empty() {
                    return Some(s.to_string());
                }
            }
        }
    }

    for obj in doc.select(&HTML_OBJECT_SELECTOR) {
        if let Some(data) = obj.value().attr("data") {
            let s = data.trim();
            if is_supported_image_path(s) {
                return Some(s.to_string());
            }
        }
    }

    if let Some(caps) = HTML_IMAGE_REF_RE.captures(html) {
        if let Some(m) = caps.get(1) {
            let s = m.as_str().trim();
            if !s.is_empty() {
                return Some(s.to_string());
            }
        }
    }

    None
}

#[hotpath::measure]
pub fn extract_cover(book_path: String, save_path: String) -> Result<String> {
    timed!("extract_cover", {
        let format = book_path.split('.').next_back().unwrap_or("").to_lowercase();
        match format.as_str() {
            "pdf" => extract_pdf_cover(&book_path, &save_path),
            "epub" => extract_epub_cover(&book_path, &save_path),
            "cbz" | "cbr" => extract_cbz_cover(&book_path, &save_path),
            "mobi" | "azw" | "azw3" => extract_mobi_cover(&book_path, &save_path),
            _ => Err(anyhow::anyhow!("Unsupported format for cover extraction: {}", format)),
        }
    })
}

fn extract_pdf_cover(book_path: &str, save_path: &str) -> Result<String> {
    with_pdfium(|pdfium| {
        let doc = load_pdf_document(pdfium, book_path)?;

        let page = doc
            .pages()
            .get(0)
            .map_err(|e| anyhow::anyhow!("Failed to get first page: {:?}", e))?;

        let page_w = page.width().value;
        let page_h = page.height().value;
        if !page_w.is_finite() || !page_h.is_finite() || page_w <= 0.0 || page_h <= 0.0 {
            return Err(anyhow::anyhow!(
                "Invalid PDF page dimensions: {}x{}",
                page_w,
                page_h
            ));
        }

        let bitmap = page
            .render_with_config(
                &pdfium_render::prelude::PdfRenderConfig::new()
                    .set_target_width(300)
                    .set_maximum_height(2000),
            )
            .map_err(|e| anyhow::anyhow!("Failed to render page: {:?}", e))?;

        let img = bitmap.as_image();
        img.save_with_format(save_path, ImageFormat::Png)
            .context("Failed to save PDF cover")?;

        Ok(save_path.to_string())
    })
}

fn extract_epub_cover(book_path: &str, save_path: &str) -> Result<String> {
    let file = File::open(book_path).context("Failed to open EPUB file")?;
    let reader = BufReader::new(file);
    let mut archive = ZipArchive::new(reader).context("Failed to read EPUB archive")?;

    if let Ok(saved) = extract_epub_cover_from_opf(&mut archive, save_path) {
        return Ok(saved);
    }

    let possible_cover_paths = [
        "cover.jpg",
        "cover.jpeg",
        "cover.png",
        "cover.webp",
        "cover.gif",
        "OEBPS/cover.jpg",
        "OEBPS/cover.jpeg",
        "OEBPS/cover.png",
        "OEBPS/cover.webp",
        "OEBPS/cover.gif",
        "OEBPS/images/cover.jpg",
        "OEBPS/images/cover.jpeg",
        "OEBPS/images/cover.png",
        "OEBPS/images/cover.webp",
        "OEBPS/images/cover.gif",
        "OPS/cover.jpg",
        "OPS/cover.jpeg",
        "OPS/cover.png",
        "OPS/cover.webp",
        "OPS/cover.gif",
        "Images/cover.jpg",
        "Images/cover.jpeg",
        "Images/cover.png",
        "Images/cover.webp",
        "Images/cover.gif",
    ];

    for cover_path in &possible_cover_paths {
        if let Ok(entry) = archive.by_name(cover_path) {
            if let Ok(buffer) = read_bounded_zip_entry(entry) {
                if let Ok(saved) = save_cover_thumbnail(&buffer, save_path) {
                    return Ok(saved);
                }
            }
        }
    }

    for i in 0..archive.len() {
        let entry = archive.by_index(i)?;
        if entry.is_dir() || is_ignored_archive_entry(entry.name()) {
            continue;
        }
        let name = entry.name().to_lowercase();

        if (name.contains("cover") || name.contains("title"))
            && (name.ends_with(".jpg")
                || name.ends_with(".jpeg")
                || name.ends_with(".png")
                || name.ends_with(".webp")
                || name.ends_with(".gif"))
        {
            if let Ok(buffer) = read_bounded_zip_entry(entry) {
                if let Ok(saved) = save_cover_thumbnail(&buffer, save_path) {
                    return Ok(saved);
                }
            }
        }
    }

    // Fallback: take the first supported image found anywhere in the archive
    for i in 0..archive.len() {
        if let Ok(entry) = archive.by_index(i) {
            if entry.is_dir() || is_ignored_archive_entry(entry.name()) {
                continue;
            }
            let name = entry.name().to_lowercase();
            if is_supported_image_path(&name) {
                if let Ok(buffer) = read_bounded_zip_entry(entry) {
                    if let Ok(saved) = save_cover_thumbnail(&buffer, save_path) {
                        return Ok(saved);
                    }
                }
            }
        }
    }

    Err(anyhow::anyhow!("No valid cover image found in EPUB"))
}

fn extract_epub_cover_from_opf<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    save_path: &str,
) -> Result<String> {
    let container_xml = read_zip_string(archive, "META-INF/container.xml")
        .context("Missing META-INF/container.xml")?;
    let container_doc = roxmltree::Document::parse(&container_xml)
        .context("Failed to parse META-INF/container.xml")?;

    let mut opf_path: Option<String> = None;
    for node in container_doc.descendants().filter(|n| n.is_element()) {
        if node.tag_name().name() != "rootfile" {
            continue;
        }
        if let Some(full) = node.attribute("full-path") {
            if !full.trim().is_empty() {
                opf_path = Some(normalize_zip_path(full.trim()));
                break;
            }
        }
    }

    let opf_path = opf_path.context("No OPF rootfile found in container.xml")?;
    let opf_xml = read_zip_string(archive, &opf_path)
        .with_context(|| format!("Failed to read OPF: {opf_path}"))?;
    let opf_doc = roxmltree::Document::parse(&opf_xml).context("Failed to parse OPF")?;

    #[derive(Clone, Debug)]
    struct ManifestItem {
        id: String,
        href: String,
        media_type: Option<String>,
        properties: Option<String>,
    }

    let mut manifest: Vec<ManifestItem> = Vec::new();
    for node in opf_doc.descendants().filter(|n| n.is_element()) {
        if node.tag_name().name() != "item" {
            continue;
        }
        let id = node.attribute("id").unwrap_or("").trim();
        let href = node.attribute("href").unwrap_or("").trim();
        if id.is_empty() || href.is_empty() {
            continue;
        }
        manifest.push(ManifestItem {
            id: id.to_string(),
            href: href.to_string(),
            media_type: node.attribute("media-type").map(|s| s.trim().to_string()),
            properties: node.attribute("properties").map(|s| s.trim().to_string()),
        });
    }

    let is_image_item = |item: &ManifestItem| -> bool {
        if let Some(mt) = &item.media_type {
            if mt.to_lowercase().starts_with("image/") {
                return true;
            }
        }
        is_supported_image_path(&item.href)
    };

    let save_from_href = |archive: &mut ZipArchive<R>, base: &str, href: &str| -> Result<String> {
        let resolved = resolve_epub_href(base, href);
        if resolved.starts_with("http://") || resolved.starts_with("https://") {
            return Err(anyhow::anyhow!("External cover ref not supported: {}", resolved));
        }
        let bytes = read_zip_bytes(archive, &resolved)
            .with_context(|| format!("Failed to read cover bytes: {resolved}"))?;
        save_cover_thumbnail(&bytes, save_path)
    };

    if let Some(item) = manifest.iter().find(|item| {
        is_image_item(item)
            && item
                .properties
                .as_deref()
                .unwrap_or("")
                .split_whitespace()
                .any(|p| p.eq_ignore_ascii_case("cover-image"))
    }) {
        return save_from_href(archive, &opf_path, &item.href);
    }

    let mut cover_id: Option<String> = None;
    for node in opf_doc.descendants().filter(|n| n.is_element()) {
        if node.tag_name().name() != "meta" {
            continue;
        }
        let name = node.attribute("name").unwrap_or("").trim();
        if !name.eq_ignore_ascii_case("cover") {
            continue;
        }
        if let Some(content) = node.attribute("content") {
            let content = content.trim();
            if !content.is_empty() {
                cover_id = Some(content.to_string());
                break;
            }
        }
    }

    if let Some(cover_id) = cover_id {
        if let Some(item) = manifest.iter().find(|item| item.id == cover_id) {
            if is_image_item(item) {
                if let Ok(saved) = save_from_href(archive, &opf_path, &item.href) {
                    return Ok(saved);
                }
            } else {
                let resolved = resolve_epub_href(&opf_path, &item.href);
                if let Ok(html) = read_zip_string(archive, &resolved) {
                    if let Some(img_href) = extract_first_image_ref_from_html(&html) {
                        if let Ok(saved) = save_from_href(archive, &resolved, &img_href) {
                            return Ok(saved);
                        }
                    }
                }
            }
        } else if let Some(item) = manifest.iter().find(|item| item.href == cover_id) {
            if is_image_item(item) {
                if let Ok(saved) = save_from_href(archive, &opf_path, &item.href) {
                    return Ok(saved);
                }
            }
        }
    }

    for node in opf_doc.descendants().filter(|n| n.is_element()) {
        if node.tag_name().name() != "reference" {
            continue;
        }
        let typ = node.attribute("type").unwrap_or("").trim();
        if !(typ.eq_ignore_ascii_case("cover") || typ.eq_ignore_ascii_case("title-page")) {
            continue;
        }
        let href = node.attribute("href").unwrap_or("").trim();
        if href.is_empty() {
            continue;
        }

        let resolved = resolve_epub_href(&opf_path, href);
        if resolved.starts_with("http://") || resolved.starts_with("https://") {
            continue;
        }

        if is_supported_image_path(&resolved) {
            if let Ok(saved) = save_from_href(archive, &opf_path, href) {
                return Ok(saved);
            }
        }

        let html = read_zip_string(archive, &resolved).ok();
        let Some(html) = html else {
            continue;
        };

        if let Some(img_href) = extract_first_image_ref_from_html(&html) {
            let cover_img_path = resolve_epub_href(&resolved, &img_href);
            if cover_img_path.starts_with("http://") || cover_img_path.starts_with("https://") {
                continue;
            }
            if let Ok(bytes) = read_zip_bytes(archive, &cover_img_path) {
                if let Ok(saved) = save_cover_thumbnail(&bytes, save_path) {
                    return Ok(saved);
                }
            }
        }
    }

    if let Some(item) = manifest.iter().find(|item| {
        if !is_image_item(item) {
            return false;
        }
        let id = item.id.to_lowercase();
        let href = item.href.to_lowercase();
        id.contains("cover") || href.contains("cover") || href.contains("title")
    }) {
        if let Ok(saved) = save_from_href(archive, &opf_path, &item.href) {
            return Ok(saved);
        }
    }

    // Spine fallback: inspect the first spine items (e.g. up to 3) for the first image
    let mut spine_idrefs: Vec<String> = Vec::new();
    for node in opf_doc.descendants().filter(|n| n.is_element()) {
        if node.tag_name().name() != "itemref" {
            continue;
        }
        if let Some(idref) = node.attribute("idref") {
            let idref = idref.trim();
            if !idref.is_empty() {
                spine_idrefs.push(idref.to_string());
            }
        }
    }

    for idref in spine_idrefs.iter().take(3) {
        if let Some(item) = manifest.iter().find(|item| item.id == *idref) {
            if is_image_item(item) {
                if let Ok(saved) = save_from_href(archive, &opf_path, &item.href) {
                    return Ok(saved);
                }
            } else {
                let resolved = resolve_epub_href(&opf_path, &item.href);
                if let Ok(html) = read_zip_string(archive, &resolved) {
                    if let Some(img_href) = extract_first_image_ref_from_html(&html) {
                        if let Ok(saved) = save_from_href(archive, &resolved, &img_href) {
                            return Ok(saved);
                        }
                    }
                }
            }
        }
    }

    // Manifest image fallback: the first image item in the manifest
    if let Some(item) = manifest.iter().find(|item| is_image_item(item)) {
        if let Ok(saved) = save_from_href(archive, &opf_path, &item.href) {
            return Ok(saved);
        }
    }

    Err(anyhow::anyhow!("No cover image found via OPF metadata"))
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

fn extract_cbz_cover(book_path: &str, save_path: &str) -> Result<String> {
    if is_rar_file(book_path) {
        if let Ok(saved) = extract_rar_cover(book_path, save_path) {
            return Ok(saved);
        }
    }

    match extract_zip_cover(book_path, save_path) {
        Ok(saved) => Ok(saved),
        Err(zip_err) => {
            extract_rar_cover(book_path, save_path)
                .with_context(|| format!("Failed to extract comic cover from ZIP ({}) or RAR", zip_err))
        }
    }
}

fn extract_zip_cover(book_path: &str, save_path: &str) -> Result<String> {
    let file = File::open(book_path).context("Failed to open CBZ file")?;
    let reader = BufReader::new(file);
    let mut archive = ZipArchive::new(reader).context("Failed to read CBZ archive")?;

    let mut image_names: Vec<String> = Vec::new();
    for i in 0..archive.len() {
        let entry = archive.by_index(i)?;
        let raw_name = entry.name();
        if entry.is_dir() || is_ignored_archive_entry(raw_name) {
            continue;
        }
        if is_supported_image_path(&raw_name.to_lowercase()) {
            image_names.push(raw_name.to_string());
        }
    }

    image_names.sort();

    if image_names.is_empty() {
        return Err(anyhow::anyhow!("No image found in CBZ"));
    }

    let mut last_err: Option<anyhow::Error> = None;
    for candidate in &image_names {
        let attempt = (|| -> Result<String> {
            let entry = archive.by_name(candidate)?;
            let buffer = read_bounded_zip_entry(entry)?;
            save_cover_thumbnail(&buffer, save_path)
        })();
        match attempt {
            Ok(saved) => return Ok(saved),
            Err(err) => last_err = Some(err),
        }
    }

    Err(last_err.unwrap_or_else(|| anyhow::anyhow!("No valid cover image found in CBZ")))
}

fn extract_rar_cover(book_path: &str, save_path: &str) -> Result<String> {
    let file = File::open(book_path).context("Failed to open CBR file")?;
    let mut archive = RarArchive::open(file).context("Failed to read RAR archive")?;
    archive.set_limits(mobile_rar_limits());

    let mut image_names: Vec<String> = archive
        .entries()
        .filter_map(|entry| {
            if entry.is_directory || is_ignored_archive_entry(&entry.name) {
                return None;
            }
            if is_supported_image_path(&entry.name.to_lowercase()) {
                Some(entry.name.clone())
            } else {
                None
            }
        })
        .collect();

    image_names.sort();

    if image_names.is_empty() {
        return Err(anyhow::anyhow!("No image found in CBR"));
    }

    let mut last_err: Option<anyhow::Error> = None;
    for candidate in &image_names {
        let attempt = (|| -> Result<String> {
            let member_index = archive
                .find_member_sanitized(candidate)
                .or_else(|| archive.find_member(candidate))
                .or_else(|| {
                    let norm = if candidate.contains('\\') {
                        candidate.replace('\\', "/")
                    } else {
                        candidate.clone()
                    };
                    for (idx, member) in archive.entries().enumerate() {
                        if member.name == *candidate {
                            return Some(idx);
                        }
                        if member.name.contains('\\') {
                            if member.name.replace('\\', "/") == norm {
                                return Some(idx);
                            }
                        } else if member.name == norm {
                            return Some(idx);
                        }
                    }
                    None
                })
                .ok_or_else(|| {
                    anyhow::anyhow!("Failed to find cover image in CBR archive: {}", candidate)
                })?;

            let expected_size = archive.entries().nth(member_index).and_then(|m| m.unpacked_size);
            if let Some(size) = expected_size {
                if size > MAX_ARCHIVE_IMAGE_BYTES {
                    return Err(anyhow::anyhow!(
                        "Cover entry '{}' exceeds maximum allowed size ({} > {} bytes)",
                        candidate,
                        size,
                        MAX_ARCHIVE_IMAGE_BYTES
                    ));
                }
            }

            let entry = archive
                .by_index(member_index)
                .context("Failed to access cover entry in RAR archive")?;

            let initial_cap = expected_size
                .and_then(|size| usize::try_from(size).ok())
                .unwrap_or(0)
                .min(MAX_INITIAL_CAPACITY_BYTES);
            let mut buffer = Vec::with_capacity(initial_cap);
            let max_bytes = usize::try_from(MAX_ARCHIVE_IMAGE_BYTES).unwrap_or(usize::MAX);
            let mut bounded = BoundedWriter::new(&mut buffer, max_bytes);
            entry.copy_to(&mut bounded)?;
            save_cover_thumbnail(&buffer, save_path)
        })();

        match attempt {
            Ok(saved) => return Ok(saved),
            Err(err) => last_err = Some(err),
        }
    }

    Err(last_err.unwrap_or_else(|| anyhow::anyhow!("No valid cover image found in CBR")))
}

fn save_cover_thumbnail(bytes: &[u8], save_path: &str) -> Result<String> {
    let (header_w, header_h) = image::ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .context("Failed to identify cover image format")?
        .into_dimensions()
        .context("Failed to read cover image dimensions")?;
    if header_w == 0 || header_h == 0 {
        return Err(anyhow::anyhow!("Cover image has zero dimensions"));
    }
    let pixels = u64::from(header_w)
        .checked_mul(u64::from(header_h))
        .ok_or_else(|| anyhow::anyhow!("Cover image dimensions overflow pixel count"))?;
    if pixels > MAX_COVER_IMAGE_PIXELS {
        return Err(anyhow::anyhow!(
            "Cover image dimensions {}x{} exceed maximum allowed {} pixels",
            header_w,
            header_h,
            MAX_COVER_IMAGE_PIXELS
        ));
    }

    let mut reader = image::ImageReader::new(Cursor::new(bytes))
        .with_guessed_format()
        .context("Failed to identify cover image format")?;
    let mut img_limits = image::Limits::default();
    img_limits.max_alloc = Some(MAX_COVER_IMAGE_ALLOC_BYTES);
    reader.limits(img_limits);
    let image = reader
        .decode()
        .map_err(|e| anyhow::anyhow!("Failed to decode cover image: {:?}", e))?;
    let (width, height) = image.dimensions();
    if width == 0 || height == 0 {
        return Err(anyhow::anyhow!("Cover image has zero dimensions"));
    }
    let max_dim = 360u32;
    let resized = if width > max_dim || height > max_dim {
        let scale = if width >= height {
            max_dim as f32 / width as f32
        } else {
            max_dim as f32 / height as f32
        };
        let new_width = (width as f32 * scale).round().max(1.0) as u32;
        let new_height = (height as f32 * scale).round().max(1.0) as u32;
        image.resize(new_width, new_height, FilterType::Triangle)
    } else {
        image
    };

    resized
        .save_with_format(save_path, ImageFormat::Png)
        .context("Failed to save cover thumbnail")?;
    Ok(save_path.to_string())
}

fn extract_mobi_cover(book_path: &str, save_path: &str) -> Result<String> {
    let data = std::fs::read(book_path).context("Failed to open MOBI file")?;
    if data.len() < 78 {
        return Err(anyhow::anyhow!("File too small for MOBI/PDB"));
    }
    let num_records = u16::from_be_bytes([data[76], data[77]]) as usize;
    if num_records == 0 || data.len() < 78 + num_records * 8 {
        return Err(anyhow::anyhow!("Invalid PDB record count"));
    }

    let get_record = |i: usize| -> Option<&[u8]> {
        if i >= num_records {
            return None;
        }
        let entry_offset = 78 + i * 8;
        let start = u32::from_be_bytes(data.get(entry_offset..entry_offset + 4)?.try_into().ok()?) as usize;
        let end = if i + 1 < num_records {
            let next_entry = 78 + (i + 1) * 8;
            u32::from_be_bytes(data.get(next_entry..next_entry + 4)?.try_into().ok()?) as usize
        } else {
            data.len()
        };
        if start <= end && end <= data.len() {
            Some(&data[start..end])
        } else {
            None
        }
    };

    let rec0 = get_record(0).ok_or_else(|| anyhow::anyhow!("Failed to read record 0"))?;
    if rec0.len() < 132 || rec0.get(16..20) != Some(b"MOBI") {
        return Err(anyhow::anyhow!("Invalid MOBI header in record 0"));
    }

    let first_image_index = u32::from_be_bytes(rec0[108..112].try_into()?) as usize;
    let mobi_header_len = u32::from_be_bytes(rec0[20..24].try_into()?) as usize;
    let exth_flags = u32::from_be_bytes(rec0[128..132].try_into()?);

    let mut cover_offset: Option<usize> = None;
    if (exth_flags & 0x40) != 0 && rec0.len() >= 16 + mobi_header_len + 12 {
        let exth_start = 16 + mobi_header_len;
        if rec0.get(exth_start..exth_start + 4) == Some(b"EXTH") {
            let count = u32::from_be_bytes(rec0[exth_start + 8..exth_start + 12].try_into()?) as usize;
            let mut curr = exth_start + 12;
            for _ in 0..count {
                if curr + 8 > rec0.len() {
                    break;
                }
                let rec_type = u32::from_be_bytes(rec0[curr..curr + 4].try_into()?);
                let rec_len = u32::from_be_bytes(rec0[curr + 4..curr + 8].try_into()?) as usize;
                if rec_len < 8 || curr + rec_len > rec0.len() {
                    break;
                }
                if rec_type == 201 {
                    // EXTH 201: CoverOffset
                    let val_bytes = &rec0[curr + 8..curr + rec_len];
                    let val = match val_bytes.len() {
                        4 => u32::from_be_bytes(val_bytes.try_into()?) as usize,
                        2 => u16::from_be_bytes(val_bytes.try_into()?) as usize,
                        1 => val_bytes[0] as usize,
                        _ => 0,
                    };
                    cover_offset = Some(val);
                    break;
                }
                curr += rec_len;
            }
        }
    }

    // Try target record first if specified
    if let Some(off) = cover_offset {
        let target_rec = first_image_index + off;
        if let Some(img_data) = get_record(target_rec) {
            if img_data.len() >= 4
                && (img_data.starts_with(&[0xFF, 0xD8, 0xFF])
                    || img_data.starts_with(&[0x89, 0x50, 0x4E, 0x47])
                    || img_data.starts_with(b"GIF8"))
            {
                if let Ok(saved) = save_cover_thumbnail(img_data, save_path) {
                    return Ok(saved);
                }
            }
        }
    }

    // Fallback: check first image record or nearby records
    if first_image_index < num_records {
        for idx in first_image_index..num_records.min(first_image_index + 10) {
            if let Some(img_data) = get_record(idx) {
                if img_data.len() >= 4
                    && (img_data.starts_with(&[0xFF, 0xD8, 0xFF])
                        || img_data.starts_with(&[0x89, 0x50, 0x4E, 0x47])
                        || img_data.starts_with(b"GIF8"))
                {
                    if let Ok(saved) = save_cover_thumbnail(img_data, save_path) {
                        return Ok(saved);
                    }
                }
            }
        }
    }

    Err(anyhow::anyhow!("No valid cover image found in MOBI"))
}
