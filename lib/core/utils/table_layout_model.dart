import 'dart:math' as math;
import 'package:flutter/painting.dart';
import 'package:html/dom.dart' as dom;
import 'package:ferrous/core/utils/table_dom_normalizer.dart';

/// HTML table section kind.
enum TableSectionKind { thead, tbody, tfoot }

/// Column width hint extracted from `<colgroup><col width="..." span="..."></colgroup>`.
class TableColumnHint {
  final double? percent;
  final double? px;

  const TableColumnHint({this.percent, this.px});

  bool get hasValue => percent != null || px != null;
}

/// Normalized cell placed at a guaranteed non-overlapping slot in the 2D occupancy grid.
class TableIrCell {
  final dom.Element element;
  final int rowIndex;
  final int colIndex;
  final int rowSpan;
  final int colSpan;
  final bool isHeader;
  final TableSectionKind section;
  final TextAlign? textAlign;
  final Alignment verticalAlign;
  final Color? backgroundColor;
  final bool hasImage;
  final bool hasNestedTable;
  final bool hasMultiBlock;
  final String plainText;

  const TableIrCell({
    required this.element,
    required this.rowIndex,
    required this.colIndex,
    required this.rowSpan,
    required this.colSpan,
    required this.isHeader,
    required this.section,
    this.textAlign,
    this.verticalAlign = Alignment.centerLeft,
    this.backgroundColor,
    this.hasImage = false,
    this.hasNestedTable = false,
    this.hasMultiBlock = false,
    this.plainText = '',
  });

  String get innerHtml => element.innerHtml;
}

/// Normalized row containing only the cells that originate on [rowIndex].
class TableIrRow {
  final dom.Element element;
  final int rowIndex;
  final TableSectionKind section;
  final bool isRepeatedHeader;
  final List<TableIrCell> cells;

  const TableIrRow({
    required this.element,
    required this.rowIndex,
    required this.section,
    required this.isRepeatedHeader,
    required this.cells,
  });
}

/// Crash-proof intermediate representation of an HTML `<table>`.
class TableIr {
  final String role;
  final bool isBorderless;
  final bool isTallTable;
  final dom.Element? captionElement;
  final String captionText;
  final int rowCount;
  final int columnCount;
  final List<TableColumnHint> columnHints;
  final List<TableIrRow> rows;
  final List<TableIrCell> allCells;

  const TableIr({
    required this.role,
    required this.isBorderless,
    required this.isTallTable,
    this.captionElement,
    this.captionText = '',
    required this.rowCount,
    required this.columnCount,
    required this.columnHints,
    required this.rows,
    required this.allCells,
  });

  bool get isEmpty => rowCount == 0 || columnCount == 0 || allCells.isEmpty;
  bool get isLayout => role == TableDomNormalizer.roleLayout;
  bool get isCallout => role == TableDomNormalizer.roleCallout;
  bool get isNested => role == TableDomNormalizer.roleNested;
  bool get isData => role == TableDomNormalizer.roleData;
  bool get hasHeaderRow => rows.any((r) => r.section == TableSectionKind.thead);
}

/// Shared layout output consumed by both `SafeScreenPaginator` and `FerrousTableWidget`.
class TableLayoutMetrics {
  final List<double> colWidths;
  final List<double> rowHeights;
  final double borderWidth;
  final double captionHeight;
  final double totalTableWidth;
  final double totalTableHeight;
  final double totalHeight;
  final bool isScrollable;

  const TableLayoutMetrics({
    required this.colWidths,
    required this.rowHeights,
    required this.borderWidth,
    required this.captionHeight,
    required this.totalTableWidth,
    required this.totalTableHeight,
    required this.totalHeight,
    required this.isScrollable,
  });

  static const TableLayoutMetrics empty = TableLayoutMetrics(
    colWidths: [],
    rowHeights: [],
    borderWidth: 0,
    captionHeight: 0,
    totalTableWidth: 0,
    totalTableHeight: 0,
    totalHeight: 0,
    isScrollable: false,
  );
}

/// Builds a crash-proof [TableIr] from a normalized HTML `<table>` element.
class TableIrBuilder {
  static final RegExp _textAlignCssRegex = RegExp(
    r'(?:^|;)\s*text-align\s*:\s*([a-z-]+)',
    caseSensitive: false,
  );
  static final RegExp _valignCssRegex = RegExp(
    r'(?:^|;)\s*vertical-align\s*:\s*([a-z-]+)',
    caseSensitive: false,
  );
  static final RegExp _widthCssRegex = RegExp(
    r'(?:^|;)\s*width\s*:\s*([\d.]+)\s*(%|px|pt|em|rem)?',
    caseSensitive: false,
  );
  static final RegExp _bgCssRegex = RegExp(
    r'(?:^|;)\s*background(?:-color)?\s*:\s*([^;]+)',
    caseSensitive: false,
  );
  static final RegExp _hexColorRegex = RegExp(r'^#?([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$');
  static final RegExp _rgbColorRegex = RegExp(
    r'^rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*(?:,\s*([\d.]+)\s*)?\)$',
    caseSensitive: false,
  );

  static const Set<String> _imageTags = {'img', 'svg', 'image', 'picture'};
  static const Set<String> _blockTags = {'p', 'div', 'ul', 'ol', 'li', 'blockquote', 'pre', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6'};

  static TableIr fromElement(dom.Element tableEl) {
    final role = tableEl.attributes[TableDomNormalizer.roleAttribute] ??
        TableDomNormalizer.roleData;
    final isBorderless =
        tableEl.attributes[TableDomNormalizer.borderlessAttribute] == 'true' ||
            role == TableDomNormalizer.roleLayout;
    final isTallTable =
        tableEl.attributes[TableDomNormalizer.tallTableAttribute] == 'true';

    final captionEl = TableDomNormalizer.collectDirectCaption(tableEl);
    final captionText = captionEl?.text.trim() ?? '';
    final columnHints = _extractColumnHints(tableEl);

    // Group direct rows by HTML5 section order: thead -> tbody/bare tr -> tfoot.
    final theadEntries = <({dom.Element row, bool repeated})>[];
    final tbodyEntries = <({dom.Element row, bool repeated})>[];
    final tfootEntries = <({dom.Element row, bool repeated})>[];

    for (final child in tableEl.children) {
      final tag = child.localName?.toLowerCase();
      if (tag == 'thead') {
        final sectionRepeated =
            child.attributes[TableDomNormalizer.repeatedAttribute] == 'true';
        for (final row in child.children) {
          if (row.localName?.toLowerCase() == 'tr') {
            final rowRepeated = sectionRepeated ||
                row.attributes[TableDomNormalizer.repeatedAttribute] == 'true';
            theadEntries.add((row: row, repeated: rowRepeated));
          }
        }
      } else if (tag == 'tbody') {
        final sectionRepeated =
            child.attributes[TableDomNormalizer.repeatedAttribute] == 'true';
        for (final row in child.children) {
          if (row.localName?.toLowerCase() == 'tr') {
            final rowRepeated = sectionRepeated ||
                row.attributes[TableDomNormalizer.repeatedAttribute] == 'true';
            tbodyEntries.add((row: row, repeated: rowRepeated));
          }
        }
      } else if (tag == 'tfoot') {
        final sectionRepeated =
            child.attributes[TableDomNormalizer.repeatedAttribute] == 'true';
        for (final row in child.children) {
          if (row.localName?.toLowerCase() == 'tr') {
            final rowRepeated = sectionRepeated ||
                row.attributes[TableDomNormalizer.repeatedAttribute] == 'true';
            tfootEntries.add((row: row, repeated: rowRepeated));
          }
        }
      } else if (tag == 'tr') {
        final rowRepeated =
            child.attributes[TableDomNormalizer.repeatedAttribute] == 'true';
        tbodyEntries.add((row: child, repeated: rowRepeated));
      }
    }

    final irRows = <TableIrRow>[];
    final allCells = <TableIrCell>[];
    var maxCols = 0;

    void processSection(
      List<({dom.Element row, bool repeated})> entries,
      TableSectionKind section,
    ) {
      if (entries.isEmpty) return;

      final occupied = List<List<bool>>.generate(entries.length, (_) => <bool>[]);

      for (var rLocal = 0; rLocal < entries.length; rLocal++) {
        final entry = entries[rLocal];
        final globalRowIndex = irRows.length;
        final rowCells = <TableIrCell>[];
        final rowAlign = _parseTextAlign(entry.row.attributes['align'], entry.row.attributes['style']);
        final rowValign = _parseVerticalAlign(entry.row.attributes['valign'], entry.row.attributes['style']);
        final rowBg = _parseColor(entry.row.attributes['bgcolor'], entry.row.attributes['style']);

        var col = 0;
        final directCells = TableDomNormalizer.collectDirectCells(entry.row);
        for (final cellEl in directCells) {
          while (col < occupied[rLocal].length && occupied[rLocal][col]) {
            col++;
          }

          final colSpan = TableDomNormalizer.parseSpan(cellEl.attributes['colspan']);
          final rawRowSpan = TableDomNormalizer.parseSpan(
            cellEl.attributes['rowspan'],
            allowZero: true,
          );
          final remainingRows = entries.length - rLocal;
          final rowSpan = rawRowSpan == 0
              ? remainingRows
              : rawRowSpan.clamp(1, remainingRows);

          // Mark 2D occupancy slots, dynamically growing rows as needed.
          for (var dr = 0; dr < rowSpan; dr++) {
            final targetRow = occupied[rLocal + dr];
            final neededLen = col + colSpan;
            while (targetRow.length < neededLen) {
              targetRow.add(false);
            }
            for (var dc = 0; dc < colSpan; dc++) {
              targetRow[col + dc] = true;
            }
          }

          if (col + colSpan > maxCols) {
            maxCols = col + colSpan;
          }

          final isHeader = cellEl.localName?.toLowerCase() == 'th' ||
              section == TableSectionKind.thead;
          final textAlign =
              _parseTextAlign(cellEl.attributes['align'], cellEl.attributes['style']) ??
                  rowAlign;
          final verticalAlign =
              _parseVerticalAlign(cellEl.attributes['valign'], cellEl.attributes['style']) ??
                  rowValign ??
                  (isHeader ? Alignment.centerLeft : Alignment.topLeft);
          final bg =
              _parseColor(cellEl.attributes['bgcolor'], cellEl.attributes['style']) ??
                  rowBg;

          final hasImage = cellEl.children.any((c) {
                final t = c.localName?.toLowerCase();
                return t != null && _imageTags.contains(t);
              }) ||
              cellEl.querySelector('img, svg, image, picture') != null;
          final hasNestedTable = cellEl.querySelector('table') != null;
          final blockChildCount = cellEl.children.where((c) {
            final t = c.localName?.toLowerCase();
            return t != null && _blockTags.contains(t);
          }).length;

          final irCell = TableIrCell(
            element: cellEl,
            rowIndex: globalRowIndex,
            colIndex: col,
            rowSpan: rowSpan,
            colSpan: colSpan,
            isHeader: isHeader,
            section: section,
            textAlign: textAlign,
            verticalAlign: verticalAlign,
            backgroundColor: bg,
            hasImage: hasImage,
            hasNestedTable: hasNestedTable,
            hasMultiBlock: blockChildCount >= 2,
            plainText: _extractCellTextForSizing(cellEl),
          );

          rowCells.add(irCell);
          allCells.add(irCell);
          col += colSpan;
        }

        irRows.add(TableIrRow(
          element: entry.row,
          rowIndex: globalRowIndex,
          section: section,
          isRepeatedHeader: entry.repeated,
          cells: rowCells,
        ));
      }
    }

    processSection(theadEntries, TableSectionKind.thead);
    processSection(tbodyEntries, TableSectionKind.tbody);
    processSection(tfootEntries, TableSectionKind.tfoot);

    return TableIr(
      role: role,
      isBorderless: isBorderless,
      isTallTable: isTallTable,
      captionElement: captionEl,
      captionText: captionText,
      rowCount: irRows.length,
      columnCount: maxCols,
      columnHints: columnHints,
      rows: irRows,
      allCells: allCells,
    );
  }

  static List<TableColumnHint> _extractColumnHints(dom.Element tableEl) {
    final hints = <TableColumnHint>[];
    void handleCol(dom.Element col) {
      final span = TableDomNormalizer.parseSpan(col.attributes['span']);
      final hint = _parseWidthHint(col.attributes['width'], col.attributes['style']);
      for (var i = 0; i < span; i++) {
        hints.add(hint);
      }
    }

    for (final child in tableEl.children) {
      final tag = child.localName?.toLowerCase();
      if (tag == 'colgroup') {
        final colChildren = child.children.where((c) => c.localName?.toLowerCase() == 'col').toList();
        if (colChildren.isEmpty) {
          handleCol(child);
        } else {
          for (final col in colChildren) {
            handleCol(col);
          }
        }
      } else if (tag == 'col') {
        handleCol(child);
      }
    }
    return hints;
  }

  static TableColumnHint _parseWidthHint(String? attrWidth, String? style) {
    String? raw = attrWidth?.trim();
    if ((raw == null || raw.isEmpty) && style != null) {
      final m = _widthCssRegex.firstMatch(style);
      if (m != null) {
        final numPart = m.group(1) ?? '';
        final unitPart = m.group(2) ?? 'px';
        raw = '$numPart$unitPart';
      }
    }
    if (raw == null || raw.isEmpty) return const TableColumnHint();

    final lower = raw.toLowerCase();
    if (lower.endsWith('%')) {
      final val = double.tryParse(lower.substring(0, lower.length - 1).trim());
      if (val != null && val > 0 && val <= 100) {
        return TableColumnHint(percent: val / 100.0);
      }
      return const TableColumnHint();
    }

    final numMatch = RegExp(r'^([\d.]+)\s*(px|pt|em|rem)?$').firstMatch(lower);
    if (numMatch != null) {
      final val = double.tryParse(numMatch.group(1) ?? '');
      final unit = numMatch.group(2) ?? 'px';
      if (val != null && val > 0) {
        final px = switch (unit) {
          'pt' => val * 1.333,
          'em' || 'rem' => val * 14.0,
          _ => val,
        };
        if (px >= 16.0 && px <= 1200.0) {
          return TableColumnHint(px: px);
        }
      }
    }
    return const TableColumnHint();
  }

  static TextAlign? _parseTextAlign(String? attr, String? style) {
    String? raw = attr?.trim().toLowerCase();
    if ((raw == null || raw.isEmpty) && style != null) {
      raw = _textAlignCssRegex.firstMatch(style)?.group(1)?.trim().toLowerCase();
    }
    return switch (raw) {
      'center' => TextAlign.center,
      'right' || 'end' => TextAlign.right,
      'left' || 'start' => TextAlign.left,
      'justify' => TextAlign.justify,
      _ => null,
    };
  }

  static Alignment? _parseVerticalAlign(String? attr, String? style) {
    String? raw = attr?.trim().toLowerCase();
    if ((raw == null || raw.isEmpty) && style != null) {
      raw = _valignCssRegex.firstMatch(style)?.group(1)?.trim().toLowerCase();
    }
    return switch (raw) {
      'top' => Alignment.topLeft,
      'middle' || 'center' => Alignment.centerLeft,
      'bottom' => Alignment.bottomLeft,
      _ => null,
    };
  }

  static Color? _parseColor(String? attr, String? style) {
    String? raw = attr?.trim();
    if ((raw == null || raw.isEmpty) && style != null) {
      raw = _bgCssRegex.firstMatch(style)?.group(1)?.trim();
    }
    if (raw == null || raw.isEmpty) return null;
    final lower = raw.toLowerCase();
    if (lower == 'transparent' || lower == 'none' || lower == 'inherit') {
      return null;
    }

    final hexMatch = _hexColorRegex.firstMatch(lower);
    if (hexMatch != null) {
      var hex = hexMatch.group(1)!;
      if (hex.length == 3) {
        hex = hex.split('').map((c) => '$c$c').join();
      }
      if (hex.length == 6) {
        final v = int.tryParse('FF$hex', radix: 16);
        return v != null ? Color(v) : null;
      }
      if (hex.length == 8) {
        final v = int.tryParse(hex, radix: 16);
        return v != null ? Color(v) : null;
      }
    }

    final rgbMatch = _rgbColorRegex.firstMatch(lower);
    if (rgbMatch != null) {
      final r = int.tryParse(rgbMatch.group(1) ?? '')?.clamp(0, 255) ?? 0;
      final g = int.tryParse(rgbMatch.group(2) ?? '')?.clamp(0, 255) ?? 0;
      final b = int.tryParse(rgbMatch.group(3) ?? '')?.clamp(0, 255) ?? 0;
      final aRaw = rgbMatch.group(4);
      final a = aRaw != null ? (double.tryParse(aRaw)?.clamp(0.0, 1.0) ?? 1.0) : 1.0;
      if (a <= 0.01) return null;
      return Color.fromRGBO(r, g, b, a);
    }

    return null;
  }

  /// Extracts text for column/row sizing, preserving line breaks from `<br>`
  /// and `<p>` blocks while skipping nested table inflation.
  static String _extractCellTextForSizing(dom.Element cellEl) {
    final buffer = StringBuffer();
    void walk(dom.Node node) {
      if (node is dom.Text) {
        buffer.write(node.data.replaceAll(RegExp(r'[ \t\r\n]+'), ' '));
        return;
      }
      if (node is dom.Element) {
        final tag = node.localName?.toLowerCase();
        if (tag == 'script' || tag == 'style' || tag == 'noscript') return;
        if (tag == 'table') {
          buffer.write(' [table] ');
          return;
        }
        if (tag == 'br') {
          buffer.write('\n');
          return;
        }
        final isBlock = tag != null && _blockTags.contains(tag);
        for (final child in node.nodes) {
          walk(child);
        }
        if (isBlock && buffer.isNotEmpty) {
          buffer.write('\n');
        }
      }
    }

    for (final child in cellEl.nodes) {
      walk(child);
    }
    return buffer.toString().replaceAll(RegExp(r'\n{2,}'), '\n').trim();
  }
}

/// Computes deterministic column widths and exact row heights shared between
/// `SafeScreenPaginator` and `FerrousTableWidget`.
class TableColumnSizer {
  static final RegExp _wordSplitRegex = RegExp(r'[\s\u00A0]+');

  static TableLayoutMetrics compute({
    required TableIr ir,
    required double availableWidth,
    required TextStyle bodyStyle,
    required TextStyle headerStyle,
    double cellHorizontalPadding = 10.0,
    double cellVerticalPadding = 7.0,
    double borderWidth = 0.75,
    bool includeCardChrome = false,
    double cardChromeHeight = 44.0,
    double captionVerticalPadding = 8.0,
    double maxScrollableColWidth = 320.0,
    double minColWidth = 56.0,
    double imageFallbackHeight = 140.0,
    TextScaler textScaler = TextScaler.noScaling,
  }) {
    if (ir.isEmpty) return TableLayoutMetrics.empty;

    final safeAvailW = availableWidth.isFinite && availableWidth > 20.0
        ? availableWidth
        : 320.0;
    final cols = ir.columnCount;
    final rows = ir.rowCount;
    final effectiveBorder = ir.isBorderless ? 0.0 : borderWidth;
    final borderBudget = effectiveBorder * (cols + 1);
    final padX = cellHorizontalPadding * 2.0;
    final padY = cellVerticalPadding * 2.0;
    final maxColCap = (safeAvailW * 0.62).clamp(160.0, maxScrollableColWidth);

    final minWidths = List<double>.filled(cols, minColWidth);
    final naturalWidths = List<double>.filled(cols, minColWidth);

    // 1. Measure single-column cell min-word and natural unwrapped widths.
    for (final cell in ir.allCells) {
      if (cell.colSpan != 1) continue;
      final c = cell.colIndex;
      if (c < 0 || c >= cols) continue;

      final style = cell.isHeader ? headerStyle : bodyStyle;
      final text = cell.plainText;

      if (text.isEmpty) {
        if (cell.hasImage || cell.hasNestedTable) {
          minWidths[c] = math.max(minWidths[c], math.min(96.0, maxColCap));
          naturalWidths[c] = math.max(naturalWidths[c], math.min(180.0, maxColCap));
        }
        continue;
      }

      final longestWord = _findLongestToken(text);
      final minWordW = (_measureSingleLineWidth(longestWord, style, textScaler) + padX)
          .clamp(48.0, 140.0);
      minWidths[c] = math.max(minWidths[c], minWordW);

      // Measure longest explicit line in cell text.
      var maxLineW = 0.0;
      for (final line in text.split('\n')) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        final w = _measureSingleLineWidth(trimmed, style, textScaler);
        if (w > maxLineW) maxLineW = w;
      }
      final desiredW = (maxLineW + padX + 4.0).clamp(minColWidth, maxColCap);
      naturalWidths[c] = math.max(naturalWidths[c], desiredW);

      if (cell.hasImage) {
        naturalWidths[c] = math.max(naturalWidths[c], math.min(180.0, maxColCap));
      }
    }

    // 2. Apply <colgroup> width hints where present and valid.
    final usableWidthForHints = math.max(40.0, safeAvailW - borderBudget);
    for (var c = 0; c < cols && c < ir.columnHints.length; c++) {
      final hint = ir.columnHints[c];
      if (hint.percent != null) {
        final target = (usableWidthForHints * hint.percent!).clamp(minColWidth, maxColCap);
        naturalWidths[c] = target;
        minWidths[c] = math.min(minWidths[c], target);
      } else if (hint.px != null) {
        final target = hint.px!.clamp(minColWidth, maxColCap);
        naturalWidths[c] = target;
      }
    }

    // 3. Account for colspan cells whose text requires wider combined width.
    for (final cell in ir.allCells) {
      if (cell.colSpan <= 1) continue;
      final start = cell.colIndex;
      final end = math.min(cols, start + cell.colSpan);
      if (end <= start) continue;
      final style = cell.isHeader ? headerStyle : bodyStyle;
      final text = cell.plainText;
      if (text.isEmpty) continue;

      final combinedNat = naturalWidths.sublist(start, end).fold(0.0, (a, b) => a + b);
      final desired = (_measureSingleLineWidth(text.replaceAll('\n', ' '), style, textScaler) + padX)
          .clamp(minColWidth, maxColCap * (end - start));
      if (desired > combinedNat) {
        final extra = (desired - combinedNat) / (end - start);
        for (var c = start; c < end; c++) {
          naturalWidths[c] = (naturalWidths[c] + extra).clamp(minColWidth, maxColCap);
        }
      }
    }

    // 4. Choose Fit-to-Width vs Scrollable mode.
    final sumMin = minWidths.fold(0.0, (a, b) => a + b);
    final sumNat = naturalWidths.fold(0.0, (a, b) => a + b);
    final forceFit = ir.isLayout || ir.isCallout || ir.isNested;
    final canFit = forceFit ||
        (sumNat + borderBudget <= safeAvailW) ||
        (cols <= 5 && sumMin + borderBudget <= safeAvailW);

    final colWidths = List<double>.filled(cols, minColWidth);
    final targetTotalColW = math.max(1.0, safeAvailW - borderBudget);

    if (canFit) {
      if (sumNat <= targetTotalColW) {
        // Expand columns proportionally to fill 100% of availableWidth cleanly.
        final extra = targetTotalColW - sumNat;
        final weightSum = sumNat > 0 ? sumNat : cols.toDouble();
        for (var c = 0; c < cols; c++) {
          final w = sumNat > 0 ? naturalWidths[c] : 1.0;
          colWidths[c] = naturalWidths[c] + extra * (w / weightSum);
        }
      } else if (sumMin <= targetTotalColW) {
        // Interpolate cleanly between minWidths and naturalWidths.
        final slackBudget = targetTotalColW - sumMin;
        final flexTotal = math.max(0.001, sumNat - sumMin);
        final ratio = (slackBudget / flexTotal).clamp(0.0, 1.0);
        for (var c = 0; c < cols; c++) {
          colWidths[c] = minWidths[c] + (naturalWidths[c] - minWidths[c]) * ratio;
        }
      } else {
        // Ultra-narrow pane (e.g., narrow Split View / Bubble): scale proportionally.
        final weightSum = sumMin > 0 ? sumMin : cols.toDouble();
        for (var c = 0; c < cols; c++) {
          final w = sumMin > 0 ? minWidths[c] : 1.0;
          colWidths[c] = math.max(12.0, targetTotalColW * (w / weightSum));
        }
      }
    } else {
      // Scrollable mode: keep finite capped widths so long prose wraps cleanly.
      for (var c = 0; c < cols; c++) {
        colWidths[c] = naturalWidths[c].clamp(minColWidth, maxColCap);
      }
    }

    final totalTableWidth = colWidths.fold(0.0, (a, b) => a + b) + borderBudget;
    final isScrollable = ir.isData && !forceFit && totalTableWidth > safeAvailW + 1.0;

    // 5. Measure exact per-row heights at resolved column widths.
    final rowHeights = List<double>.filled(
      rows,
      math.max(24.0, (bodyStyle.fontSize ?? 14.0) * (bodyStyle.height ?? 1.3) + padY),
    );

    double spannedWidth(TableIrCell cell) {
      var w = 0.0;
      final end = math.min(cols, cell.colIndex + cell.colSpan);
      for (var c = cell.colIndex; c < end; c++) {
        w += colWidths[c];
      }
      final internalBorders = math.max(0, end - cell.colIndex - 1);
      return w + internalBorders * effectiveBorder;
    }

    double measureCellHeight(TableIrCell cell) {
      final cellW = spannedWidth(cell);
      final contentW = math.max(12.0, cellW - padX);
      final style = cell.isHeader ? headerStyle : bodyStyle;
      var h = 0.0;
      if (cell.plainText.isNotEmpty) {
        final painter = TextPainter(
          text: TextSpan(text: cell.plainText, style: style),
          textDirection: TextDirection.ltr,
          textAlign: cell.textAlign ?? TextAlign.left,
          textScaler: textScaler,
        )..layout(maxWidth: contentW);
        h += painter.height;
      } else {
        h += (style.fontSize ?? 14.0) * (style.height ?? 1.3);
      }
      if (cell.hasMultiBlock) {
        h += 6.0;
      }
      if (cell.hasImage) {
        h += math.min(imageFallbackHeight, contentW * 0.75);
      }
      if (cell.hasNestedTable) {
        h += 48.0;
      }
      return h + padY;
    }

    // First pass: single-row cells determine baseline row heights.
    for (final cell in ir.allCells) {
      if (cell.rowSpan != 1) continue;
      if (cell.rowIndex < 0 || cell.rowIndex >= rows) continue;
      final h = measureCellHeight(cell);
      if (h > rowHeights[cell.rowIndex]) {
        rowHeights[cell.rowIndex] = h;
      }
    }

    // Second pass: distribute excess height from rowspan > 1 cells.
    for (final cell in ir.allCells) {
      if (cell.rowSpan <= 1) continue;
      final start = cell.rowIndex;
      final end = math.min(rows, start + cell.rowSpan);
      if (end <= start) continue;

      final needed = measureCellHeight(cell);
      final internalBorders = math.max(0, end - start - 1) * effectiveBorder;
      final current = rowHeights.sublist(start, end).fold(0.0, (a, b) => a + b) + internalBorders;
      if (needed > current) {
        final deficit = (needed - current) / (end - start);
        for (var r = start; r < end; r++) {
          rowHeights[r] += deficit;
        }
      }
    }

    // 6. Optional caption height.
    var captionHeight = 0.0;
    if (ir.captionText.isNotEmpty) {
      final capStyle = headerStyle.copyWith(
        fontSize: (headerStyle.fontSize ?? 13.0) * 0.95,
      );
      final painter = TextPainter(
        text: TextSpan(text: ir.captionText, style: capStyle),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.left,
        textScaler: textScaler,
      )..layout(maxWidth: math.max(40.0, safeAvailW - 8.0));
      captionHeight = painter.height + captionVerticalPadding;
    }

    final gridHeight =
        rowHeights.fold(0.0, (a, b) => a + b) + effectiveBorder * (rows + 1);
    final totalTableHeight = captionHeight + gridHeight;
    final totalHeight =
        totalTableHeight + (includeCardChrome && isScrollable ? cardChromeHeight : 0.0);

    return TableLayoutMetrics(
      colWidths: colWidths,
      rowHeights: rowHeights,
      borderWidth: effectiveBorder,
      captionHeight: captionHeight,
      totalTableWidth: totalTableWidth,
      totalTableHeight: totalTableHeight,
      totalHeight: totalHeight,
      isScrollable: isScrollable,
    );
  }

  static String _findLongestToken(String text) {
    var longest = '';
    for (final part in text.split(_wordSplitRegex)) {
      if (part.length > longest.length) {
        longest = part;
      }
    }
    return longest.isEmpty ? 'W' : longest;
  }

  static double _measureSingleLineWidth(
    String text,
    TextStyle style,
    TextScaler textScaler,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      textScaler: textScaler,
    )..layout();
    return painter.width;
  }
}
