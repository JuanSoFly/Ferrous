pub mod api;
pub(crate) mod archive_utils;

#[allow(clippy::all, unused)]
mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge */

#[cfg(test)]
#[path = "../tests/unit/archive_utils_tests.rs"]
mod archive_utils_tests;

#[cfg(test)]
#[path = "../tests/unit/backup_tests.rs"]
mod backup_tests;

#[cfg(test)]
#[path = "../tests/unit/cbz_tests.rs"]
mod cbz_tests;

#[cfg(test)]
#[path = "../tests/unit/covers_tests.rs"]
mod covers_tests;

#[cfg(test)]
#[path = "../tests/unit/docx_tests.rs"]
mod docx_tests;

#[cfg(test)]
#[path = "../tests/unit/mobi_tests.rs"]
mod mobi_tests;

#[cfg(test)]
#[path = "../tests/unit/pdf_tests.rs"]
mod pdf_tests;

#[cfg(test)]
#[path = "../tests/unit/tts_text_tests.rs"]
mod tts_text_tests;

#[cfg(test)]
#[path = "../tests/unit/txt_tests.rs"]
mod txt_tests;

#[macro_export]
macro_rules! timed {
    ($name:expr, $body:expr) => {{
        let start = std::time::Instant::now();
        let result = $body;
        let elapsed = start.elapsed().as_millis();
        if elapsed > 10 { // Log if > 10ms for profiling
            // Using eprintln to show in console during debug
            eprintln!("⏱️  Rust: {} took {}ms", $name, elapsed);
        }
        result
    }};
}
