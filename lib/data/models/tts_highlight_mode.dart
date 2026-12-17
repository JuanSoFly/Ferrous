/// Granularity of TTS read-aloud highlighting across all text readers.
enum TtsHighlightMode {
  /// Highlight each spoken word in sync with TTS progress (default).
  word,

  /// Highlight the entire sentence currently being spoken.
  sentence,
}
