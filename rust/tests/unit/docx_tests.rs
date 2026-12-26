use std::collections::HashMap;
use serde_json::json;
use crate::api::docx::serialize_table_json_to_html;

#[test]
fn docx_table_resolves_vmerge_colspan_colgroup_and_clean_html() {
    let table = json!({
        "type": "table",
        "data": {
            "grid": [2000, 3000, 5000],
            "property": {
                "borders": {
                    "top": { "borderType": "single", "size": 4 }
                }
            },
            "rows": [
                {
                    "data": {
                        "property": { "tableHeader": true },
                        "cells": [
                            { "data": { "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "Group" } }] } }] } }] } },
                            { "data": { "property": { "gridSpan": { "val": 2 } }, "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "Details" } }] } }] } }] } }
                        ]
                    }
                },
                {
                    "data": {
                        "cells": [
                            { "data": { "property": { "verticalMerge": { "val": "restart" } }, "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "A" } }] } }] } }] } },
                            { "data": { "children": [{ "type": "paragraph", "data": { "children": [] } }] } },
                            { "data": { "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "Row1" } }] } }] } }] } }
                        ]
                    }
                },
                {
                    "data": {
                        "cells": [
                            { "data": { "property": { "verticalMerge": { "val": "continue" } }, "children": [] } },
                            { "data": { "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "Sub2" } }] } }] } }] } },
                            { "data": { "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "Row2" } }] } }] } }] } }
                        ]
                    }
                }
            ]
        }
    });

    let html = serialize_table_json_to_html(&table, "", &HashMap::new(), None);
    assert!(!html.contains("table-container"));
    assert!(!html.contains("rgba("));
    assert!(!html.contains("height: 12px"));
    assert!(html.contains("<colgroup>"));
    assert!(html.contains("width=\"20.00%\""));
    assert!(html.contains("width=\"30.00%\""));
    assert!(html.contains("width=\"50.00%\""));
    assert!(html.contains("<thead>"));
    assert!(html.contains("colspan=\"2\""));
    assert!(html.contains("rowspan=\"2\""));
    assert!(html.contains("<tbody>"));
}

#[test]
fn docx_borderless_table_sets_attribute_and_skips_forced_header() {
    let table = json!({
        "type": "table",
        "data": {
            "property": {
                "borders": {
                    "top": { "borderType": "none", "size": 0 },
                    "left": { "borderType": "none", "size": 0 },
                    "bottom": { "borderType": "none", "size": 0 },
                    "right": { "borderType": "none", "size": 0 },
                    "insideH": { "borderType": "none", "size": 0 },
                    "insideV": { "borderType": "none", "size": 0 }
                }
            },
            "rows": [
                { "data": { "cells": [
                    { "data": { "children": [{ "type": "paragraph", "data": { "children": [] } }] } },
                    { "data": { "children": [{ "type": "paragraph", "data": { "children": [] } }] } }
                ]}},
                { "data": { "cells": [
                    { "data": { "children": [{ "type": "paragraph", "data": { "children": [] } }] } },
                    { "data": { "children": [{ "type": "paragraph", "data": { "children": [] } }] } }
                ]}}
            ]
        }
    });

    let html = serialize_table_json_to_html(&table, "", &HashMap::new(), None);
    assert!(html.contains("data-ferrous-borderless=\"true\""));
    assert!(!html.contains("<thead>"));
    assert!(!html.contains("<th"));
}

#[test]
fn docx_nested_table_serializes_cleanly_inside_cell() {
    let table = json!({
        "type": "table",
        "data": {
            "rows": [
                { "data": { "cells": [
                    { "data": { "children": [
                        { "type": "table", "data": { "rows": [
                            { "data": { "cells": [
                                { "data": { "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "Inner" } }] } }] } }] } }
                            ]}}
                        ]}}
                    ]}}
                ]}}
            ]
        }
    });

    let html = serialize_table_json_to_html(&table, "", &HashMap::new(), None);
    assert_eq!(html.matches("<table>").count(), 2);
    assert_eq!(html.matches("</table>").count(), 2);
    assert!(html.contains("Inner"));
}

#[test]
fn real_docx_rs_table_handles_gridspan_vmerge_valign_and_disabled_bold() {
    use docx_rs::{
        Paragraph, Run, Table, TableCell, TableRow, VAlignType, VMergeType,
    };

    let disabled_bold_run = Run::new()
        .add_text("PlainText")
        .disable_bold();

    let table = Table::new(vec![
        TableRow::new(vec![
            TableCell::new()
                .grid_span(2)
                .vertical_merge(VMergeType::Restart)
                .vertical_align(VAlignType::Center)
                .add_paragraph(Paragraph::new().add_run(disabled_bold_run)),
            TableCell::new().add_paragraph(Paragraph::new().add_run(Run::new().add_text("Side"))),
        ]),
        TableRow::new(vec![
            TableCell::new().vertical_merge(VMergeType::Continue),
            TableCell::new().vertical_merge(VMergeType::Continue),
            TableCell::new().add_paragraph(Paragraph::new().add_run(Run::new().add_text("Row2"))),
        ]),
    ]);

    let val = serde_json::to_value(&table).expect("serialize docx_rs::Table");
    let html = serialize_table_json_to_html(&val, "", &HashMap::new(), None);
    assert!(html.contains("colspan=\"2\""));
    assert!(html.contains("rowspan=\"2\""), "expected rowspan=2 in: {html}");
    assert!(!html.contains("rowspan=\"3\""), "multi-col continue must only increment once");
    assert!(html.contains("valign=\"middle\""));
    assert!(!html.contains("<b>PlainText</b>"), "disabled bold must not render <b>");
}

#[test]
fn vmerge_stops_at_thead_tbody_boundary_and_counts_multicol_continue_once() {
    let table = json!({
        "type": "table",
        "data": {
            "rows": [
                {
                    "data": {
                        "property": { "tableHeader": true },
                        "cells": [
                            { "data": { "property": { "verticalMerge": { "val": "restart" } }, "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "Hdr" } }] } }] } }] } },
                            { "data": { "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "Col2" } }] } }] } }] } }
                        ]
                    }
                },
                {
                    "data": {
                        "cells": [
                            { "data": { "property": { "verticalMerge": { "val": "continue" } }, "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "Body1" } }] } }] } }] } },
                            { "data": { "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "B" } }] } }] } }] } }
                        ]
                    }
                },
                {
                    "data": {
                        "cells": [
                            { "data": { "property": { "gridSpan": { "val": 2 }, "verticalMerge": { "val": "restart" } }, "children": [{ "type": "paragraph", "data": { "children": [{ "type": "run", "data": { "children": [{ "type": "text", "data": { "text": "SpanOrigin" } }] } }] } }] } }
                        ]
                    }
                },
                {
                    "data": {
                        "cells": [
                            { "data": { "property": { "verticalMerge": { "val": "continue" } }, "children": [] } },
                            { "data": { "property": { "verticalMerge": { "val": "continue" } }, "children": [] } }
                        ]
                    }
                }
            ]
        }
    });

    let html = serialize_table_json_to_html(&table, "", &HashMap::new(), None);
    // Header merge must NOT extend into tbody
    assert!(html.contains("<thead><tr><th><p>Hdr</p></th>"));
    assert!(html.contains("Body1"));
    // 2-col restart followed by two 1-col continue cells must produce rowspan="2" (not 3)
    assert!(html.contains("colspan=\"2\" rowspan=\"2\""), "got: {html}");
}

#[test]
fn docx_image_target_blocks_traversal_and_encodes_file_uris() {
    use crate::api::docx::resolve_docx_image_html;

    // Path traversal (raw, backslash, percent-encoded, double-encoded), URL schemes,
    // non-media targets, drive colons, malformed escapes, and NUL bytes must be rejected.
    assert!(resolve_docx_image_html("/tmp/docx", "../secret.png").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "media/../../etc/passwd").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", r"media\..\..\secret.png").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "media/%2e%2e/%2e%2e/files/secret.png").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "media/%2E%2E/secret.png").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "media/%252e%252e/secret.png").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "media/..%2f..%2fsecret.png").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "media/..%5c..%5csecret.png").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "media/a%00b.png").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "media/C%3A/secret.png").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "media/broken%2").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "https://evil.example/a.png").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "file:///etc/passwd").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "document.xml").is_none());
    assert!(resolve_docx_image_html("/tmp/docx", "media/img\0.png").is_none());

    // Valid POSIX media targets resolve under file:///.../word/media/...
    let valid = resolve_docx_image_html("/tmp/docx_media/book1", "media/image1.png")
        .expect("valid media target");
    assert!(valid.contains("src=\"file:///tmp/docx_media/book1/word/media/image1.png\""));

    let rooted = resolve_docx_image_html("/tmp/docx_media/book1", "/word/media/sub/fig.webp")
        .expect("valid rooted target");
    assert!(rooted.contains("src=\"file:///tmp/docx_media/book1/word/media/sub/fig.webp\""));

    // Windows drive paths must emit three slashes (file:///C:/...) to avoid UNC lookups.
    let win = resolve_docx_image_html(r"C:\Users\me\docx_media\book1", "media/fig #1?v=2.png")
        .expect("valid windows target");
    assert!(
        win.contains("src=\"file:///C:/Users/me/docx_media/book1/word/media/fig%20%231%3Fv%3D2.png\""),
        "got: {win}"
    );

    // Percent-encoded spaces in OOXML targets decode cleanly and re-encode as valid file:/// URI.
    let encoded_space = resolve_docx_image_html("/tmp/docx_media/book1", "media/my%20image%20%231.png")
        .expect("percent-encoded OOXML target");
    assert!(
        encoded_space.contains("src=\"file:///tmp/docx_media/book1/word/media/my%20image%20%231.png\""),
        "got: {encoded_space}"
    );

    // Quotes and HTML metacharacters in target or media_dir must be percent-encoded
    // so attribute breakout is impossible.
    let injected = resolve_docx_image_html(
        "/tmp/Tom & Jerry's/docx",
        "media/pic\" onerror=\"alert(1).png",
    )
    .expect("escaped target");
    assert!(!injected.contains("onerror=\"alert"), "got: {injected}");
    assert!(injected.contains("%22"), "got: {injected}");
    assert!(injected.contains("%26"), "got: {injected}");
    assert!(injected.contains("%27"), "got: {injected}");
}

#[test]
fn read_docx_to_html_only_allows_extracted_media_entries() {
    use crate::api::docx::read_docx_to_html;
    use std::io::Write;

    let tmp_root = std::env::temp_dir().join(format!(
        "ferrous_docx_allowlist_test_{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&tmp_root);
    std::fs::create_dir_all(&tmp_root).expect("create test dir");
    let docx_path = tmp_root.join("sample.docx");
    let media_dir = tmp_root.join("media_out");

    // '?' is invalid in NTFS filenames on Windows, so exercise '#' everywhere and '?' on POSIX.
    let (media_file_name, media_rel_target, expected_encoded_name) = if cfg!(windows) {
        ("fig #1.png", "media/fig%20%231.png", "fig%20%231.png")
    } else {
        (
            "fig #1?v=2.png",
            "media/fig%20%231%3Fv%3D2.png",
            "fig%20%231%3Fv%3D2.png",
        )
    };

    // Minimal valid OOXML package with one real media file plus relationships
    // attempting traversal (%2e%2e) and referencing an unextracted file.
    {
        let file = std::fs::File::create(&docx_path).expect("create docx");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default();

        zip.start_file("[Content_Types].xml", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Default Extension="png" ContentType="image/png"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
</Types>"#).unwrap();

        zip.start_file("_rels/.rels", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>"#).unwrap();

        zip.start_file("word/_rels/document.xml.rels", opts).unwrap();
        let rels_xml = format!(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="{media_rel_target}"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/%2e%2e/%2e%2e/secret.png"/>
  <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/unextracted.png"/>
</Relationships>"#
        );
        zip.write_all(rels_xml.as_bytes()).unwrap();

        zip.start_file("word/document.xml", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
            xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
            xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
            xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
            xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
  <w:body>
    <w:p>
      <w:r>
        <w:drawing>
          <wp:inline>
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">
              <pic:pic><pic:blipFill><a:blip r:embed="rId1"/></pic:blipFill></pic:pic>
            </a:graphicData></a:graphic>
          </wp:inline>
        </w:drawing>
      </w:r>
      <w:r>
        <w:drawing>
          <wp:inline>
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">
              <pic:pic><pic:blipFill><a:blip r:embed="rId2"/></pic:blipFill></pic:pic>
            </a:graphicData></a:graphic>
          </wp:inline>
        </w:drawing>
      </w:r>
      <w:r>
        <w:drawing>
          <wp:inline>
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">
              <pic:pic><pic:blipFill><a:blip r:embed="rId3"/></pic:blipFill></pic:pic>
            </a:graphicData></a:graphic>
          </wp:inline>
        </w:drawing>
      </w:r>
    </w:p>
  </w:body>
</w:document>"#).unwrap();

        zip.start_file(format!("word/media/{media_file_name}"), opts)
            .unwrap();
        zip.write_all(b"\x89PNG\r\n\x1a\nfake").unwrap();
        zip.finish().unwrap();
    }

    let html = read_docx_to_html(
        docx_path.to_string_lossy().into_owned(),
        Some(media_dir.to_string_lossy().into_owned()),
    )
    .expect("read docx");

    assert!(
        html.contains(expected_encoded_name),
        "expected extracted image with encoded special chars in: {html}"
    );
    assert!(!html.contains("secret.png"), "traversal target must be blocked: {html}");
    assert!(
        !html.contains("unextracted.png"),
        "unextracted target must be blocked: {html}"
    );
    assert!(media_dir.join("word/media").join(media_file_name).exists());

    let _ = std::fs::remove_dir_all(&tmp_root);
}

#[test]
fn read_docx_to_html_rejects_empty_bom_entries_and_zip_bombs_before_docx_rs() {
    use crate::api::docx::read_docx_to_html;
    use std::io::Write;

    let tmp_root = std::env::temp_dir().join(format!(
        "ferrous_docx_prescan_test_{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&tmp_root);
    std::fs::create_dir_all(&tmp_root).expect("create test dir");

    // Case 1: 0-byte entry and 2-byte truncated UTF-8 BOM [0xEF, 0xBB] would panic
    // inside docx-rs `read_zip` (`data[0..3]`) without our pre-scan.
    for (case_name, payload) in [("empty.docx", &[][..]), ("truncated_bom.docx", &[0xEF, 0xBB][..])] {
        let docx_path = tmp_root.join(case_name);
        {
            let file = std::fs::File::create(&docx_path).expect("create docx");
            let mut zip = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            zip.start_file("[Content_Types].xml", opts).unwrap();
            zip.write_all(payload).unwrap();
            zip.finish().unwrap();
        }
        let err = read_docx_to_html(docx_path.to_string_lossy().into_owned(), None)
            .expect_err("empty or truncated BOM entry must return Err instead of panicking");
        assert!(
            err.to_string().contains("empty or truncated"),
            "case {case_name} unexpected error: {err}"
        );
    }

    // Case 2: Highly compressed ZIP bomb in word/media/ exceeding 32 MiB per-entry cap
    // (compresses to ~35 KiB on disk) must be rejected before docx_rs::read_docx runs.
    let bomb_path = tmp_root.join("bomb.docx");
    {
        let file = std::fs::File::create(&bomb_path).expect("create bomb docx");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Deflated);
        zip.start_file("word/media/bomb.png", opts).unwrap();
        let zeros = vec![0u8; 1024 * 1024];
        for _ in 0..33 {
            zip.write_all(&zeros).unwrap();
        }
        zip.finish().unwrap();
    }
    assert!(
        std::fs::metadata(&bomb_path).unwrap().len() < 1024 * 1024,
        "compressed bomb fixture should be tiny on disk"
    );
    let bomb_err = read_docx_to_html(bomb_path.to_string_lossy().into_owned(), None)
        .expect_err("33 MiB compressed media bomb must be rejected before docx-rs");
    assert!(
        bomb_err.to_string().contains("exceeds maximum allowed"),
        "unexpected bomb error: {bomb_err}"
    );

    let _ = std::fs::remove_dir_all(&tmp_root);
}

#[test]
fn read_docx_to_html_rejects_relationship_amplification_oom_before_docx_rs() {
    use crate::api::docx::read_docx_to_html;
    use std::io::Write;

    let tmp_root = std::env::temp_dir().join(format!(
        "ferrous_docx_rel_amp_test_{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&tmp_root);
    std::fs::create_dir_all(&tmp_root).expect("create test dir");

    let content_types = br#"<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Default Extension="png" ContentType="image/png"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
</Types>"#;

    let root_rels = br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
</Relationships>"#;

    let minimal_doc = br#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body><w:p><w:r><w:t>Hello</w:t></w:r></w:p></w:body>
</w:document>"#;

    // Case 1: Single 2 MiB media file referenced by 90 distinct image rIds in document.xml.rels
    // -> 2 MiB archive size (< 160 MiB), but 180 MiB relationship-expanded reads (> 160 MiB).
    let img_amp_path = tmp_root.join("image_amplification.docx");
    {
        let file = std::fs::File::create(&img_amp_path).expect("create docx");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Deflated);

        zip.start_file("[Content_Types].xml", opts).unwrap();
        zip.write_all(content_types).unwrap();
        zip.start_file("_rels/.rels", opts).unwrap();
        zip.write_all(root_rels).unwrap();
        zip.start_file("word/document.xml", opts).unwrap();
        zip.write_all(minimal_doc).unwrap();

        let mut rels_xml = String::from(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"#,
        );
        for i in 1..=90 {
            rels_xml.push_str(&format!(
                r#"<Relationship Id="rId{i}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/shared.png"/>"#
            ));
        }
        rels_xml.push_str("</Relationships>");
        zip.start_file("word/_rels/document.xml.rels", opts).unwrap();
        zip.write_all(rels_xml.as_bytes()).unwrap();

        zip.start_file("word/media/shared.png", opts).unwrap();
        let two_mib = vec![0x42u8; 2 * 1024 * 1024];
        zip.write_all(&two_mib).unwrap();
        zip.finish().unwrap();
    }

    let img_amp_err = read_docx_to_html(img_amp_path.to_string_lossy().into_owned(), None)
        .expect_err("image relationship amplification must be rejected before docx-rs");
    assert!(
        img_amp_err
            .to_string()
            .contains("relationship expansion exceeds maximum allowed"),
        "unexpected image amplification error: {img_amp_err}"
    );

    // Case 2: Header relationship amplification (30 distinct image rIds in header1.xml.rels
    // pointing to a 2 MiB image -> 30 * 2 MiB * 3 header slots = 180 MiB > 160 MiB).
    let hdr_amp_path = tmp_root.join("header_amplification.docx");
    {
        let file = std::fs::File::create(&hdr_amp_path).expect("create hdr docx");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Deflated);

        zip.start_file("[Content_Types].xml", opts).unwrap();
        zip.write_all(content_types).unwrap();
        zip.start_file("_rels/.rels", opts).unwrap();
        zip.write_all(root_rels).unwrap();
        zip.start_file("word/document.xml", opts).unwrap();
        zip.write_all(minimal_doc).unwrap();
        zip.start_file("word/header1.xml", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0" encoding="UTF-8"?><w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"/>"#).unwrap();

        zip.start_file("word/_rels/document.xml.rels", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>
</Relationships>"#).unwrap();

        let mut hdr_rels_xml = String::from(
            r#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">"#,
        );
        for i in 1..=30 {
            hdr_rels_xml.push_str(&format!(
                r#"<Relationship Id="rId{i}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/hdr.png"/>"#
            ));
        }
        hdr_rels_xml.push_str("</Relationships>");
        zip.start_file("word/_rels/header1.xml.rels", opts).unwrap();
        zip.write_all(hdr_rels_xml.as_bytes()).unwrap();

        zip.start_file("word/media/hdr.png", opts).unwrap();
        let two_mib = vec![0x42u8; 2 * 1024 * 1024];
        zip.write_all(&two_mib).unwrap();
        zip.finish().unwrap();
    }

    let hdr_amp_err = read_docx_to_html(hdr_amp_path.to_string_lossy().into_owned(), None)
        .expect_err("header relationship amplification must be rejected before docx-rs");
    assert!(
        hdr_amp_err
            .to_string()
            .contains("relationship expansion exceeds maximum allowed"),
        "unexpected header amplification error: {hdr_amp_err}"
    );

    let _ = std::fs::remove_dir_all(&tmp_root);
}

#[test]
fn read_docx_to_html_scopes_empty_entry_check_to_docx_rs_targets() {
    use crate::api::docx::read_docx_to_html;
    use std::io::Write;

    let tmp_root = std::env::temp_dir().join(format!(
        "ferrous_docx_empty_scope_test_{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&tmp_root);
    std::fs::create_dir_all(&tmp_root).expect("create test dir");

    let content_types = br#"<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Default Extension="png" ContentType="image/png"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
</Types>"#;

    let root_rels_with_core = br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
</Relationships>"#;

    let minimal_doc = br#"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body><w:p><w:r><w:t>Safe body text</w:t></w:r></w:p></w:body>
</w:document>"#;

    // Case 1: Legitimate DOCX with harmless 0-byte unreferenced placeholder + 0-byte core.xml
    // (neither is read by docx-rs) must succeed.
    let compat_path = tmp_root.join("harmless_empty.docx");
    {
        let file = std::fs::File::create(&compat_path).expect("create compat docx");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default();

        zip.start_file("[Content_Types].xml", opts).unwrap();
        zip.write_all(content_types).unwrap();
        zip.start_file("_rels/.rels", opts).unwrap();
        zip.write_all(root_rels_with_core).unwrap();
        zip.start_file("word/document.xml", opts).unwrap();
        zip.write_all(minimal_doc).unwrap();
        zip.start_file("word/_rels/document.xml.rels", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"/>"#).unwrap();
        zip.start_file("docProps/core.xml", opts).unwrap();
        zip.write_all(&[]).unwrap();
        zip.start_file("docProps/placeholder.bin", opts).unwrap();
        zip.write_all(&[]).unwrap();
        zip.finish().unwrap();
    }

    let html = read_docx_to_html(compat_path.to_string_lossy().into_owned(), None)
        .expect("harmless 0-byte unreferenced entries must not break valid DOCX parsing");
    assert!(html.contains("Safe body text"), "got: {html}");

    // Case 2: 0-byte media entry referenced by document.xml.rels WOULD panic docx-rs `read_zip`
    // and must still be rejected cleanly.
    let ref_empty_path = tmp_root.join("referenced_empty.docx");
    {
        let file = std::fs::File::create(&ref_empty_path).expect("create ref empty docx");
        let mut zip = zip::ZipWriter::new(file);
        let opts = zip::write::SimpleFileOptions::default();

        zip.start_file("[Content_Types].xml", opts).unwrap();
        zip.write_all(content_types).unwrap();
        zip.start_file("_rels/.rels", opts).unwrap();
        zip.write_all(root_rels_with_core).unwrap();
        zip.start_file("word/document.xml", opts).unwrap();
        zip.write_all(minimal_doc).unwrap();
        zip.start_file("word/_rels/document.xml.rels", opts).unwrap();
        zip.write_all(br#"<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/empty.png"/>
</Relationships>"#).unwrap();
        zip.start_file("word/media/empty.png", opts).unwrap();
        zip.write_all(&[]).unwrap();
        zip.finish().unwrap();
    }

    let ref_empty_err = read_docx_to_html(ref_empty_path.to_string_lossy().into_owned(), None)
        .expect_err("referenced 0-byte media target must be rejected before docx-rs");
    assert!(
        ref_empty_err.to_string().contains("empty or truncated"),
        "unexpected referenced empty error: {ref_empty_err}"
    );

    let _ = std::fs::remove_dir_all(&tmp_root);
}
