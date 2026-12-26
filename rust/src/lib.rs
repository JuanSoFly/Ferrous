pub mod api;

#[allow(clippy::all, unused)]
mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge */

#[cfg(test)]
#[path = "../tests/unit/tts_text_tests.rs"]
mod tts_text_tests;

#[cfg(test)]
#[path = "../tests/unit/docx_tests.rs"]
mod docx_tests;

#[cfg(test)]
#[path = "../tests/unit/txt_tests.rs"]
mod txt_tests;

#[cfg(test)]
#[path = "../tests/unit/backup_tests.rs"]
mod backup_tests;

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
