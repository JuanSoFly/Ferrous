use anyhow::Result;
use image::{GenericImageView, Pixel};
use pdfium_render::prelude::*;

use crate::api::pdf::{load_pdf_document, with_pdfium};

#[derive(Debug, Clone, Copy)]
pub struct CropMargins {
    pub top: f32,
    pub bottom: f32,
    pub left: f32,
    pub right: f32,
}

pub fn detect_pdf_whitespace(path: String, page_index: u32) -> Result<CropMargins> {
    with_pdfium(|pdfium| {
        let doc = load_pdf_document(pdfium, &path)?;

        let page_idx = u16::try_from(page_index)
            .map_err(|_| anyhow::anyhow!("Page index out of range: {}", page_index))?;
        let page = doc
            .pages()
            .get(page_idx)
            .map_err(|e| anyhow::anyhow!("Failed to get page: {:?}", e))?;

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
                &PdfRenderConfig::new()
                    .set_target_width(500)
                    .set_maximum_height(4000),
            )
            .map_err(|e| anyhow::anyhow!("Failed to render page: {:?}", e))?;

        let img = bitmap.as_image();
        let (w, h) = img.dimensions();
        if w == 0 || h == 0 {
            return Err(anyhow::anyhow!(
                "Rendered PDF page has zero dimensions: {}x{}",
                w,
                h
            ));
        }

        let mut top = 0;
        let mut bottom = h - 1;
        let mut left = 0;
        let mut right = w - 1;
        
        let threshold: u8 = 5;
        let white_cutoff = 255u8.saturating_sub(threshold);
        let is_white = |p: image::Rgba<u8>| {
            let ch = p.channels();
            ch[0] > white_cutoff && ch[1] > white_cutoff && ch[2] > white_cutoff
        };

        'top_loop: for y in 0..h {
            for x in 0..w {
                if !is_white(img.get_pixel(x, y)) {
                    top = y;
                    break 'top_loop;
                }
            }
        }

        'bottom_loop: for y in (0..h).rev() {
            for x in 0..w {
                if !is_white(img.get_pixel(x, y)) {
                    bottom = y;
                    break 'bottom_loop;
                }
            }
        }

        'left_loop: for x in 0..w {
            for y in top..=bottom {
                if !is_white(img.get_pixel(x, y)) {
                    left = x;
                    break 'left_loop;
                }
            }
        }

        'right_loop: for x in (0..w).rev() {
            for y in top..=bottom {
                if !is_white(img.get_pixel(x, y)) {
                    right = x;
                    break 'right_loop;
                }
            }
        }

        let padding = 5;
        top = top.saturating_sub(padding);
        bottom = (bottom + padding).min(h - 1);
        left = left.saturating_sub(padding);
        right = (right + padding).min(w - 1);

        Ok(CropMargins {
            top: top as f32 / h as f32,
            bottom: 1.0 - (bottom as f32 / h as f32),
            left: left as f32 / w as f32,
            right: 1.0 - (right as f32 / w as f32),
        })
    })
}
