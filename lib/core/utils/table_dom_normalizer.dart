import 'package:html/dom.dart' as dom;
import 'package:ferrous/core/utils/css_rule_resolver.dart';

/// Normalizes, sanitizes, and classifies HTML `<table>` elements in a single
/// background-isolate DOM pass before pagination or rendering.
///
/// Responsibilities:
/// - Strip empty height-only `<div style="height: ...">` spacers inside cells.
/// - Unwrap redundant 1-column / 1x1 layout tables whose only job is wrapping
///   another `<table>`, preserving any `id` navigation anchors.
/// - Tag nested tables inside `<td>`/`<th>` with `data-ferrous-table-role="nested"`.
/// - Repair malformed `colspan`/`rowspan` (and `col`/`colgroup` `span`) values.
/// - Classify top-level tables as `layout`, `callout`, or `data`.
class TableDomNormalizer {
  static const String roleAttribute = 'data-ferrous-table-role';
  static const String borderlessAttribute = 'data-ferrous-borderless';
  static const String repeatedAttribute = 'data-ferrous-repeated';
  static const String tallTableAttribute = 'data-ferrous-tall-table';

  static const String roleLayout = 'layout';
  static const String roleCallout = 'callout';
  static const String roleData = 'data';
  static const String roleNested = 'nested';

  static const int maxSpanValue = 64;

  static const Set<String> _tableScopeTags = {
    'table',
    'thead',
    'tbody',
    'tfoot',
    'tr',
    'th',
    'td',
    'caption',
  };

  static const Set<String> _mediaTags = {'img', 'svg', 'image', 'picture', 'canvas'};

  static final RegExp _heightSpacerStyleRegex = RegExp(
    r'^(?:\s*height\s*:\s*[\d.]+(?:px|pt|em|rem|ex|%)?\s*;?\s*)+$',
    caseSensitive: false,
  );

  static final RegExp _borderDeclRegex = RegExp(
    r'(?:^|;)\s*border(?:-(?:top|right|bottom|left))?(?:-width|-style)?\s*:\s*([^;]+)',
    caseSensitive: false,
  );

  static final RegExp _bgDeclRegex = RegExp(
    r'(?:^|;)\s*background(?:-color)?\s*:\s*([^;]+)',
    caseSensitive: false,
  );

  static final RegExp _borderWidthRegex = RegExp(
    r'(?:^|\s)([\d.]+)\s*(?:px|pt|em|rem|ex)?(?:\s|$)',
    caseSensitive: false,
  );

  static final RegExp _pageNumberRegex = RegExp(
    r'^(?:\d+|[ivxlcdm]+|[–—\-\s.·•]+)$',
    caseSensitive: false,
  );

  /// Returns `true` if [node] lies inside a table (`table`, `thead`, `tbody`,
  /// `tfoot`, `tr`, `th`, `td`, `caption`). When [includeSelf] is `true`,
  /// [node] itself is also checked.
  static bool isInsideTable(dom.Node node, {bool includeSelf = false}) {
    dom.Node? current = includeSelf ? node : node.parentNode;
    while (current != null) {
      if (current is dom.Element) {
        final tag = current.localName?.toLowerCase();
        if (tag != null && _tableScopeTags.contains(tag)) {
          return true;
        }
      }
      current = current.parentNode;
    }
    return false;
  }

  /// Parses an HTML table span attribute safely, clamping to `[1, maxSpan]`
  /// (or preserving `0` when [allowZero] is `true` for HTML5 `rowspan="0"`).
  static int parseSpan(
    String? raw, {
    bool allowZero = false,
    int maxSpan = maxSpanValue,
  }) {
    if (raw == null) return 1;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 1;
    final parsed = int.tryParse(trimmed);
    if (parsed == null) return 1;
    if (parsed == 0 && allowZero) return 0;
    if (parsed <= 0) return 1;
    if (parsed > maxSpan) return maxSpan;
    return parsed;
  }

  /// Collects all `<tr>` elements owned directly by [table] (skipping rows
  /// that belong to nested inner tables).
  static List<dom.Element> collectDirectRows(dom.Element table) {
    final rows = <dom.Element>[];
    void visit(dom.Element container) {
      for (final child in container.children) {
        final tag = child.localName?.toLowerCase();
        if (tag == 'tr') {
          rows.add(child);
        } else if (tag == 'thead' || tag == 'tbody' || tag == 'tfoot') {
          visit(child);
        }
      }
    }

    visit(table);
    return rows;
  }

  /// Collects all direct `<td>` and `<th>` elements owned by [row].
  static List<dom.Element> collectDirectCells(dom.Element row) {
    final cells = <dom.Element>[];
    for (final child in row.children) {
      final tag = child.localName?.toLowerCase();
      if (tag == 'td' || tag == 'th') {
        cells.add(child);
      }
    }
    return cells;
  }

  /// Returns the direct `<caption>` element of [table], if any.
  static dom.Element? collectDirectCaption(dom.Element table) {
    for (final child in table.children) {
      if (child.localName?.toLowerCase() == 'caption') {
        return child;
      }
    }
    return null;
  }

  /// Normalizes and classifies every `<table>` inside [root] in place.
  static void normalize(
    dom.Element? root, [
    Map<String, ResolvedCssRule> cssRules = const {},
  ]) {
    if (root == null) return;

    // Fast path: skip DOM traversal entirely on chapters with no tables.
    final initialTables = root.querySelectorAll('table');
    if (initialTables.isEmpty) return;

    // 1. Strip empty height-only cell spacers (e.g. DOCX `<div style="height: 12px"></div>`).
    _stripEmptyCellSpacers(root);

    // 2. Iteratively unwrap redundant outer 1-column / 1x1 layout tables that
    //    only wrap another <table>, preserving all `id` anchors.
    _unwrapRedundantTableWrappers(root);

    // 3. Re-query after unwrapping, repair attributes, and classify each table.
    final tables = root.querySelectorAll('table');
    for (final table in tables) {
      _normalizeTableAttributes(table);
      final role = _classifyTable(table, cssRules);
      table.attributes[roleAttribute] = role;
    }
  }

  static void _stripEmptyCellSpacers(dom.Element root) {
    final divs = List<dom.Element>.from(
      root.querySelectorAll('td div, th div'),
    );
    for (final div in divs) {
      if (div.parent == null) continue;
      if (div.attributes.containsKey('id')) continue;
      if (div.children.isNotEmpty) continue;
      if (div.text.trim().isNotEmpty) continue;

      final style = div.attributes['style'];
      if (style == null || style.trim().isEmpty) continue;
      if (_heightSpacerStyleRegex.hasMatch(style)) {
        div.remove();
      }
    }
  }

  static void _unwrapRedundantTableWrappers(dom.Element root) {
    const maxPasses = 8;
    for (var pass = 0; pass < maxPasses; pass++) {
      var unwrappedAny = false;
      final tables = List<dom.Element>.from(root.querySelectorAll('table'));
      for (final table in tables) {
        if (table.parent == null) continue;
        final innerTable = _extractSoleWrappedTable(table);
        if (innerTable == null) continue;
        _replaceWrapperWithInnerTable(table, innerTable);
        unwrappedAny = true;
      }
      if (!unwrappedAny) break;
    }
  }

  /// If [table] is a 1-column layout wrapper whose sole meaningful content is
  /// one direct inner `<table>`, returns that inner `<table>`; otherwise `null`.
  static dom.Element? _extractSoleWrappedTable(dom.Element table) {
    final caption = collectDirectCaption(table);
    if (caption != null && caption.text.trim().isNotEmpty) return null;

    final rows = collectDirectRows(table);
    if (rows.isEmpty) return null;

    dom.Element? soleInnerTable;
    dom.Element? soleCell;

    for (final row in rows) {
      final cells = collectDirectCells(row);
      if (cells.length > 1) return null;
      if (cells.isEmpty) continue;

      final cell = cells.first;
      if (cell.localName?.toLowerCase() == 'th') return null;
      final colSpan = parseSpan(cell.attributes['colspan']);
      if (colSpan > 1) return null;

      if (_isCellEmpty(cell)) continue;

      if (soleCell != null) return null;

      final wrapped = _findSoleChildTable(cell);
      if (wrapped == null) return null;

      soleCell = cell;
      soleInnerTable = wrapped;
    }

    return soleInnerTable;
  }

  static dom.Element? _findSoleChildTable(dom.Element container) {
    dom.Element? found;
    for (final node in container.nodes) {
      if (node is dom.Text) {
        if (node.data.trim().isNotEmpty) return null;
        continue;
      }
      if (node is dom.Comment) continue;
      if (node is dom.Element) {
        final tag = node.localName?.toLowerCase();
        if (tag == 'table') {
          if (found != null) return null;
          found = node;
          continue;
        }
        // Allow transparent empty formatting wrappers or single-table wrapper divs.
        if (tag == 'div' || tag == 'span' || tag == 'section' || tag == 'p') {
          final inner = _findSoleChildTable(node);
          if (inner != null) {
            if (found != null) return null;
            found = inner;
            continue;
          }
          if (_isElementEmpty(node)) continue;
        }
        return null;
      }
    }
    return found;
  }

  static void _replaceWrapperWithInnerTable(
    dom.Element wrapper,
    dom.Element innerTable,
  ) {
    final parent = wrapper.parent;
    if (parent == null) return;

    final preservedIds = <String>[];
    void collectId(dom.Element el) {
      final id = el.attributes['id']?.trim();
      if (id != null && id.isNotEmpty && !preservedIds.contains(id)) {
        preservedIds.add(id);
      }
    }

    collectId(wrapper);
    for (final el in wrapper.querySelectorAll('[id]')) {
      if (el == innerTable || _isDescendantOf(el, innerTable)) continue;
      collectId(el);
    }

    final insertIndex = parent.nodes.indexOf(wrapper);
    if (insertIndex < 0) return;

    innerTable.remove();

    final existingInnerId = innerTable.attributes['id']?.trim();
    if ((existingInnerId == null || existingInnerId.isEmpty) &&
        preservedIds.isNotEmpty) {
      innerTable.attributes['id'] = preservedIds.removeAt(0);
    }

    final replacementNodes = <dom.Node>[];
    for (final id in preservedIds) {
      if (id == innerTable.attributes['id']) continue;
      final anchor = dom.Element.tag('span');
      anchor.attributes['id'] = id;
      replacementNodes.add(anchor);
    }
    replacementNodes.add(innerTable);

    parent.nodes.removeAt(insertIndex);
    parent.nodes.insertAll(insertIndex, replacementNodes);
  }

  static void _normalizeTableAttributes(dom.Element table) {
    _normalizeAlignAttributes(table);

    for (final child in table.children) {
      final tag = child.localName?.toLowerCase();
      if (tag == 'colgroup' || tag == 'col') {
        _normalizeColSpanAttr(child);
        if (tag == 'colgroup') {
          for (final col in child.children) {
            if (col.localName?.toLowerCase() == 'col') {
              _normalizeColSpanAttr(col);
            }
          }
        }
      }
    }

    for (final row in collectDirectRows(table)) {
      _normalizeAlignAttributes(row);
      for (final cell in collectDirectCells(row)) {
        _normalizeAlignAttributes(cell);

        if (cell.attributes.containsKey('colspan')) {
          final repaired = parseSpan(cell.attributes['colspan']);
          cell.attributes['colspan'] = '$repaired';
        }
        if (cell.attributes.containsKey('rowspan')) {
          final repaired = parseSpan(cell.attributes['rowspan'], allowZero: true);
          cell.attributes['rowspan'] = '$repaired';
        }
      }
    }
  }

  static void _normalizeColSpanAttr(dom.Element el) {
    if (!el.attributes.containsKey('span')) return;
    final repaired = parseSpan(el.attributes['span']);
    el.attributes['span'] = '$repaired';
  }

  static void _normalizeAlignAttributes(dom.Element el) {
    final align = el.attributes['align'];
    if (align != null) {
      final normalized = align.trim().toLowerCase();
      if (normalized.isEmpty) {
        el.attributes.remove('align');
      } else {
        el.attributes['align'] = normalized;
      }
    }
    final valign = el.attributes['valign'];
    if (valign != null) {
      final normalized = valign.trim().toLowerCase();
      if (normalized.isEmpty) {
        el.attributes.remove('valign');
      } else {
        el.attributes['valign'] = normalized;
      }
    }
  }

  static String _classifyTable(
    dom.Element table,
    Map<String, ResolvedCssRule> cssRules,
  ) {
    // Any table remaining inside a parent table's cell/body is rendered inline.
    if (isInsideTable(table)) {
      return roleNested;
    }

    final rows = collectDirectRows(table);
    if (rows.isEmpty) {
      return roleLayout;
    }

    final caption = collectDirectCaption(table);
    final hasCaption = caption != null && caption.text.trim().isNotEmpty;
    final hasThead = table.children.any(
      (c) => c.localName?.toLowerCase() == 'thead',
    );

    var hasTh = false;
    var maxCols = 0;
    var totalCells = 0;
    var nonEmptyCells = 0;

    for (final row in rows) {
      final cells = collectDirectCells(row);
      var rowCols = 0;
      for (final cell in cells) {
        totalCells++;
        if (cell.localName?.toLowerCase() == 'th') {
          hasTh = true;
        }
        rowCols += parseSpan(cell.attributes['colspan']);
        if (!_isCellEmpty(cell)) {
          nonEmptyCells++;
        }
      }
      if (rowCols > maxCols) {
        maxCols = rowCols;
      }
    }

    if (totalCells == 0 || maxCols == 0 || nonEmptyCells == 0) {
      return roleLayout;
    }

    final borderState = _inspectBorderState(table, cssRules);
    final hasBoxBackground = _hasVisibleBackground(table.attributes['style']);
    final isSingleCellBox =
        (rows.length == 1 && nonEmptyCells == 1) ||
        (maxCols == 1 && nonEmptyCells == 1);

    final ariaRole = table.attributes['role']?.trim().toLowerCase();
    if (ariaRole == 'presentation' || ariaRole == 'none') {
      if (isSingleCellBox && borderState.hasVisibleBorder) {
        return roleCallout;
      }
      return roleLayout;
    }

    final hasHeaderSemantics = hasThead || hasTh || hasCaption;

    if (isSingleCellBox) {
      if (!borderState.isExplicitlyBorderless &&
          (borderState.hasVisibleBorder || hasBoxBackground)) {
        return roleCallout;
      }
      return roleLayout;
    }

    if (maxCols == 1) {
      if (hasHeaderSemantics) return roleData;
      if (!borderState.isExplicitlyBorderless &&
          borderState.hasVisibleBorder &&
          rows.length <= 2) {
        return roleCallout;
      }
      return roleLayout;
    }

    // Multi-column tables:
    if (hasHeaderSemantics) {
      return roleData;
    }
    if (borderState.isExplicitlyBorderless &&
        (maxCols <= 2 ||
            (table.attributes[borderlessAttribute] == 'true' &&
                rows.length <= 2))) {
      return roleLayout;
    }
    if (_looksLikeLinkOnlyToc(rows, nonEmptyCells)) {
      return roleLayout;
    }
    return roleData;
  }

  static ({bool isExplicitlyBorderless, bool hasVisibleBorder})
      _inspectBorderState(
    dom.Element table,
    Map<String, ResolvedCssRule> cssRules,
  ) {
    if (table.attributes[borderlessAttribute] == 'true') {
      return (isExplicitlyBorderless: true, hasVisibleBorder: false);
    }

    var isExplicitlyBorderless = false;
    var hasVisibleBorder = false;

    final borderAttr = table.attributes['border']?.trim();
    if (borderAttr != null && borderAttr.isNotEmpty) {
      final parsed = double.tryParse(borderAttr);
      if (parsed != null) {
        if (parsed == 0) {
          isExplicitlyBorderless = true;
        } else if (parsed > 0) {
          hasVisibleBorder = true;
        }
      }
    }

    final style = table.attributes['style'];
    if (style != null && style.isNotEmpty) {
      for (final match in _borderDeclRegex.allMatches(style)) {
        final rawVal = match.group(1)?.trim().toLowerCase() ?? '';
        if (rawVal.isEmpty) continue;
        if (rawVal == 'none' || rawVal == 'hidden' || rawVal.startsWith('none ') || rawVal.startsWith('hidden ')) {
          isExplicitlyBorderless = true;
          continue;
        }
        final widthMatch = _borderWidthRegex.firstMatch(rawVal);
        if (widthMatch != null) {
          final width = double.tryParse(widthMatch.group(1) ?? '');
          if (width != null) {
            if (width == 0) {
              isExplicitlyBorderless = true;
            } else if (width > 0) {
              hasVisibleBorder = true;
              isExplicitlyBorderless = false;
            }
          }
        }
      }
    }

    if (!hasVisibleBorder && cssRules.isNotEmpty) {
      final rule = CssRuleResolver.resolveRule(table, cssRules);
      if (rule != null) {
        final top = rule.borderTopWidth;
        final bottom = rule.borderBottomWidth;
        if ((top != null && top > 0) || (bottom != null && bottom > 0)) {
          hasVisibleBorder = true;
          isExplicitlyBorderless = false;
        } else if (top == 0 && bottom == 0) {
          isExplicitlyBorderless = true;
        }
      }
    }

    // If a borderless table has explicit borders on its own cells, treat as bordered.
    if (isExplicitlyBorderless &&
        table.attributes[borderlessAttribute] != 'true') {
      for (final row in collectDirectRows(table)) {
        for (final cell in collectDirectCells(row)) {
          final cellStyle = cell.attributes['style'];
          if (cellStyle == null) continue;
          for (final match in _borderDeclRegex.allMatches(cellStyle)) {
            final val = match.group(1)?.trim().toLowerCase() ?? '';
            if (val.isEmpty || val.startsWith('none') || val.startsWith('hidden')) {
              continue;
            }
            final wm = _borderWidthRegex.firstMatch(val);
            final w = double.tryParse(wm?.group(1) ?? '');
            if (w != null && w > 0) {
              hasVisibleBorder = true;
              isExplicitlyBorderless = false;
              break;
            }
          }
          if (hasVisibleBorder) break;
        }
        if (hasVisibleBorder) break;
      }
    }

    return (
      isExplicitlyBorderless: isExplicitlyBorderless,
      hasVisibleBorder: hasVisibleBorder,
    );
  }

  static bool _hasVisibleBackground(String? style) {
    if (style == null || style.isEmpty) return false;
    for (final match in _bgDeclRegex.allMatches(style)) {
      final val = match.group(1)?.trim().toLowerCase() ?? '';
      if (val.isEmpty || val == 'none' || val == 'transparent' || val == 'inherit') {
        continue;
      }
      return true;
    }
    return false;
  }

  static bool _looksLikeLinkOnlyToc(
    List<dom.Element> rows,
    int nonEmptyCells,
  ) {
    if (rows.length < 2 || nonEmptyCells < 2) return false;

    var linkCells = 0;
    var tocCompatibleCells = 0;

    for (final row in rows) {
      for (final cell in collectDirectCells(row)) {
        if (_isCellEmpty(cell)) continue;
        final text = cell.text.trim();
        final links = cell.querySelectorAll('a');
        if (links.isNotEmpty) {
          final linkText = links.map((a) => a.text.trim()).join(' ').trim();
          if (linkText.isNotEmpty && linkText.length >= text.length * 0.8) {
            linkCells++;
            tocCompatibleCells++;
            continue;
          }
        }
        if (_pageNumberRegex.hasMatch(text)) {
          tocCompatibleCells++;
        }
      }
    }

    return linkCells > 0 && tocCompatibleCells == nonEmptyCells;
  }

  static bool _isDescendantOf(dom.Element el, dom.Element ancestor) {
    dom.Node? current = el.parentNode;
    while (current != null) {
      if (identical(current, ancestor)) return true;
      current = current.parentNode;
    }
    return false;
  }

  static bool _isCellEmpty(dom.Element cell) {
    return _isElementEmpty(cell);
  }

  static bool _isElementEmpty(dom.Element el) {
    if (el.text.replaceAll('\u00A0', '').trim().isNotEmpty) return false;
    for (final tag in _mediaTags) {
      if (el.querySelector(tag) != null) return false;
    }
    if (el.querySelector('table') != null) return false;
    return true;
  }
}
