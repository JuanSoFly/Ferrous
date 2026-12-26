use crate::api::txt::parse_txt_to_chapters;

#[test]
fn parses_gfm_pipe_table_with_alignments() {
    let input = "| Name | Score | Rank |\n|:-----|:-----:|-----:|\n| Ada  |  99   |    1 |\n| Bob  |  85   |    2 |\n";
    let chapters = parse_txt_to_chapters(input);
    let html = &chapters[0].html_content;
    assert!(html.contains("<table><thead><tr>"));
    assert!(html.contains("<th align=\"left\">Name</th>"));
    assert!(html.contains("<th align=\"center\">Score</th>"));
    assert!(html.contains("<th align=\"right\">Rank</th>"));
    assert!(html.contains("<td align=\"right\">1</td>"));
    assert!(html.contains("</tbody></table>"));
}

#[test]
fn parses_ascii_and_unicode_grid_tables() {
    let ascii = "+------+-------+\n| Key  | Value |\n+======+=======+\n| Host | Local |\n| Port | 8080  |\n+------+-------+\n";
    let ascii_html = &parse_txt_to_chapters(ascii)[0].html_content;
    assert!(ascii_html.contains("<table><thead><tr><th>Key</th><th>Value</th></tr></thead>"));
    assert!(ascii_html.contains("<td>8080</td>"));

    let unicode = "┌──────┬───────┐\n│ Item │ Count │\n├──────┼───────┤\n│ Book │ 12    │\n└──────┴───────┘\n";
    let unicode_html = &parse_txt_to_chapters(unicode)[0].html_content;
    assert!(unicode_html.contains("<table><thead><tr><th>Item</th><th>Count</th></tr></thead>"));
    assert!(unicode_html.contains("<td>12</td>"));
}

#[test]
fn irregular_grid_falls_back_to_pre() {
    let irregular = "+----+----+\n| A  | B  |\n| Merged  |\n+----+----+\n";
    let html = &parse_txt_to_chapters(irregular)[0].html_content;
    assert!(html.contains("<pre class=\"ferrous-ascii-table\">"));
}

#[test]
fn parses_strict_tsv_and_promotes_header_for_numeric_body() {
    let tsv = "Item\tQty\tPrice\nApple\t3\t1.50\nPear\t5\t2.00\n";
    let html = &parse_txt_to_chapters(tsv)[0].html_content;
    assert!(html.contains("<table><thead><tr><th>Item</th><th>Qty</th><th>Price</th></tr></thead>"));
    assert!(html.contains("<td>1.50</td>"));
}

#[test]
fn preserves_non_mermaid_fenced_code_blocks() {
    let md = "```\n+--+--+\n| a| b|\n+--+--+\n```\n";
    let html = &parse_txt_to_chapters(md)[0].html_content;
    assert!(html.contains("<pre><code>"));
    assert!(!html.contains("<table>"));
}

#[test]
fn negative_prose_and_hr_never_become_tables() {
    let prose = "He shouted — wait! | No, run!\n---\nOnly two\tcols\nSecond\tline\nA normal sentence with nothing special.\n";
    let html = &parse_txt_to_chapters(prose)[0].html_content;
    assert!(!html.contains("<table>"));
    assert!(html.contains("<hr />"));
}

#[test]
fn keeps_tables_atomic_across_virtual_slicing() {
    let filler = "Lorem ipsum dolor sit amet, consectetur adipiscing elit.\n".repeat(1200);
    let table = "| A | B |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n| 5 | 6 |\n";
    let full = format!("{}{}", filler, table);
    let chapters = parse_txt_to_chapters(&full);
    assert!(chapters.len() >= 2);
    let tables_found: usize = chapters
        .iter()
        .filter(|c| c.html_content.contains("<table>") && c.html_content.contains("</table>"))
        .count();
    assert_eq!(tables_found, 1);
}

#[test]
fn tab_indented_prose_does_not_become_tsv_table() {
    let novel = "\tThe rain fell softly over the harbor.\n\tShe pulled her coat tighter.\n\tA distant bell struck midnight.\n\tNo ships remained at the pier.\n";
    let html = &parse_txt_to_chapters(novel)[0].html_content;
    assert!(!html.contains("<table>"));
}

#[test]
fn unclosed_fence_does_not_swallow_subsequent_paragraphs() {
    let input = "```\nstray opening fence\n\nNormal paragraph after the fence.\n";
    let html = &parse_txt_to_chapters(input)[0].html_content;
    assert!(!html.contains("<pre><code>"));
    assert!(html.contains("Normal paragraph after the fence."));
}

#[test]
fn parses_narrow_gfm_delimiter_columns() {
    let md = "| # | Name |\n| - | ---- |\n| 1 | Ada  |\n| 2 | Bob  |\n";
    let html = &parse_txt_to_chapters(md)[0].html_content;
    assert!(html.contains("<table><thead><tr><th>#</th><th>Name</th></tr></thead>"));
    assert!(html.contains("<td>Ada</td>"));
}

#[test]
fn numbered_lists_require_strict_digit_prefix_and_escape_html() {
    let input = concat!(
        "1. First item\n",
        "2. <b>Escaped</b> item\n",
        "2024 was great. <script>alert(1)</script>\n",
        "3 <img src=x onerror=alert(1)>. Not a list\n",
        "3.14 is approximately pi.\n",
    );
    let html = &parse_txt_to_chapters(input)[0].html_content;

    assert!(html.contains("class='list-item'"));
    assert!(html.contains("1. &nbsp;First item"));
    assert!(html.contains("2. &nbsp;&lt;b&gt;Escaped&lt;/b&gt; item"));
    assert!(html.contains("<p>2024 was great. &lt;script&gt;alert(1)&lt;/script&gt;</p>"));
    assert!(html.contains("<p>3 &lt;img src=x onerror=alert(1)&gt;. Not a list</p>"));
    assert!(html.contains("<p>3.14 is approximately pi.</p>"));
    assert!(!html.contains("<script>"));
    assert!(!html.contains("<img"));
}

#[test]
fn mermaid_fence_renders_locally_without_outbound_network_url() {
    let md = "```mermaid\ngraph TD\n  A[Secret] --> B[Data]\n```\n";
    let html = &parse_txt_to_chapters(md)[0].html_content;
    assert!(html.contains("<pre><code>"));
    assert!(html.contains("A[Secret] --&gt; B[Data]"));
    assert!(!html.contains("mermaid.ink"));
    assert!(!html.contains("<img"));
}
