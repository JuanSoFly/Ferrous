use anyhow::Result;
use scraper::{Html, Selector};
use unicode_segmentation::UnicodeSegmentation;
use crate::timed;

/// A word span with UTF-16 code-unit offsets.
#[derive(Debug, Clone)]
pub struct WordSpan {
    pub start: u32,
    pub end: u32,
    pub text: String,
}

/// A sentence span with UTF-16 code-unit offsets.
#[derive(Debug, Clone)]
pub struct SentenceSpan {
    pub start: u32,
    pub end: u32,
}

/// Pre-computed text highlight data for fast TTS highlighting.
#[derive(Debug, Clone)]
pub struct TextHighlightData {
    pub words: Vec<WordSpan>,
    pub sentences: Vec<SentenceSpan>,
    pub normalized_text: String,
}

fn is_stripped_invisible(ch: char) -> bool {
    matches!(ch, '\u{200B}' | '\u{00AD}' | '\u{FFFC}' | '\u{FFFD}')
}

/// Normalize text for TTS with the same contract as Dart's `NormalizedTextMap`:
/// strip invisible layout characters, map NBSP to space, collapse whitespace runs, and trim.
fn normalize_text(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut in_whitespace = false;

    for ch in text.chars() {
        if is_stripped_invisible(ch) {
            continue;
        }
        let mapped = if ch == '\u{00A0}' { ' ' } else { ch };
        if mapped.is_whitespace() || mapped == '\u{FEFF}' {
            if out.is_empty() || in_whitespace {
                continue;
            }
            out.push(' ');
            in_whitespace = true;
        } else {
            out.push(mapped);
            in_whitespace = false;
        }
    }

    if out.ends_with(' ') {
        out.pop();
    }

    out
}

fn utf16_offset_to_byte_index(text: &str, utf16_target: usize) -> usize {
    let mut utf16_seen = 0usize;
    for (byte_idx, ch) in text.char_indices() {
        if utf16_seen >= utf16_target {
            return byte_idx;
        }
        utf16_seen += ch.len_utf16();
    }
    text.len()
}

pub fn precompute_text_highlights(text: String) -> TextHighlightData {
    timed!("precompute_text_highlights", {
        let normalized = normalize_text(&text);

        if normalized.is_empty() {
            return TextHighlightData {
                words: Vec::new(),
                sentences: Vec::new(),
                normalized_text: normalized,
            };
        }

        // Extract alphanumeric words with UTF-16 code-unit offsets.
        let mut words = Vec::new();
        let mut utf16_offset = 0u32;

        for word in normalized.split_word_bounds() {
            let word_len = word.encode_utf16().count() as u32;

            if word.chars().any(char::is_alphanumeric) {
                words.push(WordSpan {
                    start: utf16_offset,
                    end: utf16_offset + word_len,
                    text: word.to_string(),
                });
            }

            utf16_offset += word_len;
        }

        // Extract sentences with UTF-16 code-unit offsets.
        let mut sentences = Vec::new();
        utf16_offset = 0;

        for sentence in normalized.split_sentence_bounds() {
            let sentence_len = sentence.encode_utf16().count() as u32;
            let trimmed = sentence.trim();

            if !trimmed.is_empty() {
                let leading_ws = sentence.len() - sentence.trim_start().len();
                let leading_utf16 = sentence[..leading_ws].encode_utf16().count() as u32;
                let trailing_ws = sentence.len() - sentence.trim_end().len();
                let trailing_utf16 = sentence[sentence.len() - trailing_ws..]
                    .encode_utf16()
                    .count() as u32;

                sentences.push(SentenceSpan {
                    start: utf16_offset + leading_utf16,
                    end: utf16_offset + sentence_len - trailing_utf16,
                });
            }

            utf16_offset += sentence_len;
        }

        TextHighlightData {
            words,
            sentences,
            normalized_text: normalized,
        }
    })
}

pub fn find_sentence_for_offset(
    sentences: &[SentenceSpan],
    offset: u32,
) -> Option<SentenceSpan> {
    if sentences.is_empty() {
        return None;
    }
    if let Some(found) = sentences
        .iter()
        .find(|sentence| offset >= sentence.start && offset < sentence.end)
    {
        return Some(found.clone());
    }
    sentences
        .iter()
        .find(|sentence| sentence.start > offset)
        .cloned()
        .or_else(|| sentences.last().cloned())
}

pub fn insert_html_highlight(
    html: String,
    highlight_start: u32,
    highlight_end: u32,
    tag_name: String,
) -> Result<String> {
    if highlight_start >= highlight_end {
        return Ok(html);
    }

    let text_content = extract_text_from_html(&html);
    let normalized = normalize_text(&text_content);

    if normalized.is_empty() {
        return Ok(html);
    }

    let total_utf16 = normalized.encode_utf16().count();
    let start_utf16 = highlight_start as usize;
    let end_utf16 = (highlight_end as usize).min(total_utf16);

    if start_utf16 >= total_utf16 || end_utf16 <= start_utf16 {
        return Ok(html);
    }

    let start_byte = utf16_offset_to_byte_index(&normalized, start_utf16);
    let end_byte = utf16_offset_to_byte_index(&normalized, end_utf16);
    if start_byte >= end_byte {
        return Ok(html);
    }

    let highlight_text = &normalized[start_byte..end_byte];

    if let Some(pos) = html.find(highlight_text) {
        let mut result = String::with_capacity(html.len() + tag_name.len() * 2 + 10);
        result.push_str(&html[..pos]);
        result.push('<');
        result.push_str(&tag_name);
        result.push('>');
        result.push_str(highlight_text);
        result.push_str("</");
        result.push_str(&tag_name);
        result.push('>');
        result.push_str(&html[pos + highlight_text.len()..]);
        return Ok(result);
    }

    Ok(html)
}

fn extract_text_from_html(html: &str) -> String {
    let document = Html::parse_document(html);
    let selector = Selector::parse("body").ok();

    let mut text = String::new();

    if let Some(sel) = selector {
        for element in document.select(&sel) {
            text.push_str(&element.text().collect::<String>());
        }
    } else {
        for node in document.root_element().descendants() {
            if let Some(text_node) = node.value().as_text() {
                text.push_str(text_node);
            }
        }
    }

    text
}

/// Test function for TTS text module.
pub fn test_tts_text_module() -> String {
    let test_text = "Hello world. This is a test.";
    let data = precompute_text_highlights(test_text.to_string());
    format!(
        "Words: {}, Sentences: {}, Normalized: '{}'",
        data.words.len(),
        data.sentences.len(),
        data.normalized_text
    )
}
