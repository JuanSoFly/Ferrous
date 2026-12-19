use anyhow::{Context, Result};
use std::sync::LazyLock;
use regex::Regex;
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct TxtChapter {
    pub title: String,
    pub html_content: String,
    pub raw_char_length: usize,
}

static WESTERN_CHAPTER_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^\s*(?:chapter|book|part|section|volume|act|canto)\s+([0-9]+|[a-z]+)\b\.?[\s:.\-—]*(.*)$").unwrap()
});

static ROMAN_NUMERAL_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^(?i:m{0,4}(?:cm|cd|d?c{0,3})(?:xc|xl|l?x{0,3})(?:ix|iv|v?i{1,3}))$").unwrap()
});

static CJK_CHAPTER_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^\s*(?:第\s*[0-9一二三四五六七八九十百千万零]+\s*[章回节卷集部篇幕]|楔子|序章|序言|前言|尾声|后记|番外\s*\d*)\s*(.*)$").unwrap()
});

static MD_HEADING_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^\s*#{1,3}\s+(.+)$").unwrap()
});

static GFM_DELIM_RE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^\s*\|?\s*:?-{1,}:?\s*(?:\|\s*:?-{1,}:?\s*)+\|?\s*$").unwrap()
});

fn split_pipe_row(line: &str) -> Vec<String> {
    let mut trimmed = line.trim();
    if trimmed.starts_with('|') {
        trimmed = &trimmed[1..];
    }
    if trimmed.ends_with('|') && !trimmed.ends_with("\\|") {
        trimmed = &trimmed[..trimmed.len() - 1];
    }
    let mut cells = Vec::new();
    let mut current = String::new();
    let mut escaped = false;
    for ch in trimmed.chars() {
        if escaped {
            if ch == '|' {
                current.push('|');
            } else {
                current.push('\\');
                current.push(ch);
            }
            escaped = false;
        } else if ch == '\\' {
            escaped = true;
        } else if ch == '|' {
            cells.push(current.trim().to_string());
            current.clear();
        } else {
            current.push(ch);
        }
    }
    if escaped {
        current.push('\\');
    }
    cells.push(current.trim().to_string());
    cells
}

fn parse_gfm_align(delim: &str) -> Option<&'static str> {
    let t = delim.trim();
    let left = t.starts_with(':');
    let right = t.ends_with(':');
    match (left, right) {
        (true, true) => Some("center"),
        (false, true) => Some("right"),
        (true, false) => Some("left"),
        (false, false) => None,
    }
}

fn try_parse_gfm_table(lines: &[&str], start: usize) -> Option<(String, usize, usize, usize)> {
    if start + 1 >= lines.len() {
        return None;
    }
    let header_line = lines[start];
    let delim_line = lines[start + 1];
    if !header_line.contains('|') || !GFM_DELIM_RE.is_match(delim_line) {
        return None;
    }
    let headers = split_pipe_row(header_line);
    let delims = split_pipe_row(delim_line);
    if headers.len() < 2 || headers.len() != delims.len() {
        return None;
    }
    let aligns: Vec<Option<&'static str>> = delims.iter().map(|d| parse_gfm_align(d)).collect();

    let mut end = start + 2;
    let mut body_rows: Vec<Vec<String>> = Vec::new();
    while end < lines.len() {
        let l = lines[end];
        if l.trim().is_empty() || !l.contains('|') {
            break;
        }
        let mut cells = split_pipe_row(l);
        cells.resize(headers.len(), String::new());
        body_rows.push(cells);
        end += 1;
    }

    let mut html = String::from("<table><thead><tr>");
    for (i, h) in headers.iter().enumerate() {
        match aligns[i] {
            Some(a) => html.push_str(&format!("<th align=\"{}\">{}</th>", a, escape_html(h))),
            None => html.push_str(&format!("<th>{}</th>", escape_html(h))),
        }
    }
    html.push_str("</tr></thead>");
    if !body_rows.is_empty() {
        html.push_str("<tbody>");
        for row in &body_rows {
            html.push_str("<tr>");
            for (i, c) in row.iter().take(headers.len()).enumerate() {
                match aligns[i] {
                    Some(a) => html.push_str(&format!("<td align=\"{}\">{}</td>", a, escape_html(c))),
                    None => html.push_str(&format!("<td>{}</td>", escape_html(c))),
                }
            }
            html.push_str("</tr>");
        }
        html.push_str("</tbody>");
    }
    html.push_str("</table>");

    let mut raw_chars = 0usize;
    let mut raw_bytes = 0usize;
    for l in &lines[start..end] {
        raw_chars += l.chars().count() + 1;
        raw_bytes += l.len() + 1;
    }
    Some((html, end - start, raw_chars, raw_bytes))
}

fn is_ascii_grid_border(trimmed: &str) -> bool {
    if !trimmed.starts_with('+') || !trimmed.ends_with('+') {
        return false;
    }
    if !trimmed.contains('-') && !trimmed.contains('=') {
        return false;
    }
    let plus_count = trimmed.chars().filter(|c| *c == '+').count();
    plus_count >= 3
        && trimmed
            .chars()
            .all(|c| c == '+' || c == '-' || c == '=')
}

fn is_unicode_box_top(trimmed: &str) -> bool {
    (trimmed.starts_with('┌') && trimmed.ends_with('┐') && trimmed.contains('┬'))
        || (trimmed.starts_with('╔') && trimmed.ends_with('╗') && trimmed.contains('╦'))
}

fn is_unicode_box_bottom(trimmed: &str) -> bool {
    (trimmed.starts_with('└') && trimmed.ends_with('┘'))
        || (trimmed.starts_with('╚') && trimmed.ends_with('╝'))
}

fn is_unicode_box_sep(trimmed: &str) -> bool {
    (trimmed.starts_with('├') && trimmed.ends_with('┤'))
        || (trimmed.starts_with('╠') && trimmed.ends_with('╣'))
}

fn is_grid_content_row(trimmed: &str, unicode: bool) -> bool {
    if unicode {
        (trimmed.starts_with('│') && trimmed.ends_with('│'))
            || (trimmed.starts_with('║') && trimmed.ends_with('║'))
    } else {
        trimmed.starts_with('|') && trimmed.ends_with('|')
    }
}

fn split_grid_row(trimmed: &str, unicode: bool) -> Vec<String> {
    let sep = if unicode {
        if trimmed.starts_with('║') { '║' } else { '│' }
    } else {
        '|'
    };
    let mut parts: Vec<String> = trimmed
        .split(sep)
        .map(|s| s.trim().to_string())
        .collect();
    if parts.len() >= 2 && parts.first().is_some_and(|s| s.is_empty()) {
        parts.remove(0);
    }
    if !parts.is_empty() && parts.last().is_some_and(|s| s.is_empty()) {
        parts.pop();
    }
    parts
}

fn try_parse_grid_table(lines: &[&str], start: usize) -> Option<(String, usize, usize, usize)> {
    let first_trimmed = lines[start].trim();
    let unicode = if is_unicode_box_top(first_trimmed) {
        true
    } else if is_ascii_grid_border(first_trimmed) {
        false
    } else {
        return None;
    };

    let mut end = start + 1;
    let mut saw_closing = false;
    while end < lines.len() {
        let t = lines[end].trim();
        if t.is_empty() {
            break;
        }
        if unicode {
            if is_unicode_box_bottom(t) {
                end += 1;
                saw_closing = true;
                break;
            }
            if is_unicode_box_sep(t) || is_grid_content_row(t, true) {
                end += 1;
            } else {
                break;
            }
        } else if is_ascii_grid_border(t) || is_grid_content_row(t, false) {
            end += 1;
            if is_ascii_grid_border(t) {
                saw_closing = true;
            }
        } else {
            break;
        }
    }

    if !saw_closing || end - start < 3 {
        return None;
    }

    let block = &lines[start..end];
    let mut raw_chars = 0usize;
    let mut raw_bytes = 0usize;
    for l in block {
        raw_chars += l.chars().count() + 1;
        raw_bytes += l.len() + 1;
    }

    // Attempt rectangular grid extraction; fallback to <pre class="ferrous-ascii-table">.
    let mut data_rows: Vec<Vec<String>> = Vec::new();
    let mut header_sep_after_row0 = false;
    let mut expected_cols: Option<usize> = None;
    let mut rectangular = true;

    for (rel_idx, raw_line) in block.iter().enumerate() {
        let t = raw_line.trim();
        if rel_idx == 0 {
            continue;
        }
        let is_sep = if unicode {
            is_unicode_box_sep(t) || is_unicode_box_bottom(t)
        } else {
            is_ascii_grid_border(t)
        };
        if is_sep {
            if data_rows.len() == 1 && rel_idx < block.len() - 1 {
                header_sep_after_row0 = true;
            }
            continue;
        }
        if !is_grid_content_row(t, unicode) {
            rectangular = false;
            break;
        }
        let cells = split_grid_row(t, unicode);
        if cells.len() < 2 {
            rectangular = false;
            break;
        }
        match expected_cols {
            None => expected_cols = Some(cells.len()),
            Some(cols) if cols != cells.len() => {
                rectangular = false;
                break;
            }
            _ => {}
        }
        data_rows.push(cells);
    }

    if !rectangular || data_rows.is_empty() || expected_cols.unwrap_or(0) < 2 {
        let mut pre = String::from("<pre class=\"ferrous-ascii-table\">");
        for l in block {
            pre.push_str(&escape_html(l));
            pre.push('\n');
        }
        pre.push_str("</pre>");
        return Some((pre, block.len(), raw_chars, raw_bytes));
    }

    let mut html = String::from("<table>");
    let body_start = if header_sep_after_row0 && data_rows.len() >= 2 {
        html.push_str("<thead><tr>");
        for c in &data_rows[0] {
            html.push_str(&format!("<th>{}</th>", escape_html(c)));
        }
        html.push_str("</tr></thead>");
        1
    } else {
        0
    };
    html.push_str("<tbody>");
    for row in &data_rows[body_start..] {
        html.push_str("<tr>");
        for c in row {
            html.push_str(&format!("<td>{}</td>", escape_html(c)));
        }
        html.push_str("</tr>");
    }
    html.push_str("</tbody></table>");

    Some((html, block.len(), raw_chars, raw_bytes))
}

fn looks_numeric_or_formatted_value(cell: &str) -> bool {
    let t = cell.trim();
    if t.is_empty() {
        return false;
    }
    let stripped = t.trim_matches(|c: char| matches!(c, '$' | '€' | '£' | '%' | ',' | '.' | '+' | '-' | ' '));
    !stripped.is_empty() && stripped.chars().all(|c| c.is_ascii_digit())
}

fn try_parse_tsv_table(lines: &[&str], start: usize) -> Option<(String, usize, usize, usize)> {
    let mut rows: Vec<Vec<&str>> = Vec::new();
    let mut col_count: Option<usize> = None;
    let mut end = start;

    while end < lines.len() {
        let l = lines[end];
        if l.trim().is_empty() || l.chars().count() > 180 || !l.trim().contains('\t') {
            break;
        }
        let parts: Vec<&str> = l.split('\t').map(|s| s.trim()).collect();
        if parts.len() < 2 || parts.len() > 12 {
            break;
        }
        match col_count {
            None => col_count = Some(parts.len()),
            Some(c) if c != parts.len() => break,
            _ => {}
        }
        rows.push(parts);
        end += 1;
    }

    if rows.len() < 3 {
        return None;
    }
    // Reject tab-indented prose blocks or trailing-tab lines
    if rows.iter().all(|r| r.first().is_some_and(|c| c.is_empty()))
        || rows.iter().all(|r| r.last().is_some_and(|c| c.is_empty()))
    {
        return None;
    }

    let row0_is_labels = rows[0].iter().all(|c| {
        !c.is_empty() && c.chars().count() <= 32 && !looks_numeric_or_formatted_value(c)
    });
    let body_has_numeric = rows[1..]
        .iter()
        .any(|r| r.iter().any(|c| looks_numeric_or_formatted_value(c)));
    let promote_header = row0_is_labels && body_has_numeric;

    let mut html = String::from("<table>");
    let body_start = if promote_header {
        html.push_str("<thead><tr>");
        for c in &rows[0] {
            html.push_str(&format!("<th>{}</th>", escape_html(c)));
        }
        html.push_str("</tr></thead>");
        1
    } else {
        0
    };
    html.push_str("<tbody>");
    for row in &rows[body_start..] {
        html.push_str("<tr>");
        for c in row {
            html.push_str(&format!("<td>{}</td>", escape_html(c)));
        }
        html.push_str("</tr>");
    }
    html.push_str("</tbody></table>");

    let mut raw_chars = 0usize;
    let mut raw_bytes = 0usize;
    for l in &lines[start..end] {
        raw_chars += l.chars().count() + 1;
        raw_bytes += l.len() + 1;
    }
    Some((html, end - start, raw_chars, raw_bytes))
}

const NUMBER_WORDS: &[&str] = &[
    "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen",
    "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy",
    "eighty", "ninety", "hundred", "first", "second", "third", "fourth", "fifth",
    "sixth", "seventh", "eighth", "ninth", "tenth",
];

fn is_valid_chapter_identifier(id: &str) -> bool {
    let lower = id.to_lowercase();
    lower.chars().all(|c| c.is_ascii_digit())
        || NUMBER_WORDS.contains(&lower.as_str())
        || ROMAN_NUMERAL_RE.is_match(&lower)
}

fn ends_with_sentence_punct(text: &str) -> bool {
    let trimmed = text.trim_end();
    trimmed.ends_with('.')
        || trimmed.ends_with('?')
        || trimmed.ends_with('!')
        || trimmed.ends_with(',')
        || trimmed.ends_with(';')
        || trimmed.ends_with(':')
        || trimmed.ends_with('"')
}

fn match_chapter_heading(trimmed: &str, preceded_by_empty: bool) -> Option<String> {
    if !preceded_by_empty || trimmed.len() >= 80 {
        return None;
    }

    if let Some(caps) = MD_HEADING_RE.captures(trimmed) {
        let heading_text = caps.get(1).map_or("", |m| m.as_str()).trim();
        if !heading_text.is_empty() {
            return Some(heading_text.to_string());
        }
    }

    if CJK_CHAPTER_RE.is_match(trimmed) {
        return Some(trimmed.to_string());
    }

    if let Some(caps) = WESTERN_CHAPTER_RE.captures(trimmed) {
        let id_part = caps.get(1).map_or("", |m| m.as_str());
        let subtitle = caps.get(2).map_or("", |m| m.as_str()).trim();

        if is_valid_chapter_identifier(id_part)
            && (subtitle.is_empty() || !ends_with_sentence_punct(subtitle))
        {
            return Some(trimmed.to_string());
        }
    }

    None
}

fn decode_txt_bytes(raw_bytes: &[u8]) -> String {
    if raw_bytes.is_empty() {
        return String::new();
    }

    // 1. Check for explicit UTF-8 BOM
    if raw_bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return String::from_utf8_lossy(&raw_bytes[3..]).into_owned();
    }

    // 2. Check for UTF-16LE BOM
    if raw_bytes.starts_with(&[0xFF, 0xFE]) {
        let u16_slice: Vec<u16> = raw_bytes[2..]
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| u16::from_le_bytes(*c))
            .collect();
        return String::from_utf16_lossy(&u16_slice);
    }

    // 3. Check for UTF-16BE BOM
    if raw_bytes.starts_with(&[0xFE, 0xFF]) {
        let u16_slice: Vec<u16> = raw_bytes[2..]
            .as_chunks::<2>()
            .0
            .iter()
            .map(|c| u16::from_be_bytes(*c))
            .collect();
        return String::from_utf16_lossy(&u16_slice);
    }

    // 4. Sample-bounded charset detection via chardetng (capped at 64 KB)
    let sample_len = raw_bytes.len().min(65_536);
    let sample = &raw_bytes[..sample_len];

    let mut detector = chardetng::EncodingDetector::new();
    detector.feed(sample, raw_bytes.len() <= 65_536);
    let encoding = detector.guess(None, true);

    let (decoded, _, _) = encoding.decode(raw_bytes);
    decoded.into_owned()
}

fn base64_encode(data: &[u8]) -> String {
    const CHARSET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut result = String::with_capacity(data.len().div_ceil(3) * 4);
    for chunk in data.chunks(3) {
        let b = chunk.len();
        let val = match b {
            3 => ((chunk[0] as u32) << 16) | ((chunk[1] as u32) << 8) | (chunk[2] as u32),
            2 => ((chunk[0] as u32) << 16) | ((chunk[1] as u32) << 8),
            1 => (chunk[0] as u32) << 16,
            _ => unreachable!(),
        };
        result.push(CHARSET[((val >> 18) & 63) as usize] as char);
        result.push(CHARSET[((val >> 12) & 63) as usize] as char);
        if b > 1 {
            result.push(CHARSET[((val >> 6) & 63) as usize] as char);
        } else {
            result.push('=');
        }
        if b > 2 {
            result.push(CHARSET[(val & 63) as usize] as char);
        } else {
            result.push('=');
        }
    }
    result
}

fn escape_html(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&#x27;")
}

const SOFT_BREAK_BYTES: usize = 45 * 1024; // 45 KB soft limit (splits on blank line)
const HARD_BREAK_BYTES: usize = 60 * 1024; // 60 KB hard limit (splits on newline or char boundary)

fn flush_active_chapter(
    chapters: &mut Vec<TxtChapter>,
    title: &str,
    html: &mut String,
    raw_chars: &mut usize,
    bytes: &mut usize,
) {
    if *raw_chars > 0 || !html.is_empty() {
        html.push_str("</div>");
        chapters.push(TxtChapter {
            title: title.to_string(),
            html_content: std::mem::take(html),
            raw_char_length: *raw_chars,
        });
        *raw_chars = 0;
        *bytes = 0;
        html.push_str("<div class='txt-content'>");
    }
}

pub(crate) fn parse_txt_to_chapters(full_text: &str) -> Vec<TxtChapter> {
    let lines: Vec<&str> = full_text.lines().collect();
    let mut idx: usize = 0;

    let mut chapters: Vec<TxtChapter> = Vec::new();
    let mut current_title = "Beginning".to_string();
    let mut current_html = String::from("<div class='txt-content'>");
    let mut current_raw_chars: usize = 0;
    let mut current_bytes: usize = 0;
    let mut preceded_by_empty = true;

    while idx < lines.len() {
        let line = lines[idx];
        let trimmed = line.trim();

        // 1. Handle fenced blocks (mermaid + non-mermaid code fences kept atomic,
        //    requiring a closing fence within 500 lines so an unclosed fence cannot
        //    swallow the rest of a book).
        let has_closing_fence = trimmed.starts_with("```")
            && (idx + 1..lines.len().min(idx + 501))
                .any(|j| lines[j].trim().starts_with("```"));

        if trimmed.starts_with("```mermaid") && has_closing_fence {
            let mut mermaid_content = String::new();
            let mut block_chars = line.chars().count() + 1;
            let mut block_bytes = line.len() + 1;
            idx += 1;
            while idx < lines.len() {
                let inner = lines[idx];
                block_chars += inner.chars().count() + 1;
                block_bytes += inner.len() + 1;
                idx += 1;
                if inner.trim().starts_with("```") {
                    break;
                }
                mermaid_content.push_str(inner);
                mermaid_content.push('\n');
            }
            if !mermaid_content.trim().is_empty() {
                let encoded = base64_encode(mermaid_content.trim().as_bytes());
                current_html.push_str(&format!(
                    "<img src=\"https://mermaid.ink/svg/{}\" style=\"max-width: 100%; display: block; margin: 20px auto;\" />",
                    encoded
                ));
            }
            current_raw_chars += block_chars;
            current_bytes += block_bytes;
            preceded_by_empty = false;
            continue;
        }

        if trimmed.starts_with("```") && has_closing_fence {
            if current_bytes >= HARD_BREAK_BYTES {
                flush_active_chapter(
                    &mut chapters,
                    &current_title,
                    &mut current_html,
                    &mut current_raw_chars,
                    &mut current_bytes,
                );
                current_title = format!("Section {}", chapters.len() + 1);
            }
            let mut code_content = String::new();
            let mut block_chars = line.chars().count() + 1;
            let mut block_bytes = line.len() + 1;
            idx += 1;
            while idx < lines.len() {
                let inner = lines[idx];
                block_chars += inner.chars().count() + 1;
                block_bytes += inner.len() + 1;
                idx += 1;
                if inner.trim().starts_with("```") {
                    break;
                }
                code_content.push_str(&escape_html(inner));
                code_content.push('\n');
            }
            current_html.push_str(&format!("<pre><code>{}</code></pre>", code_content));
            current_raw_chars += block_chars;
            current_bytes += block_bytes;
            preceded_by_empty = false;
            continue;
        }

        // 2. Chapter heading check (only outside fences)
        if let Some(heading_title) = match_chapter_heading(trimmed, preceded_by_empty) {
            flush_active_chapter(
                &mut chapters,
                &current_title,
                &mut current_html,
                &mut current_raw_chars,
                &mut current_bytes,
            );
            current_html.push_str(&format!(
                "<h3 class='chapter-heading' style='margin-top: 24px; margin-bottom: 16px;'>{}</h3>",
                escape_html(&heading_title)
            ));
            current_title = heading_title;
            current_raw_chars += line.chars().count() + 1;
            current_bytes += line.len() + 1;
            preceded_by_empty = false;
            idx += 1;
            continue;
        }

        // 3. Multi-line table blocks kept atomic across 45/60 KB virtual slicing
        if let Some((table_html, consumed, raw_c, raw_b)) = try_parse_gfm_table(&lines, idx)
            .or_else(|| try_parse_grid_table(&lines, idx))
            .or_else(|| try_parse_tsv_table(&lines, idx))
        {
            if current_bytes >= HARD_BREAK_BYTES {
                flush_active_chapter(
                    &mut chapters,
                    &current_title,
                    &mut current_html,
                    &mut current_raw_chars,
                    &mut current_bytes,
                );
                current_title = format!("Section {}", chapters.len() + 1);
            }
            current_html.push_str(&table_html);
            current_raw_chars += raw_c;
            current_bytes += raw_b;
            preceded_by_empty = false;
            idx += consumed;
            continue;
        }

        // 4. Two-Tier Virtual Slicing
        // Soft Break: when chapter >= 45 KB and line is empty
        if current_bytes >= SOFT_BREAK_BYTES && trimmed.is_empty() {
            flush_active_chapter(
                &mut chapters,
                &current_title,
                &mut current_html,
                &mut current_raw_chars,
                &mut current_bytes,
            );
            current_title = format!("Section {}", chapters.len() + 1);
            preceded_by_empty = true;
            idx += 1;
            continue;
        }

        // Hard Break: when chapter >= 60 KB on standard newline
        if current_bytes >= HARD_BREAK_BYTES {
            flush_active_chapter(
                &mut chapters,
                &current_title,
                &mut current_html,
                &mut current_raw_chars,
                &mut current_bytes,
            );
            current_title = format!("Section {}", chapters.len() + 1);
        }

        // 5. Render empty lines
        if trimmed.is_empty() {
            current_html.push_str("<div style='height: 12px;'></div>");
            current_raw_chars += 1;
            current_bytes += 1;
            preceded_by_empty = true;
            idx += 1;
            continue;
        }

        preceded_by_empty = false;
        idx += 1;

        // 6. Count leading spaces for indentation
        let leading_spaces = line.len() - line.trim_start().len();
        let indent_px = (leading_spaces * 8).min(160);

        // 7. Check for horizontal separators
        if trimmed.len() >= 3
            && (trimmed.chars().all(|c| c == '-')
                || trimmed.chars().all(|c| c == '_')
                || trimmed.chars().all(|c| c == '='))
        {
            current_html.push_str("<hr />");
            current_raw_chars += line.chars().count() + 1;
            current_bytes += line.len() + 1;
            continue;
        }

        // 8. Check for bullet list items
        if trimmed.starts_with('•')
            || trimmed.starts_with('*')
            || (trimmed.starts_with('-') && !trimmed.starts_with("--"))
        {
            let content_start = trimmed.char_indices().nth(1).map_or(0, |(i, _)| i);
            let content = trimmed[content_start..].trim();
            current_html.push_str(&format!(
                "<p class='list-item' style='margin-left: {}px; text-indent: -16px; padding-left: 16px;'>• &nbsp;{}</p>",
                indent_px + 16,
                escape_html(content)
            ));
            current_raw_chars += line.chars().count() + 1;
            current_bytes += line.len() + 1;
            continue;
        }

        // 9. Check for checkbox choice items
        if let Some(rest) = trimmed.strip_prefix("()") {
            let content = rest.trim();
            current_html.push_str(&format!(
                "<p class='choice-item' style='margin-left: {}px;'>() &nbsp;{}</p>",
                indent_px + 24,
                escape_html(content)
            ));
            current_raw_chars += line.chars().count() + 1;
            current_bytes += line.len() + 1;
            continue;
        }

        // 10. Check for numbered lists
        let is_numbered = trimmed
            .chars()
            .next()
            .is_some_and(|c| c.is_ascii_digit())
            && trimmed.contains('.');
        if is_numbered {
            if let Some(dot_idx) = trimmed.find('.') {
                let prefix = &trimmed[..=dot_idx];
                let content = trimmed[dot_idx + 1..].trim();
                current_html.push_str(&format!(
                    "<p class='list-item' style='margin-left: {}px; text-indent: -20px; padding-left: 20px;'>{} &nbsp;{}</p>",
                    indent_px + 16,
                    prefix,
                    escape_html(content)
                ));
                current_raw_chars += line.chars().count() + 1;
                current_bytes += line.len() + 1;
                continue;
            }
        }

        // 11. Check for header blocks
        let is_heading = trimmed.len() < 80 && trimmed.ends_with(':');
        if is_heading {
            current_html.push_str(&format!(
                "<h4 style='margin-top: 16px; margin-bottom: 8px; margin-left: {}px;'>{}</h4>",
                indent_px,
                escape_html(trimmed)
            ));
            current_raw_chars += line.chars().count() + 1;
            current_bytes += line.len() + 1;
            continue;
        }

        // 12. Default text paragraph
        if indent_px > 0 {
            current_html.push_str(&format!(
                "<p style='margin-left: {}px;'>{}</p>",
                indent_px,
                escape_html(trimmed)
            ));
        } else {
            current_html.push_str(&format!("<p>{}</p>", escape_html(trimmed)));
        }
        current_raw_chars += line.chars().count() + 1;
        current_bytes += line.len() + 1;
    }

    // Flush final chapter
    flush_active_chapter(
        &mut chapters,
        &current_title,
        &mut current_html,
        &mut current_raw_chars,
        &mut current_bytes,
    );

    if chapters.is_empty() {
        chapters.push(TxtChapter {
            title: "Beginning".to_string(),
            html_content: "<div class='txt-content'></div>".to_string(),
            raw_char_length: 0,
        });
    }

    chapters
}

#[flutter_rust_bridge::frb]
pub fn read_txt(path: String) -> Result<Vec<TxtChapter>> {
    let raw_bytes = std::fs::read(&path).context("Failed to read TXT file")?;
    let full_text = decode_txt_bytes(&raw_bytes);
    Ok(parse_txt_to_chapters(&full_text))
}

#[flutter_rust_bridge::frb]
pub fn read_txt_to_html(path: String) -> Result<String> {
    let chapters = read_txt(path)?;
    Ok(serde_json::to_string(&chapters)?)
}
