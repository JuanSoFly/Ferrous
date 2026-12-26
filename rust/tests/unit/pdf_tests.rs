use std::sync::atomic::Ordering;
use std::sync::Arc;

use crate::api::pdf::{
    checked_page_index, compute_region_render_params, document_epoch_counter, evict_pdf_document,
    get_document_epochs, get_document_render_epoch, init_pdfium, set_document_render_epoch,
    with_pdfium, MAX_DOCUMENT_EPOCH_ENTRIES, MAX_ZOOM_TILE_DIMENSION, MAX_ZOOM_TILE_PIXELS, PDFIUM,
};

#[test]
fn with_pdfium_returns_result_without_panicking_and_does_not_latch_failure() {
    // Whether or not libpdfium is installed on the host test machine,
    // `with_pdfium` must never abort via `.expect(...)`.
    let first = with_pdfium(|_| Ok(()));
    if first.is_err() {
        // A failed bind must not latch `PDFIUM` so a later `init_pdfium` can succeed.
        assert!(PDFIUM.get().is_none());
        let second = init_pdfium("/nonexistent/pdfium/dir".to_string());
        assert!(second.is_err());
        assert!(PDFIUM.get().is_none());
    }
}

#[test]
fn checked_page_index_rejects_overflow_without_truncating() {
    assert_eq!(checked_page_index(0).expect("page 0"), 0);
    assert_eq!(checked_page_index(u32::from(u16::MAX)).expect("max u16"), u16::MAX);
    assert!(checked_page_index(u32::from(u16::MAX) + 1).is_err());
    assert!(checked_page_index(u32::MAX).is_err());
}

#[test]
fn document_epochs_preserve_active_entries_and_evict_oldest_idle_beyond_cap() {
    let prefix = format!("__test_pdf_epoch_{}_", std::process::id());
    let active = format!("{prefix}active.pdf");
    let evicted = format!("{prefix}evicted.pdf");

    // Hold an Arc clone as a pooled DocumentEntry does (`strong_count > 1`).
    let active_ref = document_epoch_counter(&active);
    set_document_render_epoch(active.clone(), 9);
    set_document_render_epoch(evicted.clone(), 5);

    // Evicting bumps epoch in place rather than deleting it, so queued renders
    // still see a superseded epoch instead of recreating a 0 counter.
    let _ = evict_pdf_document(evicted.clone());
    assert_eq!(get_document_render_epoch(evicted.clone()), 6);

    // Register more than MAX_DOCUMENT_EPOCH_ENTRIES idle paths.
    for i in 0..(MAX_DOCUMENT_EPOCH_ENTRIES + 20) {
        set_document_render_epoch(format!("{prefix}idle_{i}.pdf"), 1);
    }

    // Active entry (held by strong ref) must NEVER be wiped.
    assert_eq!(get_document_render_epoch(active.clone()), 9);
    assert_eq!(active_ref.load(Ordering::Acquire), 9);

    // Idle count must stay bounded.
    let epochs = get_document_epochs()
        .lock()
        .expect("DOCUMENT_RENDER_EPOCHS mutex poisoned");
    let idle_count = epochs
        .iter()
        .filter(|(_, c)| Arc::strong_count(c) == 1)
        .count();
    assert!(
        idle_count <= MAX_DOCUMENT_EPOCH_ENTRIES,
        "idle epoch entries ({idle_count}) exceeded cap ({MAX_DOCUMENT_EPOCH_ENTRIES})"
    );
}

#[test]
fn compute_region_render_params_clamps_dimensions_and_maps_normalized_crop() {
    // Standard 2x zoom into bottom-right quadrant of an A4 page (595x842 pt)
    let params = compute_region_render_params(
        595.0,
        842.0,
        1080,
        1528,
        0.5,
        0.5,
        1.0,
        1.0,
    )
    .expect("valid bottom-right quadrant");

    assert_eq!(params.tile_width, 1080);
    assert_eq!(params.tile_height, 1528);
    assert!((params.translate_x - (-297.5)).abs() < 1e-3);
    assert!((params.translate_y - (-421.0)).abs() < 1e-3);

    // Verify endpoints map exactly into [0, tile_w] x [0, tile_h]
    let x_left = (0.5 * 595.0 + params.translate_x) * params.scale_x;
    let x_right = (1.0 * 595.0 + params.translate_x) * params.scale_x;
    let y_top = (0.5 * 842.0 + params.translate_y) * params.scale_y;
    let y_bottom = (1.0 * 842.0 + params.translate_y) * params.scale_y;
    assert!(x_left.abs() < 1e-3);
    assert!((x_right - 1080.0).abs() < 1e-2);
    assert!(y_top.abs() < 1e-3);
    assert!((y_bottom - 1528.0).abs() < 1e-2);

    // Oversized viewport is clamped to <= MAX_ZOOM_TILE_DIMENSION and <= MAX_ZOOM_TILE_PIXELS
    let clamped = compute_region_render_params(
        600.0,
        600.0,
        5000,
        5000,
        0.2,
        0.2,
        0.8,
        0.8,
    )
    .expect("clamped oversized viewport");
    assert!(clamped.tile_width as u32 <= MAX_ZOOM_TILE_DIMENSION);
    assert!(clamped.tile_height as u32 <= MAX_ZOOM_TILE_DIMENSION);
    assert!(
        (clamped.tile_width as u64) * (clamped.tile_height as u64) <= MAX_ZOOM_TILE_PIXELS + 4096
    );

    // Rejects inverted, degenerate, or non-finite bounds
    assert!(compute_region_render_params(595.0, 842.0, 1000, 1000, 0.7, 0.2, 0.3, 0.8).is_err());
    assert!(compute_region_render_params(595.0, 842.0, 1000, 1000, f32::NAN, 0.0, 1.0, 1.0).is_err());
    assert!(compute_region_render_params(0.0, 842.0, 1000, 1000, 0.0, 0.0, 1.0, 1.0).is_err());
}
