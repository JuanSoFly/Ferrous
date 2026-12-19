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
