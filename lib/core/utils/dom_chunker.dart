import 'dart:convert';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:ferrous/core/utils/dom_text_utils.dart';
import 'package:ferrous/core/utils/xml_html_normalizer.dart';

class DomChunkResult {
  final List<String> chunks;
  final List<int> chunkStartOffsets;
  final String plainText;

  const DomChunkResult({
    required this.chunks,
    required this.chunkStartOffsets,
    this.plainText = '',
  });
}

/// Slices large HTML documents into valid, standalone HTML chunks of ~18 paragraphs,
/// unwrapping oversized wrapper divs while preserving ancestor CSS classes,
/// anchor IDs, and keeping headings attached to subsequent paragraphs.
class DomChunker {
  static const int targetBlocksPerChunk = 18;
  static const int maxSingleNodeHtmlLength = 8000;

  static DomChunkResult split(
    String fullHtml, {
    int minSplitLength = 15000,
  }) {
    final normalized = XmlHtmlNormalizer.normalizeXmlSelfClosingTags(fullHtml);
    if (normalized.length < minSplitLength) {
      return DomChunkResult(
        chunks: [normalized],
        chunkStartOffsets: [0],
      );
    }

    final document = html_parser.parse(normalized);
    final body = document.body;
    if (body == null) {
      return DomChunkResult(
        chunks: [fullHtml],
        chunkStartOffsets: [0],
      );
    }

    final headHtml = document.head?.outerHtml ?? '<head><meta charset="utf-8"></head>';
    final bodyAttrs = _serializeAttributes(body, stripId: false);

    return splitDocument(
      document,
      headContent: headHtml,
      bodyAttrs: bodyAttrs,
      minSplitLength: minSplitLength,
      fallbackFullHtml: fullHtml,
      alreadyAboveMinLength: true,
    );
  }

  /// Single-DOM-pass chunking + plain-text extraction over an already-parsed
  /// [dom.Document], eliminating the second `html_parser.parse()` pass.
  static DomChunkResult splitDocument(
    dom.Document doc, {
    required String headContent,
    String bodyAttrs = '',
    int targetBlocksPerChunk = DomChunker.targetBlocksPerChunk,
    int minSplitLength = 15000,
    String? fallbackFullHtml,
    bool alreadyAboveMinLength = false,
  }) {
    final body = doc.body ?? doc.documentElement;
    if (body == null) {
      final fb = fallbackFullHtml ?? '';
      return DomChunkResult(
        chunks: [fb],
        chunkStartOffsets: const [0],
        plainText: '',
      );
    }

    final normalizedBodyAttrs = bodyAttrs.isNotEmpty
        ? (bodyAttrs.startsWith(' ') ? bodyAttrs : ' $bodyAttrs')
        : _serializeAttributes(body, stripId: false);

    if (!alreadyAboveMinLength) {
      final bodyHtml = body.innerHtml;
      final fullDoc =
          fallbackFullHtml ?? '<!DOCTYPE html><html>$headContent<body$normalizedBodyAttrs>$bodyHtml</body></html>';
      if (fullDoc.length < minSplitLength) {
        final plainText = DomTextUtils.extractPlainText(body);
        return DomChunkResult(
          chunks: [fullDoc],
          chunkStartOffsets: const [0],
          plainText: plainText,
        );
      }
    }

    final chunks = <String>[];
    final chunkOffsets = <int>[];
    final currentBuffer = StringBuffer();
    final plainTextBuffer = StringBuffer();
    int currentBlockCount = 0;
    int currentChunkTextLen = 0;
    int runningTextOffset = 0;
    bool hasEmittedContentInChunk = false;

    void accountNonEmittedLength(int len) {
      if (len <= 0) return;
      if (!hasEmittedContentInChunk) {
        runningTextOffset += len;
      } else {
        currentChunkTextLen += len;
      }
    }

    void flushChunk() {
      if (currentBuffer.isEmpty) return;
      chunks.add(
        '<!DOCTYPE html><html>$headContent<body$normalizedBodyAttrs>${currentBuffer.toString()}</body></html>',
      );
      chunkOffsets.add(runningTextOffset);
      runningTextOffset += currentChunkTextLen;
      currentBuffer.clear();
      currentBlockCount = 0;
      currentChunkTextLen = 0;
      hasEmittedContentInChunk = false;
    }

    void processNodes(List<dom.Node> nodes, List<dom.Element> ancestorWrappers) {
      for (final node in nodes) {
        if (node is dom.Element) {
          final tag = node.localName?.toLowerCase() ?? '';
          final isWrapper = (tag == 'div' || tag == 'section' || tag == 'article') &&
              node.children.length > 1 &&
              node.outerHtml.length > maxSingleNodeHtmlLength;

          if (isWrapper) {
            // Guardrail 1: Preserve anchor ID before unwrapping so target jumps do not break
            final id = (node.attributes['id'] ?? '').trim();
            if (id.isNotEmpty) {
              final escapedId = const HtmlEscape(HtmlEscapeMode.attribute).convert(id);
              currentBuffer.write('<span id="$escapedId"></span>');
            }
            processNodes(node.nodes, [...ancestorWrappers, node]);
            // Account for the closing block separator '\n' emitted by DomTextUtils.extractPlainText
            if (DomTextUtils.isBlockTag(tag)) {
              plainTextBuffer.write('\n');
              accountNonEmittedLength(1);
            }
            continue;
          }

          currentBuffer.write(_wrapWithAncestors(node.outerHtml, ancestorWrappers));
          hasEmittedContentInChunk = true;

          // Track exact plain-text length (stripping soft hyphens & matching block '\n')
          final nodePlain = DomTextUtils.extractPlainText(node);
          plainTextBuffer.write(nodePlain);
          currentChunkTextLen += nodePlain.length;

          final isHeading = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'}.contains(tag);
          final isBlock = {'p', 'div', 'blockquote', 'ul', 'ol', 'pre', 'table'}.contains(tag);

          // Never flush immediately after a heading so headings stay attached to their next paragraph
          if (isBlock && !isHeading) {
            currentBlockCount++;
            if (currentBlockCount >= targetBlocksPerChunk) {
              flushChunk();
            }
          }
        } else if (node is dom.Text) {
          final nodePlain = DomTextUtils.extractPlainText(node);
          plainTextBuffer.write(nodePlain);
          final nodePlainLen = nodePlain.length;
          if (node.text.trim().isNotEmpty) {
            final escaped = const HtmlEscape().convert(node.text);
            currentBuffer.write(_wrapWithAncestors(escaped, ancestorWrappers));
            hasEmittedContentInChunk = true;
            currentChunkTextLen += nodePlainLen;
          } else {
            accountNonEmittedLength(nodePlainLen);
          }
        } else {
          // Non-element, non-text nodes (e.g. comments) produce no plain text.
          final nodePlain = DomTextUtils.extractPlainText(node);
          if (nodePlain.isNotEmpty) {
            plainTextBuffer.write(nodePlain);
            accountNonEmittedLength(nodePlain.length);
          }
        }
      }
    }

    processNodes(body.nodes, const []);
    flushChunk();

    final plainText = plainTextBuffer.toString();

    assert(
      runningTextOffset == plainText.length,
      'DomChunker offset drift detected: runningTextOffset=$runningTextOffset '
      '!= plainText.length=${plainText.length}',
    );

    final fallback = fallbackFullHtml ??
        '<!DOCTYPE html><html>$headContent<body$normalizedBodyAttrs>${body.innerHtml}</body></html>';

    return DomChunkResult(
      chunks: chunks.isNotEmpty ? chunks : [fallback],
      chunkStartOffsets: chunkOffsets.isNotEmpty ? chunkOffsets : const [0],
      plainText: plainText,
    );
  }

  static String _wrapWithAncestors(String innerHtml, List<dom.Element> ancestors) {
    if (ancestors.isEmpty) return innerHtml;
    final openTags = StringBuffer();
    final closeTags = StringBuffer();
    for (final el in ancestors) {
      final tag = el.localName ?? 'div';
      // Strip 'id' on cloned wrappers to avoid duplicate IDs across chunks
      openTags.write('<$tag${_serializeAttributes(el, stripId: true)}>');
    }
    for (final el in ancestors.reversed) {
      closeTags.write('</${el.localName ?? 'div'}>');
    }
    return '$openTags$innerHtml$closeTags';
  }

  static String _serializeAttributes(dom.Element el, {required bool stripId}) {
    if (el.attributes.isEmpty) return '';
    final parts = <String>[];
    el.attributes.forEach((key, value) {
      if (stripId && key.toString().toLowerCase() == 'id') return;
      final escapedVal = const HtmlEscape(HtmlEscapeMode.attribute).convert(value);
      parts.add('$key="$escapedVal"');
    });
    return parts.isEmpty ? '' : ' ${parts.join(' ')}';
  }
}
