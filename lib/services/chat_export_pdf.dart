import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:highlight/highlight.dart' as syntax;
import 'package:markdown/markdown.dart' as md;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../content/rich_flowchart.dart';
import '../content/rich_reply.dart';

const chatDocumentFontAsset = 'assets/pdf/document-sans.ttf';

class ChatPdfTurn {
  const ChatPdfTurn({
    required this.label,
    required this.body,
    this.attachments = const [],
    this.references = const [],
    this.images = const [],
  });

  final String label, body;
  final List<String> attachments, references;
  final List<({String label, Uint8List bytes})> images;
}

Future<Uint8List> buildChatDocumentPdf({
  required String title,
  required List<ChatPdfTurn> turns,
  required PdfColor accent,
  AssetBundle? bundle,
}) async {
  final documentFont = await (bundle ?? rootBundle).load(chatDocumentFontAsset);
  final font = pw.Font.ttf(documentFont);
  final document = pw.Document(title: title, creator: 'GlassSeek');
  final sheet = _DocumentLayout(font, accent);
  final blocks = sheet.build(title, turns);
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(46, 40, 46, 44),
      theme: pw.ThemeData.withFont(
        base: font,
        bold: font,
        italic: font,
        boldItalic: font,
      ),
      // Long conversations can exceed the package's debug default of 20.
      // All content blocks below are individually bounded to fit a page.
      maxPages: math.max(32, blocks.length + 8),
      build: (_) => blocks,
      footer: (context) => pw.Container(
        padding: const pw.EdgeInsets.only(top: 8),
        decoration: const pw.BoxDecoration(
          border: pw.Border(
            top: pw.BorderSide(color: PdfColors.grey300, width: .5),
          ),
        ),
        child: pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text('GLASSSEEK', style: sheet.footer),
            pw.Text(
              '${context.pageNumber} / ${context.pagesCount}',
              style: sheet.footer,
            ),
          ],
        ),
      ),
    ),
  );
  return document.save();
}

class _DocumentLayout {
  _DocumentLayout(pw.Font font, PdfColor accent)
    : accent = PdfColor(
        // A theme's light-on-dark accent must stay readable on paper.
        accent.red * .65,
        accent.green * .65,
        accent.blue * .65,
      ),
      text = pw.TextStyle(
        font: font,
        fontSize: 10.75,
        color: PdfColors.grey900,
        lineSpacing: 3.2,
      ),
      footer = pw.TextStyle(
        font: font,
        fontSize: 8,
        color: PdfColors.grey700,
        letterSpacing: .5,
      );

  final PdfColor accent;
  final pw.TextStyle text, footer;

  List<pw.Widget> build(String title, List<ChatPdfTurn> turns) => [
    _text(
      'GLASSSEEK  /  对话',
      text.copyWith(color: accent, fontSize: 9.25, letterSpacing: 1.1),
    ),
    for (final chunk in _bounded(title, limit: 160))
      _text(chunk, text.copyWith(fontSize: 24), after: 11),
    pw.Divider(color: PdfColors.grey300, thickness: .6),
    for (final turn in turns) ...[
      pw.SizedBox(height: 10),
      _text(turn.label, text.copyWith(color: accent, fontSize: 13.5), after: 6),
      if (turn.attachments.isNotEmpty)
        for (final chunk in _bounded('附件：${turn.attachments.join('、')}'))
          _text(chunk, text.copyWith(fontSize: 9.25, color: PdfColors.grey700)),
      for (final image in turn.images)
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 8),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Image(
                pw.MemoryImage(image.bytes),
                width: 310,
                height: 220,
                fit: pw.BoxFit.contain,
              ),
              _text(image.label, footer),
            ],
          ),
        ),
      for (final item in splitRichReply(turn.body)) ..._part(item),
      if (turn.references.isNotEmpty)
        _text('引用', text.copyWith(color: accent, fontSize: 9.5), after: 4),
      for (final reference in turn.references)
        for (final chunk in _bounded(reference))
          _text(
            chunk,
            text.copyWith(fontSize: 9, color: PdfColors.grey700),
            after: 3,
          ),
    ],
  ];

  Iterable<pw.Widget> _part(ReplyPart item) sync* {
    switch (item.kind) {
      case ReplyPartKind.markdown:
      case ReplyPartKind.table:
        final doc = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored);
        for (final node in doc.parse(item.text)) {
          yield* _node(node);
        }
      case ReplyPartKind.code:
        final svg = item.language == 'mermaid'
            ? mermaidFlowchartSvg(item.text)
            : null;
        if (svg != null) {
          try {
            yield pw.Padding(
              padding: const pw.EdgeInsets.only(top: 4, bottom: 7),
              child: pw.SizedBox(
                height: 210,
                child: pw.SvgImage(
                  svg: svg,
                  fit: pw.BoxFit.contain,
                  customFontLookup: (_, __, ___) => text.font!,
                ),
              ),
            );
          } catch (_) {
            // Preserve the searchable source representation below.
          }
        }
        yield* _code(item.text, item.language);
      case ReplyPartKind.equation:
        for (final chunk in _bounded(item.text)) {
          yield _box(
            _text(
              chunk,
              text.copyWith(fontSize: 11.25, color: accent),
              after: 0,
            ),
          );
        }
      case ReplyPartKind.literal:
        for (final chunk in _bounded(item.text)) {
          yield _text(chunk, text);
        }
    }
  }

  Iterable<pw.Widget> _node(md.Node node, {int depth = 0}) sync* {
    if (node is! md.Element || depth >= 8) {
      for (final chunk in _bounded(node.textContent)) {
        yield _text(chunk, text);
      }
      return;
    }
    if (const {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'}.contains(node.tag)) {
      for (final chunk in _bounded(node.textContent, limit: 250)) {
        yield _text(
          chunk,
          text.copyWith(fontSize: node.tag == 'h1' ? 17 : 14, color: accent),
          after: 7,
        );
      }
    } else if (node.tag == 'table') {
      for (final group
          in node.children?.whereType<md.Element>() ?? const <md.Element>[]) {
        for (final row
            in group.children?.whereType<md.Element>() ??
                const <md.Element>[]) {
          final cells =
              row.children?.whereType<md.Element>().map(_plain).toList() ?? [];
          if (cells.isEmpty) continue;
          if (cells.length <= 7 &&
              cells.every((cell) => cell.runes.length <= 120)) {
            yield pw.Container(
              decoration: pw.BoxDecoration(
                color: group.tag == 'thead'
                    ? PdfColors.grey100
                    : PdfColors.white,
                border: const pw.Border(
                  bottom: pw.BorderSide(color: PdfColors.grey300, width: .5),
                ),
              ),
              padding: const pw.EdgeInsets.symmetric(vertical: 4),
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  for (final cell in cells)
                    pw.Expanded(
                      child: pw.Padding(
                        padding: const pw.EdgeInsets.symmetric(horizontal: 5),
                        child: pw.Text(
                          cell,
                          style: text.copyWith(
                            fontSize: 9.25,
                            color: group.tag == 'thead' ? accent : text.color,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          } else {
            for (final chunk in _bounded(cells.join('  |  '))) {
              yield _text(chunk, text);
            }
          }
        }
      }
      yield pw.SizedBox(height: 8);
    } else if (node.tag == 'ul' || node.tag == 'ol') {
      var index = int.tryParse(node.attributes['start'] ?? '') ?? 1;
      for (final entry in node.children ?? const <md.Node>[]) {
        final marker = node.tag == 'ul' ? '•  ' : '${index++}.  ';
        for (final chunk in _bounded('$marker${_plain(entry)}')) {
          yield _text(chunk, text, after: 4);
        }
      }
    } else if (node.tag == 'pre') {
      yield* _code(node.textContent, '');
    } else if (node.tag == 'hr') {
      yield pw.Divider(color: PdfColors.grey300, thickness: .5);
    } else {
      for (final chunk in _bounded(_plain(node))) {
        yield _text(chunk, text);
      }
    }
  }

  String _plain(md.Node node) {
    if (node is! md.Element) return node.textContent;
    if (node.tag == 'br') return '\n';
    if (node.tag == 'img') return node.attributes['alt'] ?? '';
    if (node.children == null) return node.textContent;
    return node.children!.map(_plain).join(node.tag == 'li' ? '\n' : '');
  }

  Iterable<pw.Widget> _code(String source, String language) sync* {
    if (language.isNotEmpty)
      yield _text(language.toUpperCase(), footer, after: 4);
    for (final line in source.split('\n')) {
      for (final chunk in _bounded(
        line.replaceAll('\t', '    '),
        limit: 180,
        keepEmpty: true,
      )) {
        List<syntax.Node>? tokens;
        if (language.isNotEmpty && chunk.isNotEmpty && language != 'mermaid') {
          try {
            tokens = syntax.highlight.parse(chunk, language: language).nodes;
          } catch (_) {}
        }
        final codeStyle = text.copyWith(fontSize: 9.25, lineSpacing: 1.5);
        yield _box(
          tokens == null
              ? _text(chunk.isEmpty ? ' ' : chunk, codeStyle, after: 0)
              : pw.RichText(
                  text: pw.TextSpan(
                    style: codeStyle,
                    children: tokens.map((n) => _syntax(n, codeStyle)).toList(),
                  ),
                ),
          vertical: 2,
        );
      }
    }
    yield pw.SizedBox(height: 7);
  }

  pw.TextSpan _syntax(syntax.Node node, pw.TextStyle base) {
    final color = switch (node.className) {
      'keyword' || 'built_in' || 'type' => PdfColors.indigo800,
      'string' => PdfColors.teal800,
      'number' || 'literal' => PdfColors.deepOrange800,
      'comment' => PdfColors.grey700,
      _ => null,
    };
    final style = color == null ? base : base.copyWith(color: color);
    return pw.TextSpan(
      style: style,
      text: node.value,
      children: node.children?.map((child) => _syntax(child, style)).toList(),
    );
  }

  pw.Widget _box(pw.Widget child, {double vertical = 6}) => pw.Container(
    width: double.infinity,
    color: PdfColors.grey100,
    padding: pw.EdgeInsets.symmetric(horizontal: 8, vertical: vertical),
    child: child,
  );

  pw.Widget _text(String value, pw.TextStyle style, {double after = 6}) =>
      pw.Padding(
        padding: pw.EdgeInsets.only(bottom: after),
        child: pw.Text(value, style: style),
      );
}

// Bound individual layout widgets without UTF-16 truncation. Cutting at
// whitespace where possible lets the PDF engine keep ordinary words intact.
Iterable<String> _bounded(
  String source, {
  int limit = 500,
  bool keepEmpty = false,
}) sync* {
  if (source.isEmpty) {
    if (keepEmpty) yield '';
    return;
  }
  final points = source.runes.toList(growable: false);
  var start = 0;
  while (start < points.length) {
    var end = math.min(start + limit, points.length);
    var breaks = 0;
    for (var i = start; i < end; i++) {
      if (points[i] == 0x0a && ++breaks == 22) {
        end = i + 1;
        break;
      }
    }
    if (end < points.length) {
      for (var i = end - 1; i >= math.max(start, end - limit ~/ 4); i--) {
        if (points[i] == 0x20 || points[i] == 0x0A) {
          end = i + 1;
          break;
        }
      }
    }
    yield String.fromCharCodes(points, start, end);
    start = end;
  }
}
