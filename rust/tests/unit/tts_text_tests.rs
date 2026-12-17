use crate::api::tts_text::{
    find_sentence_for_offset, precompute_text_highlights, SentenceSpan,
};

fn slice_utf16(text: &str, start: u32, end: u32) -> String {
    let units: Vec<u16> = text.encode_utf16().collect();
    String::from_utf16(&units[start as usize..end as usize]).expect("valid UTF-16 slice")
}

#[test]
fn normalizes_invisibles_nbsp_and_whitespace_consistently() {
    let input = "  Hello\u{00AD}world\u{200B} \u{FFFC}\u{FFFD} \u{00A0}  next\t\nline.  ";
    let data = precompute_text_highlights(input.to_string());
    assert_eq!(data.normalized_text, "Helloworld next line.");
}

#[test]
fn filters_standalone_punctuation_tokens_from_words() {
    let input = "\"Wait,\" he said; \"don't go!\" — 1984.";
    let data = precompute_text_highlights(input.to_string());
    let tokens: Vec<&str> = data.words.iter().map(|w| w.text.as_str()).collect();
    assert_eq!(tokens, vec!["Wait", "he", "said", "don't", "go", "1984"]);

    for word in &data.words {
        assert_eq!(
            slice_utf16(&data.normalized_text, word.start, word.end),
            word.text,
            "UTF-16 slice mismatch for {word:?}"
        );
    }
}

#[test]
fn computes_utf16_offsets_across_astral_characters() {
    // 🌟 is U+1F31F -> 1 scalar, 2 UTF-16 code units.
    let input = "A 🌟 star shines. 🌟 Next sentence.";
    let data = precompute_text_highlights(input.to_string());

    let star = data
        .words
        .iter()
        .find(|w| w.text == "star")
        .expect("word 'star' present");
    // "A " = 2, "🌟" = 2, " " = 1 => "star" starts at UTF-16 offset 5.
    assert_eq!(star.start, 5);
    assert_eq!(star.end, 9);
    assert_eq!(slice_utf16(&data.normalized_text, star.start, star.end), "star");

    let next = data
        .words
        .iter()
        .find(|w| w.text == "Next")
        .expect("word 'Next' present");
    assert_eq!(slice_utf16(&data.normalized_text, next.start, next.end), "Next");

    assert_eq!(data.sentences.len(), 2);
    assert_eq!(
        slice_utf16(
            &data.normalized_text,
            data.sentences[0].start,
            data.sentences[0].end
        ),
        "A 🌟 star shines."
    );
    assert_eq!(
        slice_utf16(
            &data.normalized_text,
            data.sentences[1].start,
            data.sentences[1].end
        ),
        "🌟 Next sentence."
    );
}

#[test]
fn find_sentence_for_offset_returns_next_span_on_gap() {
    let spans = vec![
        SentenceSpan { start: 0, end: 12 },
        SentenceSpan { start: 14, end: 28 },
    ];
    let hit = find_sentence_for_offset(&spans, 12).expect("gap resolves forward");
    assert_eq!(hit.start, 14);
    assert_eq!(hit.end, 28);
}
