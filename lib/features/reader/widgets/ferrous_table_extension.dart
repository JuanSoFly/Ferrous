import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_html/flutter_html.dart';
import 'package:html/dom.dart' as dom;
import 'package:ferrous/core/utils/paged_layout_contract.dart';
import 'package:ferrous/core/utils/table_dom_normalizer.dart';
import 'package:ferrous/core/utils/table_layout_model.dart';
import 'package:ferrous/data/models/reader_theme_config.dart';
import 'package:ferrous/features/reader/widgets/html_table_viewer.dart';
import 'package:ferrous/features/reader/widgets/table_theme_tokens.dart';

/// Factory providing inline extensions (images, TTS highlights, annotations)
/// for cells rendered inside [FerrousTableExtension].
typedef TableCellExtensionsBuilder = List<HtmlExtension> Function({
  required bool isNested,
  required bool forFullView,
});

/// Ferrous-owned `HtmlExtension` replacing `flutter_html_table` for rendering.
///
/// Features:
/// - Crash-proof 2D occupancy grid via [TableIrBuilder].
/// - Shared [TableColumnSizer] column-width sizing matching `SafeScreenPaginator`.
/// - Intrinsic-height [_FerrousTableGrid] (`RenderBox`) with zero clipping on
///   multi-paragraph cells, bold/code wraps, tall images, and nested tables.
/// - Three-tier semantic rendering:
///   - Tier 1A (`layout`): seamless inline grid with zero card chrome.
///   - Tier 1B (`callout`): subtle bordered callout box with zero table header.
///   - Nested (`nested`): inline grid inside parent cell, capped at depth 4.
///   - Tier 2 (`data`, fits width): 100% Fit-to-Width table with a subtle,
///     non-intrusive Full View button (never hijacks horizontal drags).
///   - Tier 3 (`data`, wide): capped column widths wrapped in [HtmlTableViewer].
class FerrousTableExtension extends HtmlExtension {
  static const int maxNestingDepth = 4;

  static const Set<String> _tableTags = {
    'table',
    'caption',
    'thead',
    'tbody',
    'tfoot',
    'tr',
    'th',
    'td',
    'col',
    'colgroup',
  };

  final ReaderThemeConfig themeConfig;
  final ResolvedFontData fontData;
  final ResolvedFontData boldFontData;
  final TableThemeTokens tokens;
  final Color linkColor;
  final OnTap? onLinkTap;
  final TableCellExtensionsBuilder? cellExtensionsBuilder;
  final bool isInsideNestedTable;
  final bool forFullView;
  final int nestingDepth;

  const FerrousTableExtension({
    required this.themeConfig,
    required this.fontData,
    required this.boldFontData,
    required this.tokens,
    required this.linkColor,
    this.onLinkTap,
    this.cellExtensionsBuilder,
    this.isInsideNestedTable = false,
    this.forFullView = false,
    this.nestingDepth = 0,
  });

  @override
  Set<String> get supportedTags => _tableTags;

  @override
  StyledElement prepare(
    ExtensionContext context,
    List<StyledElement> children,
  ) {
    if (context.elementName == 'table') {
      // Return empty StyledElement children so flutter_html does not double-build
      // inner cells or mount duplicate GlobalKeys (e.g. ttsHighlightKey).
      return StyledElement(
        name: 'table',
        style: Style(
          display: Display.block,
          margin: Margins.zero,
          padding: HtmlPaddings.zero,
        ),
        elementId: context.id,
        elementClasses: context.classes.toList(),
        // Mutable empty list: flutter_html's WhitespaceProcessing calls removeWhere on children.
        children: <StyledElement>[],
        node: context.node,
      );
    }
    return EmptyContentElement(node: context.node);
  }

  @override
  InlineSpan build(ExtensionContext context) {
    if (context.elementName != 'table') {
      return const TextSpan(text: '');
    }
    final element = context.element;
    if (element == null) {
      return const TextSpan(text: '');
    }

    return WidgetSpan(
      child: CssBoxWidget(
        key: AnchorKey.of(context.parser.key, context.styledElement),
        style: Style(
          display: Display.block,
          margin: Margins.zero,
          padding: HtmlPaddings.zero,
        ),
        shrinkWrap: context.parser.shrinkWrap,
        child: FerrousTableWidget(
          tableElement: element,
          themeConfig: themeConfig,
          fontData: fontData,
          boldFontData: boldFontData,
          tokens: tokens,
          linkColor: linkColor,
          onLinkTap: onLinkTap,
          cellExtensionsBuilder: cellExtensionsBuilder,
          isInsideNestedTable: isInsideNestedTable,
          forFullView: forFullView,
          nestingDepth: nestingDepth,
        ),
      ),
    );
  }
}

/// Renders a single normalized HTML `<table>` element using [TableIrBuilder],
/// [TableColumnSizer] (for column widths), and intrinsic-height
/// [_RenderFerrousTableGrid] (for zero-clipping row heights).
class FerrousTableWidget extends StatefulWidget {
  final dom.Element tableElement;
  final ReaderThemeConfig themeConfig;
  final ResolvedFontData fontData;
  final ResolvedFontData boldFontData;
  final TableThemeTokens tokens;
  final Color linkColor;
  final OnTap? onLinkTap;
  final TableCellExtensionsBuilder? cellExtensionsBuilder;
  final bool isInsideNestedTable;
  final bool forFullView;
  final int nestingDepth;

  const FerrousTableWidget({
    super.key,
    required this.tableElement,
    required this.themeConfig,
    required this.fontData,
    required this.boldFontData,
    required this.tokens,
    required this.linkColor,
    this.onLinkTap,
    this.cellExtensionsBuilder,
    this.isInsideNestedTable = false,
    this.forFullView = false,
    this.nestingDepth = 0,
  });

  @override
  State<FerrousTableWidget> createState() => _FerrousTableWidgetState();
}

class _FerrousTableWidgetState extends State<FerrousTableWidget> {
  late TableIr _ir;

  @override
  void initState() {
    super.initState();
    _ir = _buildNormalizedIr(widget.tableElement);
  }

  @override
  void didUpdateWidget(FerrousTableWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.tableElement, widget.tableElement)) {
      _ir = _buildNormalizedIr(widget.tableElement);
    }
  }

  TableIr _buildNormalizedIr(dom.Element el) {
    if (!el.attributes.containsKey(TableDomNormalizer.roleAttribute)) {
      final wrapper = dom.Element.tag('div');
      final clone = el.clone(true);
      wrapper.append(clone);
      TableDomNormalizer.normalize(wrapper);
      final normalized = wrapper.querySelector('table') ?? clone;
      return TableIrBuilder.fromElement(normalized);
    }
    return TableIrBuilder.fromElement(el);
  }

  TextStyle _bodyTextStyle() {
    final fontSize = (widget.themeConfig.fontSize * 0.88)
        .clamp(11.0, widget.themeConfig.fontSize);
    return TextStyle(
      fontFamily: widget.fontData.fontFamily,
      fontFamilyFallback: widget.fontData.fontFamilyFallback,
      fontWeight: widget.fontData.fontWeight,
      fontSize: fontSize,
      height: 1.32,
      color: widget.tokens.textColor,
    );
  }

  TextStyle _headerTextStyle() {
    final fontSize = (widget.themeConfig.fontSize * 0.88)
        .clamp(11.0, widget.themeConfig.fontSize);
    return TextStyle(
      fontFamily: widget.boldFontData.fontFamily,
      fontFamilyFallback: widget.boldFontData.fontFamilyFallback,
      fontWeight: widget.boldFontData.fontWeight,
      fontSize: fontSize,
      height: 1.32,
      color: widget.tokens.textColor,
    );
  }

  Alignment _combineAlignment(TextAlign? textAlign, Alignment verticalAlign) {
    final y = verticalAlign.y;
    final x = switch (textAlign) {
      TextAlign.center => 0.0,
      TextAlign.right => 1.0,
      _ => -1.0,
    };
    return Alignment(x, y);
  }

  Widget _buildFullViewTable(BuildContext _) {
    return FerrousTableWidget(
      tableElement: widget.tableElement.clone(true),
      themeConfig: widget.themeConfig,
      fontData: widget.fontData,
      boldFontData: widget.boldFontData,
      tokens: widget.tokens,
      linkColor: widget.linkColor,
      onLinkTap: widget.onLinkTap,
      cellExtensionsBuilder: widget.cellExtensionsBuilder,
      isInsideNestedTable: false,
      forFullView: true,
      nestingDepth: 0,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_ir.isEmpty) {
      return const SizedBox.shrink();
    }

    // Safety cap against pathological deeply-nested layout tables.
    if (widget.nestingDepth > FerrousTableExtension.maxNestingDepth) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4.0),
        child: Text(
          widget.tableElement.text.trim(),
          style: _bodyTextStyle(),
        ),
      );
    }

    final effectiveRole =
        widget.isInsideNestedTable ? TableDomNormalizer.roleNested : _ir.role;
    final bodyStyle = _bodyTextStyle();
    final headerStyle = _headerTextStyle();
    final cellPadH = effectiveRole == TableDomNormalizer.roleLayout ? 6.0 : 10.0;
    final cellPadV = effectiveRole == TableDomNormalizer.roleLayout ? 4.0 : 7.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.hasBoundedWidth &&
                constraints.maxWidth.isFinite &&
                constraints.maxWidth > 0
            ? constraints.maxWidth
            : math.max(120.0, MediaQuery.sizeOf(context).width - 32.0);

        final effectiveIr = effectiveRole == _ir.role
            ? _ir
            : TableIr(
                role: effectiveRole,
                isBorderless: _ir.isBorderless,
                isTallTable: _ir.isTallTable,
                captionElement: _ir.captionElement,
                captionText: _ir.captionText,
                rowCount: _ir.rowCount,
                columnCount: _ir.columnCount,
                columnHints: _ir.columnHints,
                rows: _ir.rows,
                allCells: _ir.allCells,
              );

        final metrics = TableColumnSizer.compute(
          ir: effectiveIr,
          availableWidth: availableWidth,
          bodyStyle: bodyStyle,
          headerStyle: headerStyle,
          cellHorizontalPadding: cellPadH,
          cellVerticalPadding: cellPadV,
          borderWidth: widget.tokens.cellBorderWidth,
          includeCardChrome: false,
        );

        final gridWidget = _buildTableGrid(
          ir: effectiveIr,
          metrics: metrics,
          bodyStyle: bodyStyle,
          headerStyle: headerStyle,
          cellPadH: cellPadH,
          cellPadV: cellPadV,
        );

        final hasCaption = effectiveIr.captionText.isNotEmpty;
        final captionedWidget = hasCaption
            ? SizedBox(
                width: metrics.totalTableWidth,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6.0, left: 2.0, right: 2.0),
                      child: Text(
                        effectiveIr.captionText,
                        style: headerStyle.copyWith(
                          fontSize: (headerStyle.fontSize ?? 13.0) * 0.95,
                          color: widget.tokens.secondaryTextColor,
                        ),
                      ),
                    ),
                    gridWidget,
                  ],
                ),
              )
            : gridWidget;

        // Tier 1A: Seamless inline layout table (zero chrome, zero gesture hijack).
        if (effectiveRole == TableDomNormalizer.roleLayout) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 6.0),
            child: captionedWidget,
          );
        }

        // Tier 1B: Subtle callout box (no "Table / Full View" header).
        if (effectiveRole == TableDomNormalizer.roleCallout) {
          return Container(
            margin: const EdgeInsets.symmetric(vertical: 10.0),
            decoration: BoxDecoration(
              color: widget.tokens.cardBackground,
              border: Border.all(
                color: widget.tokens.outerBorderColor,
                width: widget.tokens.outerBorderWidth,
              ),
              borderRadius: BorderRadius.circular(widget.tokens.borderRadius),
            ),
            clipBehavior: Clip.antiAlias,
            child: captionedWidget,
          );
        }

        // Nested tables stay inline inside their parent cell without card chrome.
        if (effectiveRole == TableDomNormalizer.roleNested) {
          return Container(
            margin: const EdgeInsets.symmetric(vertical: 4.0),
            child: captionedWidget,
          );
        }

        final dimensionsLabel = '${effectiveIr.columnCount} × ${effectiveIr.rowCount}';
        final title = hasCaption ? effectiveIr.captionText : 'Table';

        // Full View renders the table cleanly without nested viewer chrome.
        if (widget.forFullView) {
          return Container(
            color: widget.tokens.cardBackground,
            child: captionedWidget,
          );
        }

        // Tier 2 (Fit-to-Width): clean bordered table filling 100% width with a
        // subtle, non-intrusive Full View affordance (never hijacks horizontal drags).
        if (!metrics.isScrollable) {
          final tier2Body = Container(
            margin: const EdgeInsets.symmetric(vertical: 12.0),
            decoration: BoxDecoration(
              color: widget.tokens.cardBackground,
              borderRadius: BorderRadius.circular(widget.tokens.borderRadius),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasCaption || effectiveIr.rowCount >= 4 || effectiveIr.columnCount >= 3)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4.0, left: 2.0, right: 2.0),
                    child: Row(
                      children: [
                        Expanded(
                          child: hasCaption
                              ? Text(
                                  effectiveIr.captionText,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: headerStyle.copyWith(
                                    fontSize: (headerStyle.fontSize ?? 13.0) * 0.95,
                                    color: widget.tokens.secondaryTextColor,
                                  ),
                                )
                              : const SizedBox.shrink(),
                        ),
                        Semantics(
                          button: true,
                          label: 'Full View',
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => openTableFullScreenViewer(
                              context: context,
                              tokens: widget.tokens,
                              title: title,
                              naturalTableWidth: metrics.totalTableWidth,
                              fullViewBuilder: _buildFullViewTable,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8.0,
                                vertical: 6.0,
                              ),
                              child: Icon(
                                Icons.open_in_full_rounded,
                                size: 13,
                                color: widget.tokens.secondaryTextColor,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                gridWidget,
              ],
            ),
          );
          if (effectiveIr.isTallTable) {
            var maxTallH = (MediaQuery.sizeOf(context).height * 0.72).clamp(240.0, 900.0);
            if (constraints.hasBoundedHeight &&
                constraints.maxHeight.isFinite &&
                constraints.maxHeight > 120.0) {
              maxTallH = math.min(maxTallH, constraints.maxHeight - 24.0);
            }
            return ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxTallH),
              child: SingleChildScrollView(child: tier2Body),
            );
          }
          return tier2Body;
        }

        // Tier 3 (Wide Scrollable Data Table): wrap inside HtmlTableViewer.
        // Pass gridWidget directly because HtmlTableViewer's header already displays title/caption.
        final double tier3MaxH = () {
          var h = (MediaQuery.sizeOf(context).height * 0.70).clamp(220.0, 880.0);
          if (constraints.hasBoundedHeight &&
              constraints.maxHeight.isFinite &&
              constraints.maxHeight > 120.0) {
            h = math.min(h, math.max(120.0, constraints.maxHeight - 84.0));
          }
          return h;
        }();
        final tier3Child = effectiveIr.isTallTable
            ? ConstrainedBox(
                constraints: BoxConstraints(maxHeight: tier3MaxH),
                child: SingleChildScrollView(child: gridWidget),
              )
            : gridWidget;
        return HtmlTableViewer(
          tokens: widget.tokens,
          title: title,
          dimensionsLabel: dimensionsLabel,
          naturalTableWidth: metrics.totalTableWidth,
          fullViewBuilder: _buildFullViewTable,
          child: tier3Child,
        );
      },
    );
  }

  Widget _buildTableGrid({
    required TableIr ir,
    required TableLayoutMetrics metrics,
    required TextStyle bodyStyle,
    required TextStyle headerStyle,
    required double cellPadH,
    required double cellPadV,
  }) {
    final borderW = metrics.borderWidth;

    final nestedExtensions = <HtmlExtension>[
      if (widget.cellExtensionsBuilder != null)
        ...widget.cellExtensionsBuilder!(
          isNested: true,
          forFullView: widget.forFullView,
        ),
      if (widget.nestingDepth < FerrousTableExtension.maxNestingDepth)
        FerrousTableExtension(
          themeConfig: widget.themeConfig,
          fontData: widget.fontData,
          boldFontData: widget.boldFontData,
          tokens: widget.tokens,
          linkColor: widget.linkColor,
          onLinkTap: widget.onLinkTap,
          cellExtensionsBuilder: widget.cellExtensionsBuilder,
          isInsideNestedTable: true,
          forFullView: widget.forFullView,
          nestingDepth: widget.nestingDepth + 1,
        ),
    ];

    final minRowH = math.max(
      24.0,
      (bodyStyle.fontSize ?? 14.0) * (bodyStyle.height ?? 1.32) + cellPadV * 2.0,
    );

    final children = <Widget>[];
    for (final cell in ir.allCells) {
      final alignment = _combineAlignment(cell.textAlign, cell.verticalAlign);
      children.add(
        _FerrousTableCellSlot(
          rowIndex: cell.rowIndex,
          colIndex: cell.colIndex,
          rowSpan: cell.rowSpan,
          colSpan: cell.colSpan,
          fill: _resolveCellFill(ir, cell),
          isHeader: cell.isHeader,
          alignment: alignment,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: cellPadH,
              vertical: cellPadV,
            ),
            child: _buildCellContent(
              cell: cell,
              style: cell.isHeader ? headerStyle : bodyStyle,
              extensions: nestedExtensions,
            ),
          ),
        ),
      );
    }

    return _FerrousTableGrid(
      colWidths: metrics.colWidths,
      rowCount: ir.rowCount,
      minRowHeight: minRowH,
      borderWidth: borderW,
      outerBorderWidth: ir.isBorderless ? 0.0 : widget.tokens.outerBorderWidth,
      cellBorderColor: widget.tokens.cellBorderColor,
      outerBorderColor: widget.tokens.outerBorderColor,
      headerRuleColor: widget.tokens.outerBorderColor,
      drawBorders: !ir.isBorderless,
      headerBottomRow: _computeHeaderBottomRow(ir),
      children: children,
    );
  }

  int _computeHeaderBottomRow(TableIr ir) {
    var last = -1;
    for (final row in ir.rows) {
      if (row.section == TableSectionKind.thead) {
        last = row.rowIndex;
      }
    }
    return last;
  }

  Color? _resolveCellFill(TableIr ir, TableIrCell cell) {
    if (ir.isLayout) return null;
    if (cell.isHeader) return widget.tokens.headerBackground;
    // Strip legacy publisher bgcolor in E-Ink mode for crisp monochrome paper.
    if (!widget.tokens.isEInk && cell.backgroundColor != null) {
      return cell.backgroundColor;
    }
    if (ir.isData &&
        ir.rowCount >= 4 &&
        widget.tokens.zebraBackground != null &&
        cell.rowIndex.isOdd) {
      return widget.tokens.zebraBackground;
    }
    return null;
  }

  Widget _buildCellContent({
    required TableIrCell cell,
    required TextStyle style,
    required List<HtmlExtension> extensions,
  }) {
    final textAlign = cell.textAlign ?? TextAlign.left;
    final hasRichMarkup = cell.element.children.isNotEmpty;

    if (!hasRichMarkup) {
      final text = cell.element.text.trim();
      if (text.isEmpty) return const SizedBox.shrink();
      return SizedBox(
        width: double.infinity,
        child: Text(
          text,
          style: style,
          textAlign: textAlign,
        ),
      );
    }

    final cellStyles = <String, Style>{
      'html': Style(margin: Margins.zero, padding: HtmlPaddings.zero),
      'body': Style(
        margin: Margins.zero,
        padding: HtmlPaddings.zero,
        fontFamily: style.fontFamily,
        fontFamilyFallback: style.fontFamilyFallback,
        fontWeight: style.fontWeight,
        fontSize: FontSize(style.fontSize ?? 13.0),
        lineHeight: LineHeight(style.height ?? 1.32),
        color: widget.tokens.textColor,
        textAlign: textAlign,
        backgroundColor: widget.tokens.isEInk ? Colors.transparent : null,
      ),
      'p': Style(
        margin: Margins.only(top: 0, bottom: cell.hasMultiBlock ? 4.0 : 0.0),
        padding: HtmlPaddings.zero,
        textAlign: textAlign,
        color: widget.tokens.textColor,
        backgroundColor: widget.tokens.isEInk ? Colors.transparent : null,
      ),
      'div': Style(
        margin: Margins.zero,
        padding: HtmlPaddings.zero,
        textAlign: textAlign,
        color: widget.tokens.textColor,
        backgroundColor: widget.tokens.isEInk ? Colors.transparent : null,
      ),
      'b': Style(
        fontFamily: widget.boldFontData.fontFamily,
        fontFamilyFallback: widget.boldFontData.fontFamilyFallback,
        fontWeight: widget.boldFontData.fontWeight,
      ),
      'strong': Style(
        fontFamily: widget.boldFontData.fontFamily,
        fontFamilyFallback: widget.boldFontData.fontFamilyFallback,
        fontWeight: widget.boldFontData.fontWeight,
      ),
      'a': Style(color: widget.linkColor),
      'span': Style(
        color: widget.tokens.textColor,
        backgroundColor: widget.tokens.isEInk ? Colors.transparent : null,
      ),
      'img': Style(
        width: Width(100, Unit.percent),
        height: Height.auto(),
        margin: Margins.zero,
        display: Display.block,
      ),
      'image': Style(
        width: Width(100, Unit.percent),
        height: Height.auto(),
        margin: Margins.zero,
        display: Display.block,
      ),
      'svg': Style(
        width: Width(100, Unit.percent),
        height: Height.auto(),
        margin: Margins.zero,
        display: Display.block,
      ),
      'tts-highlight': Style(
        backgroundColor: Colors.transparent,
        margin: Margins.zero,
        padding: HtmlPaddings.zero,
      ),
    };

    return Html(
      data: '<body>${cell.innerHtml}</body>',
      shrinkWrap: true,
      extensions: extensions,
      onLinkTap: widget.onLinkTap,
      style: cellStyles,
    );
  }
}

class _TableCellParentData extends ContainerBoxParentData<RenderBox> {
  int rowIndex = 0;
  int colIndex = 0;
  int rowSpan = 1;
  int colSpan = 1;
  Color? fill;
  bool isHeader = false;
  Alignment alignment = Alignment.topLeft;
  Rect cellRect = Rect.zero;
}

class _FerrousTableCellSlot extends ParentDataWidget<_TableCellParentData> {
  final int rowIndex;
  final int colIndex;
  final int rowSpan;
  final int colSpan;
  final Color? fill;
  final bool isHeader;
  final Alignment alignment;

  const _FerrousTableCellSlot({
    required this.rowIndex,
    required this.colIndex,
    required this.rowSpan,
    required this.colSpan,
    required this.fill,
    required this.isHeader,
    required this.alignment,
    required super.child,
  });

  @override
  void applyParentData(RenderObject renderObject) {
    final parentData = renderObject.parentData! as _TableCellParentData;
    var needsLayout = false;
    var needsPaint = false;

    if (parentData.rowIndex != rowIndex) {
      parentData.rowIndex = rowIndex;
      needsLayout = true;
    }
    if (parentData.colIndex != colIndex) {
      parentData.colIndex = colIndex;
      needsLayout = true;
    }
    if (parentData.rowSpan != rowSpan) {
      parentData.rowSpan = rowSpan;
      needsLayout = true;
    }
    if (parentData.colSpan != colSpan) {
      parentData.colSpan = colSpan;
      needsLayout = true;
    }
    if (parentData.alignment != alignment) {
      parentData.alignment = alignment;
      needsLayout = true;
    }
    if (parentData.fill != fill) {
      parentData.fill = fill;
      needsPaint = true;
    }
    if (parentData.isHeader != isHeader) {
      parentData.isHeader = isHeader;
      needsPaint = true;
    }

    final parent = renderObject.parent;
    if (parent is RenderObject) {
      if (needsLayout) parent.markNeedsLayout();
      if (needsPaint) parent.markNeedsPaint();
    }
  }

  @override
  Type get debugTypicalAncestorWidgetClass => _FerrousTableGrid;
}

class _FerrousTableGrid extends MultiChildRenderObjectWidget {
  final List<double> colWidths;
  final int rowCount;
  final double minRowHeight;
  final double borderWidth;
  final double outerBorderWidth;
  final Color cellBorderColor;
  final Color outerBorderColor;
  final Color headerRuleColor;
  final bool drawBorders;
  final int headerBottomRow;

  const _FerrousTableGrid({
    required this.colWidths,
    required this.rowCount,
    required this.minRowHeight,
    required this.borderWidth,
    required this.outerBorderWidth,
    required this.cellBorderColor,
    required this.outerBorderColor,
    required this.headerRuleColor,
    required this.drawBorders,
    required this.headerBottomRow,
    required super.children,
  });

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderFerrousTableGrid(
      colWidths: colWidths,
      rowCount: rowCount,
      minRowHeight: minRowHeight,
      borderWidth: borderWidth,
      outerBorderWidth: outerBorderWidth,
      cellBorderColor: cellBorderColor,
      outerBorderColor: outerBorderColor,
      headerRuleColor: headerRuleColor,
      drawBorders: drawBorders,
      headerBottomRow: headerBottomRow,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFerrousTableGrid renderObject,
  ) {
    renderObject
      ..colWidths = colWidths
      ..rowCount = rowCount
      ..minRowHeight = minRowHeight
      ..borderWidth = borderWidth
      ..outerBorderWidth = outerBorderWidth
      ..cellBorderColor = cellBorderColor
      ..outerBorderColor = outerBorderColor
      ..headerRuleColor = headerRuleColor
      ..drawBorders = drawBorders
      ..headerBottomRow = headerBottomRow;
  }
}

class _RenderFerrousTableGrid extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _TableCellParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _TableCellParentData> {
  _RenderFerrousTableGrid({
    required List<double> colWidths,
    required int rowCount,
    required double minRowHeight,
    required double borderWidth,
    required double outerBorderWidth,
    required Color cellBorderColor,
    required Color outerBorderColor,
    required Color headerRuleColor,
    required bool drawBorders,
    required int headerBottomRow,
  })  : _colWidths = colWidths,
        _rowCount = rowCount,
        _minRowHeight = minRowHeight,
        _borderWidth = borderWidth,
        _outerBorderWidth = outerBorderWidth,
        _cellBorderColor = cellBorderColor,
        _outerBorderColor = outerBorderColor,
        _headerRuleColor = headerRuleColor,
        _drawBorders = drawBorders,
        _headerBottomRow = headerBottomRow;

  List<double> _colWidths;
  set colWidths(List<double> value) {
    if (_listEquals(_colWidths, value)) return;
    _colWidths = value;
    markNeedsLayout();
  }

  int _rowCount;
  set rowCount(int value) {
    if (_rowCount == value) return;
    _rowCount = value;
    markNeedsLayout();
  }

  double _minRowHeight;
  set minRowHeight(double value) {
    if (_minRowHeight == value) return;
    _minRowHeight = value;
    markNeedsLayout();
  }

  double _borderWidth;
  set borderWidth(double value) {
    if (_borderWidth == value) return;
    _borderWidth = value;
    markNeedsLayout();
  }

  double _outerBorderWidth;
  set outerBorderWidth(double value) {
    if (_outerBorderWidth == value) return;
    _outerBorderWidth = value;
    markNeedsPaint();
  }

  Color _cellBorderColor;
  set cellBorderColor(Color value) {
    if (_cellBorderColor == value) return;
    _cellBorderColor = value;
    markNeedsPaint();
  }

  Color _outerBorderColor;
  set outerBorderColor(Color value) {
    if (_outerBorderColor == value) return;
    _outerBorderColor = value;
    markNeedsPaint();
  }

  Color _headerRuleColor;
  set headerRuleColor(Color value) {
    if (_headerRuleColor == value) return;
    _headerRuleColor = value;
    markNeedsPaint();
  }

  bool _drawBorders;
  set drawBorders(bool value) {
    if (_drawBorders == value) return;
    _drawBorders = value;
    markNeedsPaint();
  }

  int _headerBottomRow;
  set headerBottomRow(int value) {
    if (_headerBottomRow == value) return;
    _headerBottomRow = value;
    markNeedsPaint();
  }

  static bool _listEquals(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if ((a[i] - b[i]).abs() > 0.01) return false;
    }
    return true;
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _TableCellParentData) {
      child.parentData = _TableCellParentData();
    }
  }

  @override
  void performLayout() {
    final cols = _colWidths.length;
    final rows = _rowCount;
    if (cols == 0 || rows == 0) {
      size = constraints.constrain(Size.zero);
      return;
    }

    final bw = _borderWidth;
    final colOffsets = List<double>.filled(cols, bw);
    for (var c = 1; c < cols; c++) {
      colOffsets[c] = colOffsets[c - 1] + _colWidths[c - 1] + bw;
    }
    final totalW = _colWidths.fold(0.0, (a, b) => a + b) + bw * (cols + 1);

    double cellWidthFor(_TableCellParentData pd) {
      final start = pd.colIndex.clamp(0, cols - 1);
      final end = math.min(cols, start + math.max(1, pd.colSpan));
      var w = 0.0;
      for (var c = start; c < end; c++) {
        w += _colWidths[c];
      }
      return w + math.max(0, end - start - 1) * bw;
    }

    // Pass 1: Measure every cell's real intrinsic height at its resolved width.
    final rowHeights = List<double>.filled(rows, _minRowHeight);
    final spanningCells = <RenderBox>[];

    RenderBox? child = firstChild;
    while (child != null) {
      final pd = child.parentData! as _TableCellParentData;
      final cellW = math.max(0.0, cellWidthFor(pd));
      child.layout(BoxConstraints.tightFor(width: cellW), parentUsesSize: true);

      if (pd.rowSpan <= 1) {
        final r = pd.rowIndex.clamp(0, rows - 1);
        if (child.size.height > rowHeights[r]) {
          rowHeights[r] = child.size.height;
        }
      } else {
        spanningCells.add(child);
      }
      child = pd.nextSibling;
    }

    // Pass 2: Distribute any height deficit from rowspan > 1 cells.
    for (final spanChild in spanningCells) {
      final pd = spanChild.parentData! as _TableCellParentData;
      final start = pd.rowIndex.clamp(0, rows - 1);
      final end = math.min(rows, start + pd.rowSpan);
      if (end <= start) continue;
      final internalBorders = math.max(0, end - start - 1) * bw;
      final current =
          rowHeights.sublist(start, end).fold(0.0, (a, b) => a + b) +
              internalBorders;
      if (spanChild.size.height > current) {
        final deficit = (spanChild.size.height - current) / (end - start);
        for (var r = start; r < end; r++) {
          rowHeights[r] += deficit;
        }
      }
    }

    // Pass 3: Compute final row offsets, cell rects, and aligned child positions.
    final rowOffsets = List<double>.filled(rows, bw);
    for (var r = 1; r < rows; r++) {
      rowOffsets[r] = rowOffsets[r - 1] + rowHeights[r - 1] + bw;
    }
    final totalH = rowHeights.fold(0.0, (a, b) => a + b) + bw * (rows + 1);

    child = firstChild;
    while (child != null) {
      final pd = child.parentData! as _TableCellParentData;
      final startCol = pd.colIndex.clamp(0, cols - 1);
      final startRow = pd.rowIndex.clamp(0, rows - 1);
      final endRow = math.min(rows, startRow + math.max(1, pd.rowSpan));

      final x = colOffsets[startCol];
      final y = rowOffsets[startRow];
      final w = cellWidthFor(pd);
      var h = 0.0;
      for (var r = startRow; r < endRow; r++) {
        h += rowHeights[r];
      }
      h += math.max(0, endRow - startRow - 1) * bw;

      pd.cellRect = Rect.fromLTWH(x, y, w, h);
      final alignedRect = pd.alignment.inscribe(child.size, pd.cellRect);
      pd.offset = alignedRect.topLeft;
      child = pd.nextSibling;
    }

    size = constraints.constrain(Size(totalW, totalH));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final canvas = context.canvas;

    // 1. Cell fills.
    final fillPaint = Paint()..style = PaintingStyle.fill;
    RenderBox? child = firstChild;
    while (child != null) {
      final pd = child.parentData! as _TableCellParentData;
      final fill = pd.fill;
      if (fill != null) {
        fillPaint.color = fill;
        canvas.drawRect(pd.cellRect.shift(offset), fillPaint);
      }
      child = pd.nextSibling;
    }

    // 2. Cell content.
    defaultPaint(context, offset);

    // 3. Borders, outer frame, and <thead> divider rule.
    if (!_drawBorders || _borderWidth <= 0) return;

    final cellStroke = Paint()
      ..style = PaintingStyle.stroke
      ..color = _cellBorderColor
      ..strokeWidth = _borderWidth;

    double? headerBottomY;
    child = firstChild;
    while (child != null) {
      final pd = child.parentData! as _TableCellParentData;
      final rect = pd.cellRect.shift(offset).inflate(_borderWidth * 0.5);
      canvas.drawRect(rect, cellStroke);
      if (pd.rowIndex == _headerBottomRow && pd.isHeader) {
        headerBottomY = math.max(headerBottomY ?? 0.0, pd.cellRect.bottom);
      }
      child = pd.nextSibling;
    }

    if (_outerBorderWidth > 0) {
      final outerStroke = Paint()
        ..style = PaintingStyle.stroke
        ..color = _outerBorderColor
        ..strokeWidth = _outerBorderWidth;
      canvas.drawRect(
        Rect.fromLTWH(
          offset.dx + _outerBorderWidth * 0.5,
          offset.dy + _outerBorderWidth * 0.5,
          math.max(0.0, size.width - _outerBorderWidth),
          math.max(0.0, size.height - _outerBorderWidth),
        ),
        outerStroke,
      );
    }

    if (headerBottomY != null) {
      final headerStroke = Paint()
        ..style = PaintingStyle.stroke
        ..color = _headerRuleColor
        ..strokeWidth = math.max(_borderWidth, _outerBorderWidth);
      final y = offset.dy + headerBottomY + _borderWidth * 0.5;
      canvas.drawLine(
        Offset(offset.dx, y),
        Offset(offset.dx + size.width, y),
        headerStroke,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}
