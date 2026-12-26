use crate::archive_utils::path_to_file_uri;
use anyhow::{anyhow, Context, Result};
use docx_rs::{
    read_docx, Bold, DocumentChild, Italic, Paragraph, ParagraphChild, RunChild, Table,
};
use regex::Regex;
use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{Cursor, Read};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

/// Maximum raw DOCX file size read into memory (128 MiB).
const MAX_DOCX_FILE_BYTES: u64 = 128 * 1024 * 1024;
/// Maximum decompressed bytes read from `word/_rels/document.xml.rels` (16 MiB).
const MAX_DOCX_RELS_XML_BYTES: u64 = 16 * 1024 * 1024;
/// Maximum cumulative decompressed bytes across all `.rels` parts buffered for validation (16 MiB).
const MAX_DOCX_TOTAL_RELS_BYTES: u64 = 16 * 1024 * 1024;
/// Maximum decompressed bytes read from `word/document.xml` for table header inspection (32 MiB).
const MAX_DOCX_DOCUMENT_XML_BYTES: u64 = 32 * 1024 * 1024;
/// Maximum decompressed bytes allowed for a single `word/media/*` entry (32 MiB).
const MAX_DOCX_MEDIA_ENTRY_BYTES: u64 = 32 * 1024 * 1024;
/// Maximum cumulative decompressed bytes extracted across all `word/media/*` entries (128 MiB).
const MAX_DOCX_TOTAL_MEDIA_BYTES: u64 = 128 * 1024 * 1024;
/// Maximum cumulative decompressed bytes allowed across the entire DOCX archive (160 MiB).
const MAX_DOCX_TOTAL_ARCHIVE_BYTES: u64 = 160 * 1024 * 1024;
/// Maximum relationship-expanded bytes `docx-rs` may allocate across all `rId` reads (160 MiB).
const MAX_DOCX_EXPANDED_READ_BYTES: u64 = MAX_DOCX_TOTAL_ARCHIVE_BYTES;
/// Maximum number of entries allowed in a DOCX ZIP archive.
const MAX_DOCX_ARCHIVE_ENTRIES: usize = 4_000;
/// Maximum number of `<Relationship>` entries parsed across reachable `.rels` parts.
const MAX_DOCX_RELATIONSHIPS: usize = 8_000;
/// Maximum number of media entries extracted from a single DOCX archive.
const MAX_DOCX_MEDIA_FILES: usize = 2_000;

// OOXML relationship types read via `read_zip` by `docx-rs`.
const DOCX_REL_OFFICE_DOCUMENT: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument";
const DOCX_REL_CUSTOM_PROPERTIES: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/custom-properties";
const DOCX_REL_STYLES: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles";
const DOCX_REL_NUMBERING: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering";
const DOCX_REL_SETTINGS: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings";
const DOCX_REL_COMMENTS: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments";
const DOCX_REL_WEB_SETTINGS: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/webSettings";
const DOCX_REL_HEADER: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/header";
const DOCX_REL_FOOTER: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer";
const DOCX_REL_THEME: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme";
const DOCX_REL_IMAGE: &str =
    "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image";
const DOCX_REL_COMMENTS_EXTENDED: &str =
    "http://schemas.microsoft.com/office/2011/relationships/commentsExtended";

static RID_REGEX: OnceLock<Regex> = OnceLock::new();
static RELS_ID_TARGET_RE: OnceLock<Regex> = OnceLock::new();
static RELS_TARGET_ID_RE: OnceLock<Regex> = OnceLock::new();

struct DocxExtractedAssets {
    rels: HashMap<String, String>,
    /// Lowercased normalized `word/media/...` -> exact extracted relative path.
    extracted_media: HashMap<String, String>,
}

fn get_rid_regex() -> &'static Regex {
    RID_REGEX.get_or_init(|| Regex::new(r#"rId\d+"#).expect("valid rId regex"))
}

fn escape_html(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&#x27;")
}

fn hex_nibble(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

/// Strictly percent-decodes a URI path reference (`%XX` -> byte).
/// Rejects truncated or non-hex `%` escapes and invalid UTF-8.
fn percent_decode_strict(input: &str) -> Option<String> {
    let bytes = input.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            if i + 2 >= bytes.len() {
                return None;
            }
            let hi = hex_nibble(bytes[i + 1])?;
            let lo = hex_nibble(bytes[i + 2])?;
            out.push((hi << 4) | lo);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out).ok()
}

/// Validates and normalizes a DOCX image relationship target to `word/media/...`.
/// Percent-decodes before segment inspection so `%2e%2e`, `%2f`, `%5c`, `%00`,
/// `%3a`, and double-encoded `%25...` payloads cannot bypass validation.
fn normalize_docx_media_rel_path(target: &str) -> Option<String> {
    let trimmed = target.trim();
    if trimmed.is_empty() || trimmed.contains('\0') || trimmed.contains("://") {
        return None;
    }

    let decoded = percent_decode_strict(trimmed)?;
    if decoded.is_empty()
        || decoded.contains('\0')
        || decoded.contains("://")
        || decoded.contains('%')
    {
        return None;
    }

    let normalized_slashes = decoded.replace('\\', "/");
    let mut segments: Vec<&str> = Vec::new();
    for seg in normalized_slashes.split('/') {
        if seg.is_empty() || seg == "." {
            continue;
        }
        if seg == ".."
            || seg.contains(':')
            || seg.contains('%')
            || seg.contains('\0')
            || seg.contains('\\')
        {
            return None;
        }
        segments.push(seg);
    }

    if segments.is_empty() {
        return None;
    }

    if segments[0].eq_ignore_ascii_case("word") {
        if segments.len() < 3 || !segments[1].eq_ignore_ascii_case("media") {
            return None;
        }
        Some(segments.join("/"))
    } else if segments[0].eq_ignore_ascii_case("media") {
        if segments.len() < 2 {
            return None;
        }
        Some(format!("word/{}", segments.join("/")))
    } else {
        None
    }
}

fn resolve_docx_image_html_checked(
    media_dir: &str,
    target: &str,
    extracted_media: Option<&HashMap<String, String>>,
) -> Option<String> {
    let normalized_rel = normalize_docx_media_rel_path(target)?;
    let rel_path = if let Some(allowed) = extracted_media {
        allowed.get(&normalized_rel.to_ascii_lowercase())?.as_str()
    } else {
        normalized_rel.as_str()
    };

    let base_dir = media_dir.replace('\\', "/");
    let base_dir = base_dir.trim_end_matches('/');
    let img_path = if base_dir.is_empty() {
        format!("/{rel_path}")
    } else {
        format!("{base_dir}/{rel_path}")
    };
    let file_uri = path_to_file_uri(&img_path);
    Some(format!(
        "<img src=\"{}\" style=\"max-width: 100%; display: block; margin: 16px auto;\" />",
        escape_html(&file_uri)
    ))
}

/// Validates and escapes a DOCX image relationship target so it can only resolve
/// inside `<media_dir>/word/media/...` with no path traversal or HTML injection.
#[cfg(test)]
pub(crate) fn resolve_docx_image_html(media_dir: &str, target: &str) -> Option<String> {
    resolve_docx_image_html_checked(media_dir, target, None)
}

fn default_docx_media_dir(book_path: &str) -> String {
    let hash = book_path
        .bytes()
        .fold(5381u64, |h, b| (h << 5).wrapping_add(h).wrapping_add(b as u64));
    std::env::temp_dir()
        .join("ferrous_docx_media")
        .join(format!("{hash:x}"))
        .to_string_lossy()
        .into_owned()
}

fn read_bounded_zip_string(
    entry: &mut zip::read::ZipFile<'_>,
    max_bytes: u64,
) -> Option<String> {
    if entry.size() > max_bytes {
        return None;
    }
    let mut bytes = Vec::new();
    entry.take(max_bytes + 1).read_to_end(&mut bytes).ok()?;
    if bytes.len() as u64 > max_bytes {
        return None;
    }
    String::from_utf8(bytes).ok()
}

/// Opens the DOCX ZIP archive once from the in-memory [buffer], extracts
/// uncached `word/media/*` assets with strict byte caps, and parses
/// `word/_rels/document.xml.rels`.
fn extract_media_and_relationships(
    buffer: &[u8],
    media_dir: &str,
) -> Result<DocxExtractedAssets> {
    let mut archive = zip::ZipArchive::new(Cursor::new(buffer))?;
    let mut rels = HashMap::new();
    let mut extracted_media = HashMap::new();
    let mut total_media_bytes: u64 = 0;
    let mut media_file_count: usize = 0;

    for i in 0..archive.len() {
        let mut entry = archive.by_index(i)?;
        if entry.is_dir() {
            continue;
        }
        let outpath = match entry.enclosed_name() {
            Some(p) => p.to_owned(),
            None => continue,
        };
        let outpath_str = outpath.to_string_lossy().replace('\\', "/");

        if outpath_str == "word/_rels/document.xml.rels" {
            if let Some(content) = read_bounded_zip_string(&mut entry, MAX_DOCX_RELS_XML_BYTES) {
                // Primary: Robust XML parsing via roxmltree
                if let Ok(doc) = roxmltree::Document::parse(&content) {
                    for node in doc.descendants() {
                        if node.has_tag_name("Relationship") {
                            if let (Some(id), Some(target)) =
                                (node.attribute("Id"), node.attribute("Target"))
                            {
                                rels.insert(id.to_string(), target.to_string());
                            }
                        }
                    }
                }

                // Fallback: Regex parsing if roxmltree was empty
                if rels.is_empty() {
                    let re = RELS_ID_TARGET_RE.get_or_init(|| {
                        Regex::new(r#"Relationship\s+[^>]*?Id="([^"]+)"[^>]*?Target="([^"]+)""#)
                            .expect("valid rels regex")
                    });
                    for cap in re.captures_iter(&content) {
                        rels.insert(cap[1].to_string(), cap[2].to_string());
                    }
                    if rels.is_empty() {
                        let re_rev = RELS_TARGET_ID_RE.get_or_init(|| {
                            Regex::new(r#"Relationship\s+[^>]*?Target="([^"]+)"[^>]*?Id="([^"]+)""#)
                                .expect("valid rels reverse regex")
                        });
                        for cap in re_rev.captures_iter(&content) {
                            rels.insert(cap[2].to_string(), cap[1].to_string());
                        }
                    }
                }
            }
        } else if outpath_str.starts_with("word/media/") {
            if media_file_count >= MAX_DOCX_MEDIA_FILES {
                continue;
            }
            let remaining_budget = MAX_DOCX_TOTAL_MEDIA_BYTES.saturating_sub(total_media_bytes);
            if remaining_budget == 0 {
                continue;
            }
            let max_for_entry = MAX_DOCX_MEDIA_ENTRY_BYTES.min(remaining_budget);
            let declared_size = entry.size();
            if declared_size > max_for_entry {
                continue;
            }

            let dest_path = Path::new(media_dir).join(&outpath);
            let cached_len = dest_path.metadata().ok().map(|m| m.len());
            let already_cached = cached_len
                .is_some_and(|len| len == declared_size && len <= max_for_entry);
            if already_cached {
                total_media_bytes = total_media_bytes.saturating_add(declared_size);
                media_file_count += 1;
                extracted_media.insert(outpath_str.to_ascii_lowercase(), outpath_str);
                continue;
            }

            if let Some(parent) = dest_path.parent() {
                if fs::create_dir_all(parent).is_err() {
                    continue;
                }
            }

            let copy_result = File::create(&dest_path).and_then(|mut outfile| {
                let mut limited = entry.take(max_for_entry + 1);
                std::io::copy(&mut limited, &mut outfile)
            });

            match copy_result {
                Ok(written) if written <= max_for_entry => {
                    total_media_bytes = total_media_bytes.saturating_add(written);
                    media_file_count += 1;
                    extracted_media.insert(outpath_str.to_ascii_lowercase(), outpath_str);
                }
                _ => {
                    let _ = fs::remove_file(&dest_path);
                }
            }
        }
    }

    Ok(DocxExtractedAssets {
        rels,
        extracted_media,
    })
}

fn parse_run_json_to_html(
    run_val: &serde_json::Value,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
    extracted_media: Option<&HashMap<String, String>>,
) -> String {
    let mut text_content = String::new();
    let data = run_val.get("data").unwrap_or(run_val);

    if let Some(children) = data.get("children").and_then(|c| c.as_array()) {
        for child in children {
            let c_type = child.get("type").and_then(|t| t.as_str()).unwrap_or("");
            let c_data = child.get("data").unwrap_or(child);

            match c_type {
                "text" => {
                    if let Some(text) = c_data.get("text").and_then(|t| t.as_str()) {
                        text_content.push_str(&escape_html(text));
                    }
                }
                "tab" => {
                    text_content.push_str("&nbsp;&nbsp;&nbsp;&nbsp;");
                }
                "break" | "carriageReturn" => {
                    text_content.push_str("<br/>");
                }
                "noBreakHyphen" => {
                    text_content.push_str("&#8209;");
                }
                "softHyphen" => {
                    text_content.push_str("&shy;");
                }
                "drawing" => {
                    let drawing_str = child.to_string();
                    if let Some(mat) = get_rid_regex().find(&drawing_str) {
                        let rid = mat.as_str();
                        if let Some(target) = rels_map.get(rid) {
                            if let Some(img_html) =
                                resolve_docx_image_html_checked(media_dir, target, extracted_media)
                            {
                                text_content.push_str(&img_html);
                            }
                        }
                    }
                }
                _ => {
                    // Check if drawing is nested under other keys
                    if child.get("drawing").is_some() || c_data.get("drawing").is_some() {
                        let drawing_str = child.to_string();
                        if let Some(mat) = get_rid_regex().find(&drawing_str) {
                            let rid = mat.as_str();
                            if let Some(target) = rels_map.get(rid) {
                                if let Some(img_html) = resolve_docx_image_html_checked(
                                    media_dir,
                                    target,
                                    extracted_media,
                                ) {
                                    text_content.push_str(&img_html);
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    if text_content.is_empty() {
        return String::new();
    }

    // Formatting inspection from runProperty / property
    let prop = data.get("runProperty").or_else(|| data.get("property"));
    let mut open_tags = String::new();
    let mut close_tags = String::new();

    if let Some(p) = prop {
        if p.get("bold")
            .is_some_and(|v| !v.is_null() && v.as_bool() != Some(false))
        {
            open_tags.push_str("<b>");
            close_tags.insert_str(0, "</b>");
        }
        if p.get("italic")
            .is_some_and(|v| !v.is_null() && v.as_bool() != Some(false))
        {
            open_tags.push_str("<i>");
            close_tags.insert_str(0, "</i>");
        }
        if p.get("underline").is_some() {
            open_tags.push_str("<u>");
            close_tags.insert_str(0, "</u>");
        }
        if p.get("strike").is_some() {
            open_tags.push_str("<s>");
            close_tags.insert_str(0, "</s>");
        }
    }

    format!("{}{}{}", open_tags, text_content, close_tags)
}

fn parse_paragraph_to_html(
    paragraph: &Paragraph,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
    extracted_media: Option<&HashMap<String, String>>,
) -> String {
    let mut html = String::new();

    for p_child in &paragraph.children {
        match p_child {
            ParagraphChild::Run(run) => {
                let mut text_content = String::new();

                for run_child in &run.children {
                    match run_child {
                        RunChild::Text(text) => {
                            text_content.push_str(&escape_html(&text.text));
                        }
                        RunChild::Tab(_tab) => {
                            text_content.push_str("&nbsp;&nbsp;&nbsp;&nbsp;");
                        }
                        RunChild::Break(_br) => {
                            text_content.push_str("<br/>");
                        }
                        RunChild::Drawing(drawing) => {
                            let drawing_debug = format!("{:?}", drawing);
                            if let Some(mat) = get_rid_regex().find(&drawing_debug) {
                                let rid = mat.as_str();
                                if let Some(target) = rels_map.get(rid) {
                                    if let Some(img_html) = resolve_docx_image_html_checked(
                                        media_dir,
                                        target,
                                        extracted_media,
                                    ) {
                                        text_content.push_str(&img_html);
                                    }
                                }
                            }
                        }
                        _ => {
                            // Serialize fallback for softHyphen, carriageReturn, noBreakHyphen
                            if let Ok(val) = serde_json::to_value(run_child) {
                                let t = val.get("type").and_then(|v| v.as_str()).unwrap_or("");
                                match t {
                                    "carriageReturn" => text_content.push_str("<br/>"),
                                    "noBreakHyphen" => text_content.push_str("&#8209;"),
                                    "softHyphen" => text_content.push_str("&shy;"),
                                    _ => {}
                                }
                            }
                        }
                    }
                }

                let mut open_tags = String::new();
                let mut close_tags = String::new();
                let props = &run.run_property;

                if props.bold.as_ref().is_some_and(|bold| *bold == Bold::new()) {
                    open_tags.push_str("<b>");
                    close_tags.insert_str(0, "</b>");
                }
                if props.italic.as_ref().is_some_and(|italic| *italic == Italic::new()) {
                    open_tags.push_str("<i>");
                    close_tags.insert_str(0, "</i>");
                }

                // Direct public field inspection on RunProperty (zero serde_json allocation)
                if props.underline.is_some() {
                    open_tags.push_str("<u>");
                    close_tags.insert_str(0, "</u>");
                }
                if props.strike.is_some() {
                    open_tags.push_str("<s>");
                    close_tags.insert_str(0, "</s>");
                }

                html.push_str(&open_tags);
                html.push_str(&text_content);
                html.push_str(&close_tags);
            }
            _ => {
                // Non-run inline elements: Hyperlink, BookmarkStart, StructuredDataTag, Insert
                if let Ok(val) = serde_json::to_value(p_child) {
                    let child_type = val.get("type").and_then(|t| t.as_str()).unwrap_or("");
                    let data = val.get("data").unwrap_or(&val);

                    match child_type {
                        "hyperlink" => {
                            let anchor = data.get("anchor").and_then(|a| a.as_str());
                            let target = data.get("target").and_then(|t| t.as_str());
                            let rid = data.get("id").and_then(|id| id.as_str());

                            let resolved_target = target.or_else(|| rid.and_then(|id| rels_map.get(id).map(|s| s.as_str())));

                            let mut inner_html = String::new();
                            if let Some(runs) = data.get("children").and_then(|c| c.as_array()) {
                                for run_val in runs {
                                    inner_html.push_str(&parse_run_json_to_html(
                                        run_val,
                                        media_dir,
                                        rels_map,
                                        extracted_media,
                                    ));
                                }
                            }

                            if let Some(anc) = anchor {
                                html.push_str(&format!(
                                    "<a href=\"#{}\" class=\"toc-link\" style=\"text-decoration: none; color: inherit;\">{}</a>",
                                    escape_html(anc),
                                    inner_html
                                ));
                            } else if let Some(href) = resolved_target {
                                html.push_str(&format!(
                                    "<a href=\"{}\" class=\"external-link\">{}</a>",
                                    escape_html(href),
                                    inner_html
                                ));
                            } else {
                                html.push_str(&inner_html);
                            }
                        }
                        "bookmarkStart" => {
                            if let Some(name) = data.get("name").and_then(|n| n.as_str()) {
                                html.push_str(&format!("<a id=\"{}\"></a>", escape_html(name)));
                            }
                        }
                        "insert" => {
                            if let Some(runs) = data.get("children").and_then(|c| c.as_array()) {
                                for run_val in runs {
                                    html.push_str(&parse_run_json_to_html(
                                        run_val,
                                        media_dir,
                                        rels_map,
                                        extracted_media,
                                    ));
                                }
                            }
                        }
                        "structuredDataTag" => {
                            if let Some(children) = data.get("children").and_then(|c| c.as_array()) {
                                for c in children {
                                    html.push_str(&parse_run_json_to_html(
                                        c,
                                        media_dir,
                                        rels_map,
                                        extracted_media,
                                    ));
                                }
                            }
                        }
                        _ => {}
                    }
                }
            }
        }
    }

    html
}

fn convert_paragraph_to_html_block(
    paragraph: &Paragraph,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
    extracted_media: Option<&HashMap<String, String>>,
) -> String {
    let mut tag = "p";
    let mut extra_class = String::new();
    let mut extra_style = String::new();
    let mut is_list = false;

    // Detect heading & TOC styles
    if let Some(style) = &paragraph.property.style {
        let style_lower = style.val.to_lowercase();
        if style_lower.contains("heading 1") || style_lower == "heading1" {
            tag = "h1";
        } else if style_lower.contains("heading 2") || style_lower == "heading2" {
            tag = "h2";
        } else if style_lower.contains("heading 3") || style_lower == "heading3" {
            tag = "h3";
        } else if style_lower.contains("heading 4") || style_lower == "heading4" {
            tag = "h4";
        } else if style_lower.contains("heading 5") || style_lower == "heading5" {
            tag = "h5";
        } else if style_lower.contains("heading 6") || style_lower == "heading6" {
            tag = "h6";
        } else if style_lower == "title" {
            tag = "h1";
            extra_class.push_str(" doc-title");
        } else if style_lower == "subtitle" {
            tag = "h2";
            extra_class.push_str(" doc-subtitle");
        } else if style_lower.contains("tocheading") || style_lower.contains("toc heading") {
            tag = "h2";
            extra_class.push_str(" toc-heading");
        } else if style_lower.contains("toc 1") || style_lower == "toc1" {
            extra_class.push_str(" toc-entry toc-level-1");
            extra_style.push_str(" margin: 4px 0; padding-left: 0px;");
        } else if style_lower.contains("toc 2") || style_lower == "toc2" {
            extra_class.push_str(" toc-entry toc-level-2");
            extra_style.push_str(" margin: 4px 0; padding-left: 16px;");
        } else if style_lower.contains("toc 3") || style_lower == "toc3" {
            extra_class.push_str(" toc-entry toc-level-3");
            extra_style.push_str(" margin: 4px 0; padding-left: 32px;");
        } else if style_lower.contains("toc 4") || style_lower == "toc4" {
            extra_class.push_str(" toc-entry toc-level-4");
            extra_style.push_str(" margin: 4px 0; padding-left: 48px;");
        } else if style_lower.contains("toc") {
            extra_class.push_str(" toc-entry");
            extra_style.push_str(" margin: 4px 0;");
        }
    }

    // Detect bullet or numbered list styles
    if let Some(num_prop) = &paragraph.property.numbering_property {
        is_list = true;
        extra_class.push_str(" list-item");
        let level = num_prop.level.as_ref().map_or(0, |l| l.val);
        let indent = 24 * (level + 1);
        extra_style.push_str(&format!(
            " margin-left: {}px; text-indent: -16px; padding-left: 16px; margin-top: 4px; margin-bottom: 4px;",
            indent
        ));
    }

    // Direct public field inspection on ParagraphProperty::alignment (zero serde_json allocation)
    if let Some(alignment) = &paragraph.property.alignment {
        match alignment.val.as_str() {
            "center" => extra_style.push_str(" text-align: center;"),
            "right" => extra_style.push_str(" text-align: right;"),
            "both" | "justify" => extra_style.push_str(" text-align: justify;"),
            _ => {}
        }
    }

    let para_content = parse_paragraph_to_html(paragraph, media_dir, rels_map, extracted_media);

    // Skip empty paragraphs or render as vertical spacing
    if para_content.trim().is_empty() && !is_list {
        return "<div style='height: 12px;'></div>".to_string();
    }

    let class_attr = if extra_class.is_empty() {
        String::new()
    } else {
        format!(" class='{}'", extra_class.trim())
    };

    let style_attr = if extra_style.is_empty() {
        String::new()
    } else {
        format!(" style='{}'", extra_style.trim())
    };

    let mut output = format!("<{}{}{}>", tag, class_attr, style_attr);
    if is_list {
        output.push_str("• &nbsp;");
    }
    output.push_str(&para_content);
    output.push_str(&format!("</{}>", tag));
    output
}

/// Extracts OOXML `<w:tblHeader>` flags per `<w:tbl>` in document order directly
/// from `word/document.xml` (since `docx-rs 0.4` does not expose `tableHeader`).
fn extract_table_header_rows(zip_bytes: &[u8]) -> Vec<Vec<bool>> {
    let cursor = Cursor::new(zip_bytes);
    let Ok(mut archive) = zip::ZipArchive::new(cursor) else {
        return Vec::new();
    };
    let Ok(mut xml_file) = archive.by_name("word/document.xml") else {
        return Vec::new();
    };
    let Some(xml) = read_bounded_zip_string(&mut xml_file, MAX_DOCX_DOCUMENT_XML_BYTES) else {
        return Vec::new();
    };
    let Ok(doc) = roxmltree::Document::parse(&xml) else {
        return Vec::new();
    };

    let Some(body) = doc.descendants().find(|n| n.has_tag_name("body")) else {
        return Vec::new();
    };
    let mut tables = Vec::new();
    for node in body.children() {
        if node.has_tag_name("tbl") {
            let mut flags = Vec::new();
            for child in node.children() {
                if child.has_tag_name("tr") {
                    let mut is_header = false;
                    if let Some(tr_pr) = child.children().find(|c| c.has_tag_name("trPr")) {
                        if let Some(th) = tr_pr.children().find(|c| c.has_tag_name("tblHeader")) {
                            let val = th
                                .attributes()
                                .find(|a| a.name() == "val")
                                .map(|a| a.value().trim().to_ascii_lowercase());
                            is_header = !matches!(val.as_deref(), Some("0") | Some("false"));
                        }
                    }
                    flags.push(is_header);
                }
            }
            tables.push(flags);
        }
    }
    tables
}

fn is_border_none(border_val: &serde_json::Value) -> bool {
    let btype = border_val
        .get("borderType")
        .or_else(|| border_val.get("val"))
        .and_then(|v| v.as_str())
        .map(|s| s.trim().to_ascii_lowercase());
    let size = border_val.get("size").and_then(|v| v.as_u64());
    matches!(btype.as_deref(), Some("none") | Some("nil") | Some("single") if size == Some(0))
        || matches!(btype.as_deref(), Some("none") | Some("nil"))
}

fn detect_borderless_table(table_data: &serde_json::Value) -> bool {
    let Some(borders) = table_data
        .get("property")
        .and_then(|p| p.get("borders"))
        .and_then(|b| b.as_object())
    else {
        return false;
    };
    let sides = ["top", "left", "bottom", "right", "insideH", "insideV"];
    let mut saw_any = false;
    for side in sides {
        if let Some(val) = borders.get(side) {
            if val.is_null() {
                continue;
            }
            saw_any = true;
            if !is_border_none(val) {
                return false;
            }
        }
    }
    saw_any
}

fn parse_vmerge_state(cell_prop: Option<&serde_json::Value>) -> Option<&'static str> {
    let vm = cell_prop?.get("verticalMerge")?;
    if vm.is_null() {
        return None;
    }
    let val = vm
        .get("val")
        .and_then(|v| v.as_str())
        .or_else(|| vm.as_str())
        .map(|s| s.trim().to_ascii_lowercase());
    match val.as_deref() {
        Some("restart") => Some("restart"),
        Some("continue") | Some("") | None => Some("continue"),
        _ => Some("continue"),
    }
}

fn extract_cell_valign(cell_prop: Option<&serde_json::Value>) -> Option<&'static str> {
    let va = cell_prop?.get("verticalAlign")?;
    let val = va
        .get("val")
        .and_then(|v| v.as_str())
        .or_else(|| va.as_str())
        .map(|s| s.trim().to_ascii_lowercase())?;
    match val.as_str() {
        "center" | "middle" => Some("middle"),
        "bottom" => Some("bottom"),
        "top" => Some("top"),
        _ => None,
    }
}

fn extract_cell_align(cell_data: &serde_json::Value) -> Option<&'static str> {
    let children = cell_data.get("children")?.as_array()?;
    for child in children {
        let c_type = child.get("type").and_then(|t| t.as_str()).unwrap_or("");
        if c_type == "paragraph" {
            let p_data = child.get("data").unwrap_or(child);
            if let Some(align) = p_data
                .get("property")
                .and_then(|p| p.get("alignment"))
                .and_then(|a| a.get("val").or(Some(a)))
                .and_then(|v| v.as_str())
            {
                return match align.trim().to_ascii_lowercase().as_str() {
                    "center" => Some("center"),
                    "right" | "end" => Some("right"),
                    "left" | "start" => Some("left"),
                    _ => None,
                };
            }
        }
    }
    None
}

fn row_has_shading(row_cells: &[serde_json::Value]) -> bool {
    row_cells.iter().any(|cell| {
        let cell_data = cell.get("data").unwrap_or(cell);
        let cell_prop = cell_data
            .get("property")
            .or_else(|| cell_data.get("tableCellProperty"));
        cell_prop
            .and_then(|p| p.get("shading"))
            .and_then(|s| s.get("fill"))
            .and_then(|f| f.as_str())
            .is_some_and(|fill| {
                let lower = fill.trim().to_ascii_lowercase();
                !lower.is_empty() && lower != "auto" && lower != "none" && lower != "ffffff"
            })
    })
}

fn row_has_bold_text(row_cells: &[serde_json::Value]) -> bool {
    for cell in row_cells {
        let cell_data = cell.get("data").unwrap_or(cell);
        if let Some(children) = cell_data.get("children").and_then(|c| c.as_array()) {
            for child in children {
                let p_data = child.get("data").unwrap_or(child);
                if let Some(runs) = p_data.get("children").and_then(|c| c.as_array()) {
                    for run in runs {
                        let r_data = run.get("data").unwrap_or(run);
                        let is_bold = r_data
                            .get("runProperty")
                            .and_then(|p| p.get("bold"))
                            .is_some_and(|v| !v.is_null() && v.as_bool() != Some(false));
                        if is_bold {
                            return true;
                        }
                    }
                }
            }
        }
    }
    false
}

struct ResolvedDocxCell {
    cell_data: serde_json::Value,
    colspan: usize,
    rowspan: usize,
    skipped: bool,
    align: Option<&'static str>,
    valign: Option<&'static str>,
}

#[cfg(test)]
pub(crate) fn serialize_table_json_to_html(
    table_val: &serde_json::Value,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
    tbl_header_rows: Option<&[bool]>,
) -> String {
    serialize_table_json_to_html_inner(table_val, media_dir, rels_map, None, tbl_header_rows)
}

fn serialize_table_json_to_html_inner(
    table_val: &serde_json::Value,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
    extracted_media: Option<&HashMap<String, String>>,
    tbl_header_rows: Option<&[bool]>,
) -> String {
    let table_data = table_val.get("data").unwrap_or(table_val);
    let rows_arr = table_data
        .get("rows")
        .and_then(|r| r.as_array())
        .map(|v| v.as_slice())
        .unwrap_or(&[]);
    if rows_arr.is_empty() {
        return String::new();
    }

    let is_borderless = detect_borderless_table(table_data);

    // Quick max_cols scan so header_row_count is resolved before vMerge processing,
    // ensuring vMerge never spans across <thead> into <tbody>.
    let mut max_cols: usize = 0;
    for row in rows_arr {
        let row_data = row.get("data").unwrap_or(row);
        let cells_arr = row_data
            .get("cells")
            .and_then(|c| c.as_array())
            .map(|v| v.as_slice())
            .unwrap_or(&[]);
        let row_cols: usize = cells_arr
            .iter()
            .map(|cell| {
                let cell_data = cell.get("data").unwrap_or(cell);
                let cell_prop = cell_data
                    .get("property")
                    .or_else(|| cell_data.get("tableCellProperty"));
                cell_prop
                    .and_then(|p| p.get("gridSpan"))
                    .and_then(|g| g.get("val").or(Some(g)))
                    .and_then(|v| v.as_u64())
                    .map(|n| n.clamp(1, 64) as usize)
                    .unwrap_or(1)
            })
            .sum();
        if row_cols > max_cols {
            max_cols = row_cols;
        }
    }

    // Header row detection: explicit w:tblHeader first, conservative fallback second.
    let mut explicit_header_count = 0usize;
    let mut saw_explicit_header = false;
    for (idx, row) in rows_arr.iter().enumerate() {
        let row_data = row.get("data").unwrap_or(row);
        let row_prop = row_data.get("property");
        let prop_header = row_prop
            .and_then(|p| p.get("tableHeader"))
            .and_then(|h| h.as_bool().or_else(|| h.get("val").and_then(|v| v.as_bool())))
            .unwrap_or(false);
        let xml_header = tbl_header_rows
            .and_then(|flags| flags.get(idx).copied())
            .unwrap_or(false);
        if prop_header || xml_header {
            saw_explicit_header = true;
            if idx == explicit_header_count {
                explicit_header_count += 1;
            }
        }
    }

    let header_row_count = if saw_explicit_header {
        explicit_header_count
    } else if !is_borderless && rows_arr.len() >= 2 && max_cols >= 2 {
        let r0_cells = rows_arr[0]
            .get("data")
            .unwrap_or(&rows_arr[0])
            .get("cells")
            .and_then(|c| c.as_array())
            .map(|v| v.as_slice())
            .unwrap_or(&[]);
        let r1_cells = rows_arr[1]
            .get("data")
            .unwrap_or(&rows_arr[1])
            .get("cells")
            .and_then(|c| c.as_array())
            .map(|v| v.as_slice())
            .unwrap_or(&[]);
        let distinct_shading = row_has_shading(r0_cells) && !row_has_shading(r1_cells);
        let distinct_bold = row_has_bold_text(r0_cells) && !row_has_bold_text(r1_cells);
        if distinct_shading || distinct_bold {
            1
        } else {
            0
        }
    } else {
        0
    };

    // Build 2D resolved grid handling gridSpan (colspan) and w:vMerge (rowspan).
    let mut resolved_rows: Vec<Vec<ResolvedDocxCell>> = Vec::with_capacity(rows_arr.len());
    let mut active_vmerge: Vec<Option<(usize, usize)>> = Vec::new();

    for (row_idx, row) in rows_arr.iter().enumerate() {
        // Never allow vertical merges to bleed across <thead> into <tbody>.
        if row_idx == header_row_count {
            active_vmerge.fill(None);
        }

        let row_data = row.get("data").unwrap_or(row);
        let cells_arr = row_data
            .get("cells")
            .and_then(|c| c.as_array())
            .map(|v| v.as_slice())
            .unwrap_or(&[]);

        let mut logical_col = 0usize;
        let mut row_cells: Vec<ResolvedDocxCell> = Vec::with_capacity(cells_arr.len());
        let mut incremented_origins: Vec<(usize, usize)> = Vec::new();

        for cell in cells_arr {
            let cell_data = cell.get("data").unwrap_or(cell);
            let cell_prop = cell_data
                .get("property")
                .or_else(|| cell_data.get("tableCellProperty"));

            let colspan = cell_prop
                .and_then(|p| p.get("gridSpan"))
                .and_then(|g| g.get("val").or(Some(g)))
                .and_then(|v| v.as_u64())
                .map(|n| n.clamp(1, 64) as usize)
                .unwrap_or(1);

            let vmerge = parse_vmerge_state(cell_prop);
            let end_col = logical_col + colspan;
            if active_vmerge.len() < end_col {
                active_vmerge.resize(end_col, None);
            }

            let mut skipped = false;
            match vmerge {
                Some("continue") => {
                    if let Some(origin_pos) = active_vmerge[logical_col] {
                        let (orig_r, orig_c) = origin_pos;
                        if let Some(origin) = resolved_rows
                            .get_mut(orig_r)
                            .and_then(|r| r.get_mut(orig_c))
                        {
                            if !incremented_origins.contains(&origin_pos) {
                                origin.rowspan += 1;
                                incremented_origins.push(origin_pos);
                            }
                            skipped = true;
                        }
                    }
                }
                Some("restart") => {
                    let cell_pos = row_cells.len();
                    for slot in &mut active_vmerge[logical_col..end_col] {
                        *slot = Some((row_idx, cell_pos));
                    }
                }
                _ => {
                    for slot in &mut active_vmerge[logical_col..end_col] {
                        *slot = None;
                    }
                }
            }

            row_cells.push(ResolvedDocxCell {
                cell_data: cell_data.clone(),
                colspan,
                rowspan: 1,
                skipped,
                align: extract_cell_align(cell_data),
                valign: extract_cell_valign(cell_prop),
            });
            logical_col = end_col;
        }
        // Ragged/shorter rows terminate any vertical merges past logical_col.
        if logical_col < active_vmerge.len() {
            for slot in &mut active_vmerge[logical_col..] {
                *slot = None;
            }
        }
        resolved_rows.push(row_cells);
    }

    let mut html = String::new();
    if is_borderless {
        html.push_str("<table data-ferrous-borderless=\"true\">");
    } else {
        html.push_str("<table>");
    }

    // Emit <colgroup> proportional widths from w:tblGrid (dxa).
    if let Some(grid) = table_data.get("grid").and_then(|g| g.as_array()) {
        let widths: Vec<f64> = grid
            .iter()
            .filter_map(|v| v.as_f64())
            .filter(|w| *w > 0.0)
            .collect();
        let total: f64 = widths.iter().sum();
        if !widths.is_empty() && total > 0.0 {
            html.push_str("<colgroup>");
            for w in widths {
                let pct = (w / total) * 100.0;
                html.push_str(&format!("<col width=\"{:.2}%\"/>", pct));
            }
            html.push_str("</colgroup>");
        }
    }

    let write_row = |buf: &mut String, row_cells: &[ResolvedDocxCell], is_header: bool| {
        buf.push_str("<tr>");
        let cell_tag = if is_header { "th" } else { "td" };
        for cell in row_cells {
            if cell.skipped {
                continue;
            }
            buf.push_str(&format!("<{}", cell_tag));
            if cell.colspan > 1 {
                buf.push_str(&format!(" colspan=\"{}\"", cell.colspan));
            }
            if cell.rowspan > 1 {
                buf.push_str(&format!(" rowspan=\"{}\"", cell.rowspan));
            }
            if let Some(align) = cell.align {
                buf.push_str(&format!(" align=\"{}\"", align));
            }
            if let Some(valign) = cell.valign {
                buf.push_str(&format!(" valign=\"{}\"", valign));
            }
            buf.push('>');

            if let Some(children) = cell.cell_data.get("children").and_then(|c| c.as_array()) {
                for child in children {
                    buf.push_str(&process_json_node_inner(
                        child,
                        media_dir,
                        rels_map,
                        extracted_media,
                        true,
                    ));
                }
            }
            buf.push_str(&format!("</{}>", cell_tag));
        }
        buf.push_str("</tr>");
    };

    if header_row_count > 0 {
        html.push_str("<thead>");
        for row_cells in resolved_rows.iter().take(header_row_count) {
            write_row(&mut html, row_cells, true);
        }
        html.push_str("</thead>");
    }

    if header_row_count < resolved_rows.len() {
        html.push_str("<tbody>");
        for row_cells in resolved_rows.iter().skip(header_row_count) {
            write_row(&mut html, row_cells, false);
        }
        html.push_str("</tbody>");
    }

    html.push_str("</table>");
    html
}

fn parse_table_to_html(
    table: &Table,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
    extracted_media: Option<&HashMap<String, String>>,
    tbl_header_rows: Option<&[bool]>,
) -> String {
    match serde_json::to_value(table) {
        Ok(val) => serialize_table_json_to_html_inner(
            &val,
            media_dir,
            rels_map,
            extracted_media,
            tbl_header_rows,
        ),
        Err(_) => String::new(),
    }
}

fn process_json_node(
    node: &serde_json::Value,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
    extracted_media: Option<&HashMap<String, String>>,
) -> String {
    process_json_node_inner(node, media_dir, rels_map, extracted_media, false)
}

fn process_json_node_inner(
    node: &serde_json::Value,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
    extracted_media: Option<&HashMap<String, String>>,
    in_table_cell: bool,
) -> String {
    let mut html = String::new();
    let n_type = node.get("type").and_then(|t| t.as_str()).unwrap_or("");
    let data = node.get("data").unwrap_or(node);

    match n_type {
        "paragraph" => {
            let mut text = String::new();
            if let Some(children) = data.get("children").and_then(|c| c.as_array()) {
                for c in children {
                    let c_type = c.get("type").and_then(|t| t.as_str()).unwrap_or("");
                    if c_type == "run" {
                        text.push_str(&parse_run_json_to_html(
                            c,
                            media_dir,
                            rels_map,
                            extracted_media,
                        ));
                    } else if c_type == "hyperlink" {
                        let c_data = c.get("data").unwrap_or(c);
                        let anchor = c_data.get("anchor").and_then(|a| a.as_str());
                        let target = c_data.get("target").and_then(|t| t.as_str());
                        let rid = c_data.get("id").and_then(|id| id.as_str());
                        let resolved_target = target.or_else(|| rid.and_then(|id| rels_map.get(id).map(|s| s.as_str())));

                        let mut inner_html = String::new();
                        if let Some(runs) = c_data.get("children").and_then(|ch| ch.as_array()) {
                            for r in runs {
                                inner_html.push_str(&parse_run_json_to_html(
                                    r,
                                    media_dir,
                                    rels_map,
                                    extracted_media,
                                ));
                            }
                        }

                        if let Some(anc) = anchor {
                            text.push_str(&format!(
                                "<a href=\"#{}\" class=\"toc-link\" style=\"text-decoration: none; color: inherit;\">{}</a>",
                                escape_html(anc),
                                inner_html
                            ));
                        } else if let Some(href) = resolved_target {
                            text.push_str(&format!(
                                "<a href=\"{}\" class=\"external-link\">{}</a>",
                                escape_html(href),
                                inner_html
                            ));
                        } else {
                            text.push_str(&inner_html);
                        }
                    } else if c_type == "bookmarkStart" {
                        let c_data = c.get("data").unwrap_or(c);
                        if let Some(name) = c_data.get("name").and_then(|n| n.as_str()) {
                            text.push_str(&format!("<a id=\"{}\"></a>", escape_html(name)));
                        }
                    }
                }
            }

            if text.trim().is_empty() {
                if !in_table_cell {
                    html.push_str("<div style='height: 12px;'></div>");
                }
            } else {
                html.push_str(&format!("<p>{}</p>", text));
            }
        }
        "table" => {
            html.push_str(&serialize_table_json_to_html_inner(
                node,
                media_dir,
                rels_map,
                extracted_media,
                None,
            ));
        }
        "structuredDataTag" | "tableOfContents" | "section" => {
            if let Some(children) = data.get("children").and_then(|c| c.as_array()) {
                for child in children {
                    html.push_str(&process_json_node_inner(
                        child,
                        media_dir,
                        rels_map,
                        extracted_media,
                        in_table_cell,
                    ));
                }
            }
        }
        _ => {
            // General children traversal
            if let Some(children) = data.get("children").and_then(|c| c.as_array()) {
                for child in children {
                    html.push_str(&process_json_node_inner(
                        child,
                        media_dir,
                        rels_map,
                        extracted_media,
                        in_table_cell,
                    ));
                }
            }
        }
    }

    html
}

struct DocxEntrySummary {
    max_len: u64,
    unsafe_for_read_zip: bool,
}

struct DocxRelEntry {
    rel_type: String,
    target: String,
}

struct DocxReadBudget {
    expanded_bytes: u64,
    relationship_count: usize,
}

impl DocxReadBudget {
    fn new() -> Self {
        Self {
            expanded_bytes: 0,
            relationship_count: 0,
        }
    }

    fn account_relationship(&mut self) -> Result<()> {
        self.relationship_count = self.relationship_count.saturating_add(1);
        if self.relationship_count > MAX_DOCX_RELATIONSHIPS {
            return Err(anyhow!(
                "DOCX archive contains too many relationships ({} > {})",
                self.relationship_count,
                MAX_DOCX_RELATIONSHIPS
            ));
        }
        Ok(())
    }

    fn account_entry(
        &mut self,
        entries: &HashMap<String, DocxEntrySummary>,
        path: &str,
        multiplier: u64,
    ) -> Result<()> {
        let lookup = normalize_docx_rs_zip_lookup(path);
        let Some(summary) = entries.get(&lookup) else {
            return Ok(());
        };
        if summary.unsafe_for_read_zip {
            return Err(anyhow!(
                "DOCX entry '{lookup}' is empty or truncated and cannot be safely parsed"
            ));
        }
        let added = summary.max_len.saturating_mul(multiplier);
        self.expanded_bytes = self.expanded_bytes.saturating_add(added);
        if self.expanded_bytes > MAX_DOCX_EXPANDED_READ_BYTES {
            return Err(anyhow!(
                "DOCX relationship expansion exceeds maximum allowed decompressed size ({MAX_DOCX_EXPANDED_READ_BYTES} bytes)"
            ));
        }
        Ok(())
    }
}

/// Mirrors `docx_rs::reader::read_zip`'s path normalization (`\` -> `/`, strip one leading `/`).
fn normalize_docx_rs_zip_lookup(name: &str) -> String {
    let mut normalized = name.replace('\\', "/");
    if normalized.starts_with('/') {
        normalized.remove(0);
    }
    normalized
}

/// Mirrors `docx_rs::reader::rels::find_rels_filename`.
fn find_docx_rels_filename(part_path: &str) -> Option<String> {
    let path = Path::new(part_path);
    let dir = path.parent()?;
    let base = path.file_stem()?;
    let rels_path = dir.join("_rels").join(base).with_extension("xml.rels");
    rels_path.to_str().map(normalize_docx_rs_zip_lookup)
}

/// Mirrors `docx_rs::reader::rels::read_rels_xml` target path resolution.
fn resolve_docx_rs_rel_target(base_dir: &Path, target: &str) -> String {
    let joined = base_dir.join(target);
    normalize_docx_rs_zip_lookup(&joined.to_string_lossy())
}

fn rels_bytes_to_str<'a>(path: &str, bytes: &'a [u8]) -> Result<&'a str> {
    let stripped = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(bytes);
    std::str::from_utf8(stripped)
        .with_context(|| format!("DOCX relationship part '{path}' is not valid UTF-8"))
}

fn parse_package_rels(path: &str, bytes: &[u8]) -> Result<Vec<DocxRelEntry>> {
    let xml = rels_bytes_to_str(path, bytes)?;
    let doc = roxmltree::Document::parse(xml)
        .with_context(|| format!("Failed to parse DOCX package relationships '{path}'"))?;
    let mut rels = Vec::new();
    for node in doc.root_element().children().filter(|n| n.is_element()) {
        let mut rel_type = String::new();
        let mut target = String::new();
        for attr in node.attributes() {
            if attr.name() == "Type" {
                rel_type = attr.value().to_owned();
            } else if attr.name() == "Target" {
                target = attr.value().to_owned();
            }
        }
        rels.push(DocxRelEntry { rel_type, target });
    }
    Ok(rels)
}

fn parse_part_rels(path: &str, bytes: &[u8]) -> Result<Vec<DocxRelEntry>> {
    let xml = rels_bytes_to_str(path, bytes)?;
    let doc = roxmltree::Document::parse(xml)
        .with_context(|| format!("Failed to parse DOCX relationships '{path}'"))?;
    let mut rels = Vec::new();
    for node in doc.descendants().filter(|n| n.is_element()) {
        if node.tag_name().name() != "Relationship" {
            continue;
        }
        let mut rel_type = String::new();
        let mut target = String::new();
        for attr in node.attributes() {
            if attr.name() == "Type" {
                rel_type = attr.value().to_owned();
            } else if attr.name() == "Target" {
                target = attr.value().to_owned();
            }
        }
        rels.push(DocxRelEntry { rel_type, target });
    }
    Ok(rels)
}

/// Validates relationship-expanded allocations and BOM/empty safety across every
/// ZIP entry that `docx_rs::read_docx` actually reads.
fn validate_docx_relationships(
    entries: &HashMap<String, DocxEntrySummary>,
    rels_bytes: &HashMap<String, Vec<Vec<u8>>>,
) -> Result<()> {
    let mut budget = DocxReadBudget::new();

    // Package root parts always read by docx-rs.
    budget.account_entry(entries, "[Content_Types].xml", 1)?;
    budget.account_entry(entries, "_rels/.rels", 1)?;

    let mut document_paths: Vec<String> = Vec::new();
    if let Some(root_rels_copies) = rels_bytes.get("_rels/.rels") {
        for bytes in root_rels_copies {
            let pkg_rels = parse_package_rels("_rels/.rels", bytes)?;
            let mut found_main_doc = false;
            for rel in pkg_rels {
                budget.account_relationship()?;
                if rel.rel_type == DOCX_REL_OFFICE_DOCUMENT {
                    if !found_main_doc {
                        found_main_doc = true;
                        document_paths.push(rel.target);
                    }
                } else if rel.rel_type == DOCX_REL_CUSTOM_PROPERTIES {
                    budget.account_entry(entries, &rel.target, 1)?;
                }
            }
            if !found_main_doc {
                document_paths.push("word/document.xml".to_owned());
            }
        }
    } else {
        document_paths.push("word/document.xml".to_owned());
    }

    for doc_path in document_paths {
        budget.account_entry(entries, &doc_path, 1)?;

        let doc_dir = Path::new(&doc_path)
            .parent()
            .unwrap_or_else(|| Path::new(""));
        let Some(doc_rels_path) = find_docx_rels_filename(&doc_path) else {
            continue;
        };
        budget.account_entry(entries, &doc_rels_path, 1)?;

        let mut header_footer_rels: HashMap<String, (PathBuf, bool, bool)> = HashMap::new();
        if let Some(doc_rels_copies) = rels_bytes.get(&doc_rels_path) {
            for bytes in doc_rels_copies {
                let part_rels = parse_part_rels(&doc_rels_path, bytes)?;
                for rel in part_rels {
                    budget.account_relationship()?;
                    if rel.rel_type.ends_with("hyperlink") {
                        continue;
                    }
                    let resolved = resolve_docx_rs_rel_target(doc_dir, &rel.target);
                    match rel.rel_type.as_str() {
                        DOCX_REL_HEADER => {
                            budget.account_entry(entries, &resolved, 1)?;
                            if let Some(hf_rels_path) = find_docx_rels_filename(&resolved) {
                                budget.account_entry(entries, &hf_rels_path, 1)?;
                                let hf_dir = Path::new(&resolved)
                                    .parent()
                                    .unwrap_or_else(|| Path::new(""))
                                    .to_path_buf();
                                let slot = header_footer_rels
                                    .entry(hf_rels_path)
                                    .or_insert((hf_dir, false, false));
                                slot.1 = true;
                            }
                        }
                        DOCX_REL_FOOTER => {
                            budget.account_entry(entries, &resolved, 1)?;
                            if let Some(hf_rels_path) = find_docx_rels_filename(&resolved) {
                                budget.account_entry(entries, &hf_rels_path, 1)?;
                                let hf_dir = Path::new(&resolved)
                                    .parent()
                                    .unwrap_or_else(|| Path::new(""))
                                    .to_path_buf();
                                let slot = header_footer_rels
                                    .entry(hf_rels_path)
                                    .or_insert((hf_dir, false, false));
                                slot.2 = true;
                            }
                        }
                        DOCX_REL_THEME
                        | DOCX_REL_IMAGE
                        | DOCX_REL_COMMENTS
                        | DOCX_REL_COMMENTS_EXTENDED
                        | DOCX_REL_STYLES
                        | DOCX_REL_NUMBERING
                        | DOCX_REL_SETTINGS
                        | DOCX_REL_WEB_SETTINGS => {
                            budget.account_entry(entries, &resolved, 1)?;
                        }
                        _ => {}
                    }
                }
            }
        }

        // `docx-rs` invokes `add_images` on up to 3 header slots (default, first, even)
        // and up to 3 footer slots (default, first, even) from `section_property`.
        for (hf_rels_path, (hf_dir, used_as_header, used_as_footer)) in header_footer_rels {
            let slot_multiplier =
                u64::from(used_as_header) * 3 + u64::from(used_as_footer) * 3;
            if let Some(hf_rels_copies) = rels_bytes.get(&hf_rels_path) {
                for bytes in hf_rels_copies {
                    let part_rels = parse_part_rels(&hf_rels_path, bytes)?;
                    for rel in part_rels {
                        budget.account_relationship()?;
                        if rel.rel_type == DOCX_REL_IMAGE {
                            let resolved_img = resolve_docx_rs_rel_target(&hf_dir, &rel.target);
                            budget.account_entry(entries, &resolved_img, slot_multiplier)?;
                        }
                    }
                }
            }
        }
    }

    Ok(())
}

/// Validates a DOCX ZIP archive *before* passing it to `docx_rs::read_docx`, which
/// otherwise calls `read_to_end().unwrap()` unboundedly, indexes `data[0..3]`
/// unconditionally for UTF-8 BOM stripping (panicking on 0-byte or truncated BOM entries),
/// and re-reads relationship targets once per distinct `rId` (allowing relationship-amplification OOM).
fn validate_docx_archive(buffer: &[u8]) -> Result<()> {
    let mut archive =
        zip::ZipArchive::new(Cursor::new(buffer)).context("Invalid DOCX ZIP archive")?;
    if archive.len() > MAX_DOCX_ARCHIVE_ENTRIES {
        return Err(anyhow!(
            "DOCX archive contains too many entries ({} > {})",
            archive.len(),
            MAX_DOCX_ARCHIVE_ENTRIES
        ));
    }

    let mut total_decompressed: u64 = 0;
    let mut total_rels_bytes: u64 = 0;
    let mut scratch = [0u8; 16 * 1024];
    let mut entries: HashMap<String, DocxEntrySummary> = HashMap::with_capacity(archive.len());
    let mut rels_bytes: HashMap<String, Vec<Vec<u8>>> = HashMap::new();

    for i in 0..archive.len() {
        let mut entry = archive
            .by_index(i)
            .with_context(|| format!("Failed to inspect DOCX ZIP entry #{i}"))?;
        if entry.is_dir() {
            continue;
        }

        let raw_name = entry.name().to_owned();
        let lower = raw_name.replace('\\', "/").to_ascii_lowercase();
        let is_rels = lower.ends_with(".rels");
        let entry_cap = if is_rels {
            MAX_DOCX_RELS_XML_BYTES
        } else if lower.ends_with(".xml") {
            MAX_DOCX_DOCUMENT_XML_BYTES
        } else {
            MAX_DOCX_MEDIA_ENTRY_BYTES
        };

        let remaining_total = MAX_DOCX_TOTAL_ARCHIVE_BYTES.saturating_sub(total_decompressed);
        if remaining_total == 0 {
            return Err(anyhow!(
                "DOCX archive exceeds maximum allowed total decompressed size ({MAX_DOCX_TOTAL_ARCHIVE_BYTES} bytes)"
            ));
        }
        let max_allowed = if is_rels {
            let remaining_rels = MAX_DOCX_TOTAL_RELS_BYTES.saturating_sub(total_rels_bytes);
            if remaining_rels == 0 {
                return Err(anyhow!(
                    "DOCX relationship parts exceed maximum allowed size ({MAX_DOCX_TOTAL_RELS_BYTES} bytes)"
                ));
            }
            entry_cap.min(remaining_total).min(remaining_rels)
        } else {
            entry_cap.min(remaining_total)
        };

        let declared_size = entry.size();
        if declared_size > max_allowed {
            return Err(anyhow!(
                "DOCX entry '{}' exceeds maximum allowed decompressed size ({} > {} bytes)",
                raw_name,
                declared_size,
                max_allowed
            ));
        }

        // Stream-decompress with Read::take so forged ZIP headers cannot bypass caps
        // and corrupt DEFLATE/CRC streams return Err rather than panicking inside docx-rs.
        let mut captured_rels = if is_rels {
            Vec::with_capacity(usize::try_from(declared_size).unwrap_or(0).min(64 * 1024))
        } else {
            Vec::new()
        };
        let mut limited = (&mut entry).take(max_allowed + 1);
        let mut actual_len: u64 = 0;
        let mut prefix = [0u8; 3];
        let mut prefix_len = 0usize;

        loop {
            let n = limited
                .read(&mut scratch)
                .with_context(|| format!("Failed to decompress DOCX entry '{raw_name}'"))?;
            if n == 0 {
                break;
            }
            if prefix_len < 3 {
                let take_prefix = (3 - prefix_len).min(n);
                prefix[prefix_len..prefix_len + take_prefix]
                    .copy_from_slice(&scratch[..take_prefix]);
                prefix_len += take_prefix;
            }
            actual_len = actual_len.saturating_add(n as u64);
            if actual_len > max_allowed {
                return Err(anyhow!(
                    "DOCX entry '{}' exceeded maximum allowed decompressed size ({} bytes)",
                    raw_name,
                    max_allowed
                ));
            }
            if is_rels {
                captured_rels.extend_from_slice(&scratch[..n]);
            }
        }

        // Record whether docx-rs `read_zip` would panic on `data[0] == 0xef && data[1] == 0xbb && data[2] == 0xbf`.
        // Enforced in `validate_docx_relationships` only for entries `docx-rs` actually reads,
        // so harmless 0-byte unreferenced entries (e.g. empty docProps/* or placeholder blobs) remain compatible.
        let unsafe_for_read_zip = actual_len == 0 || (actual_len < 3 && prefix[0] == 0xEF);
        entries
            .entry(raw_name.clone())
            .and_modify(|existing| {
                existing.max_len = existing.max_len.max(actual_len);
                existing.unsafe_for_read_zip |= unsafe_for_read_zip;
            })
            .or_insert(DocxEntrySummary {
                max_len: actual_len,
                unsafe_for_read_zip,
            });

        if is_rels {
            total_rels_bytes = total_rels_bytes.saturating_add(actual_len);
            rels_bytes.entry(raw_name).or_default().push(captured_rels);
        }

        total_decompressed = total_decompressed.saturating_add(actual_len);
    }

    validate_docx_relationships(&entries, &rels_bytes)
}

pub fn read_docx_to_html(path: String, media_dir: Option<String>) -> Result<String> {
    let file = File::open(&path).context("Failed to open DOCX file")?;
    if let Ok(meta) = file.metadata() {
        if meta.len() > MAX_DOCX_FILE_BYTES {
            return Err(anyhow!(
                "DOCX file exceeds maximum allowed size ({} > {} bytes)",
                meta.len(),
                MAX_DOCX_FILE_BYTES
            ));
        }
    }
    let mut buffer = Vec::new();
    file.take(MAX_DOCX_FILE_BYTES + 1)
        .read_to_end(&mut buffer)
        .context("Failed to read DOCX file")?;
    if buffer.len() as u64 > MAX_DOCX_FILE_BYTES {
        return Err(anyhow!(
            "DOCX file exceeds maximum allowed size ({MAX_DOCX_FILE_BYTES} bytes)"
        ));
    }

    validate_docx_archive(&buffer)?;

    let docx = read_docx(&buffer).map_err(|e| anyhow!("Failed to parse DOCX: {:?}", e))?;

    // Extract media into the caller-provided temp cache dir (or OS temp fallback),
    // never beside user books in filesDir/books/.
    let resolved_media_dir = media_dir
        .filter(|d| !d.trim().is_empty())
        .unwrap_or_else(|| default_docx_media_dir(&path));
    let assets = extract_media_and_relationships(&buffer, &resolved_media_dir).unwrap_or_else(
        |_| DocxExtractedAssets {
            rels: HashMap::new(),
            extracted_media: HashMap::new(),
        },
    );
    let rels_map = &assets.rels;
    let extracted_media = Some(&assets.extracted_media);
    let table_header_flags = extract_table_header_rows(&buffer);
    let mut table_cursor = 0usize;

    // Check for multi-column section styling
    let mut container_style = String::new();
    if let Ok(sec_val) = serde_json::to_value(&docx.document.section_property) {
        if let Some(cols) = sec_val
            .get("columns")
            .or_else(|| sec_val.get("cols"))
            .and_then(|c| c.get("val").or_else(|| c.get("num")).or(Some(c)))
            .and_then(|v| v.as_u64())
        {
            if cols > 1 {
                container_style = format!(" style='column-count: {}; column-gap: 24px;'", cols);
            }
        }
    }

    let mut html_output = String::new();
    html_output.push_str(&format!("<div class='docx-content'{}>", container_style));

    for child in docx.document.children {
        match child {
            DocumentChild::Paragraph(paragraph) => {
                html_output.push_str(&convert_paragraph_to_html_block(
                    &paragraph,
                    &resolved_media_dir,
                    rels_map,
                    extracted_media,
                ));
            }
            DocumentChild::Table(table) => {
                let flags = table_header_flags.get(table_cursor).map(|v| v.as_slice());
                table_cursor += 1;
                html_output.push_str(&parse_table_to_html(
                    &table,
                    &resolved_media_dir,
                    rels_map,
                    extracted_media,
                    flags,
                ));
            }
            _ => {
                // StructuredDataTag, TableOfContents, Section, etc.
                if let Ok(child_val) = serde_json::to_value(&child) {
                    html_output.push_str(&process_json_node(
                        &child_val,
                        &resolved_media_dir,
                        rels_map,
                        extracted_media,
                    ));
                }
            }
        }
    }

    html_output.push_str("</div>");
    Ok(html_output)
}
