use anyhow::{Context, Result};
use docx_rs::{
    read_docx, Bold, DocumentChild, Italic, Paragraph, ParagraphChild, RunChild, Table,
};
use regex::Regex;
use std::collections::HashMap;
use std::fs::{self, File};
use std::io::{Cursor, Read};
use std::path::Path;
use std::sync::OnceLock;

static RID_REGEX: OnceLock<Regex> = OnceLock::new();
static RELS_ID_TARGET_RE: OnceLock<Regex> = OnceLock::new();
static RELS_TARGET_ID_RE: OnceLock<Regex> = OnceLock::new();

fn get_rid_regex() -> &'static Regex {
    RID_REGEX.get_or_init(|| Regex::new(r#"rId\d+"#).unwrap())
}

fn escape_html(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&#x27;")
}

/// Opens the DOCX ZIP archive once from the in-memory [buffer], extracts
/// uncached `word/media/*` assets, and parses `word/_rels/document.xml.rels`.
fn extract_media_and_relationships(
    buffer: &[u8],
    media_dir: &str,
) -> Result<HashMap<String, String>> {
    let mut archive = zip::ZipArchive::new(Cursor::new(buffer))?;
    let mut rels = HashMap::new();

    for i in 0..archive.len() {
        let mut entry = archive.by_index(i)?;
        let outpath = match entry.enclosed_name() {
            Some(p) => p.to_owned(),
            None => continue,
        };
        let outpath_str = outpath.to_string_lossy();

        if outpath_str == "word/_rels/document.xml.rels" {
            let mut content = String::new();
            if entry.read_to_string(&mut content).is_ok() {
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
            let dest_path = Path::new(media_dir).join(&outpath);
            let already_cached = dest_path
                .metadata()
                .map(|m| m.len() == entry.size())
                .unwrap_or(false);
            if !already_cached {
                if let Some(parent) = dest_path.parent() {
                    let _ = fs::create_dir_all(parent);
                }
                if let Ok(mut outfile) = File::create(&dest_path) {
                    let _ = std::io::copy(&mut entry, &mut outfile);
                }
            }
        }
    }

    Ok(rels)
}

fn parse_run_json_to_html(
    run_val: &serde_json::Value,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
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
                            let clean_target = target.trim_start_matches('/');
                            let img_path = if clean_target.starts_with("word/") {
                                format!("{}/{}", media_dir, clean_target)
                            } else {
                                format!("{}/word/{}", media_dir, clean_target)
                            };
                            text_content.push_str(&format!(
                                "<img src=\"file://{}\" style=\"max-width: 100%; display: block; margin: 16px auto;\" />",
                                img_path
                            ));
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
                                let clean_target = target.trim_start_matches('/');
                                let img_path = if clean_target.starts_with("word/") {
                                    format!("{}/{}", media_dir, clean_target)
                                } else {
                                    format!("{}/word/{}", media_dir, clean_target)
                                };
                                text_content.push_str(&format!(
                                    "<img src=\"file://{}\" style=\"max-width: 100%; display: block; margin: 16px auto;\" />",
                                    img_path
                                ));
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
                                    let clean_target = target.trim_start_matches('/');
                                    let img_path = if clean_target.starts_with("word/") {
                                        format!("{}/{}", media_dir, clean_target)
                                    } else {
                                        format!("{}/word/{}", media_dir, clean_target)
                                    };
                                    text_content.push_str(&format!(
                                        "<img src=\"file://{}\" style=\"max-width: 100%; display: block; margin: 16px auto;\" />",
                                        img_path
                                    ));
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
                                    inner_html.push_str(&parse_run_json_to_html(run_val, media_dir, rels_map));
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
                                    html.push_str(&parse_run_json_to_html(run_val, media_dir, rels_map));
                                }
                            }
                        }
                        "structuredDataTag" => {
                            if let Some(children) = data.get("children").and_then(|c| c.as_array()) {
                                for c in children {
                                    html.push_str(&parse_run_json_to_html(c, media_dir, rels_map));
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

    let para_content = parse_paragraph_to_html(paragraph, media_dir, rels_map);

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
    use std::io::Cursor;
    let cursor = Cursor::new(zip_bytes);
    let Ok(mut archive) = zip::ZipArchive::new(cursor) else {
        return Vec::new();
    };
    let Ok(mut xml_file) = archive.by_name("word/document.xml") else {
        return Vec::new();
    };
    let mut xml = String::new();
    if xml_file.read_to_string(&mut xml).is_err() {
        return Vec::new();
    }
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

pub(crate) fn serialize_table_json_to_html(
    table_val: &serde_json::Value,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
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
                    buf.push_str(&process_json_node_inner(child, media_dir, rels_map, true));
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
    tbl_header_rows: Option<&[bool]>,
) -> String {
    match serde_json::to_value(table) {
        Ok(val) => serialize_table_json_to_html(&val, media_dir, rels_map, tbl_header_rows),
        Err(_) => String::new(),
    }
}

fn process_json_node(
    node: &serde_json::Value,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
) -> String {
    process_json_node_inner(node, media_dir, rels_map, false)
}

fn process_json_node_inner(
    node: &serde_json::Value,
    media_dir: &str,
    rels_map: &HashMap<String, String>,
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
                        text.push_str(&parse_run_json_to_html(c, media_dir, rels_map));
                    } else if c_type == "hyperlink" {
                        let c_data = c.get("data").unwrap_or(c);
                        let anchor = c_data.get("anchor").and_then(|a| a.as_str());
                        let target = c_data.get("target").and_then(|t| t.as_str());
                        let rid = c_data.get("id").and_then(|id| id.as_str());
                        let resolved_target = target.or_else(|| rid.and_then(|id| rels_map.get(id).map(|s| s.as_str())));

                        let mut inner_html = String::new();
                        if let Some(runs) = c_data.get("children").and_then(|ch| ch.as_array()) {
                            for r in runs {
                                inner_html.push_str(&parse_run_json_to_html(r, media_dir, rels_map));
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
            html.push_str(&serialize_table_json_to_html(node, media_dir, rels_map, None));
        }
        "structuredDataTag" | "tableOfContents" | "section" => {
            if let Some(children) = data.get("children").and_then(|c| c.as_array()) {
                for child in children {
                    html.push_str(&process_json_node_inner(child, media_dir, rels_map, in_table_cell));
                }
            }
        }
        _ => {
            // General children traversal
            if let Some(children) = data.get("children").and_then(|c| c.as_array()) {
                for child in children {
                    html.push_str(&process_json_node_inner(child, media_dir, rels_map, in_table_cell));
                }
            }
        }
    }

    html
}

pub fn read_docx_to_html(path: String) -> Result<String> {
    let mut file = File::open(&path).context("Failed to open DOCX file")?;
    let mut buffer = Vec::new();
    file.read_to_end(&mut buffer).context("Failed to read DOCX file")?;

    let docx = read_docx(&buffer).map_err(|e| anyhow::anyhow!("Failed to parse DOCX: {:?}", e))?;

    // Derive media cache directory from resolved DOCX path and open ZIP once in memory
    let media_dir = format!("{}_media", path);
    let rels_map = extract_media_and_relationships(&buffer, &media_dir).unwrap_or_default();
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
                html_output.push_str(&convert_paragraph_to_html_block(&paragraph, &media_dir, &rels_map));
            }
            DocumentChild::Table(table) => {
                let flags = table_header_flags.get(table_cursor).map(|v| v.as_slice());
                table_cursor += 1;
                html_output.push_str(&parse_table_to_html(&table, &media_dir, &rels_map, flags));
            }
            _ => {
                // StructuredDataTag, TableOfContents, Section, etc.
                if let Ok(child_val) = serde_json::to_value(&child) {
                    html_output.push_str(&process_json_node(&child_val, &media_dir, &rels_map));
                }
            }
        }
    }

    html_output.push_str("</div>");
    Ok(html_output)
}
