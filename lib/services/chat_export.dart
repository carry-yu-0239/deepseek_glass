import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models/chat_message.dart';

enum ChatExportFormat {
  markdown('Markdown', 'md', 'text/markdown'),
  pdf('PDF', 'pdf', 'application/pdf'),
  image('分享长图', 'png', 'image/png');

  const ChatExportFormat(this.title, this.extension, this.mimeType);
  final String title, extension, mimeType;
}

class ChatExportTheme {
  const ChatExportTheme({
    required this.surface,
    required this.onSurface,
    required this.muted,
    required this.accent,
    this.fontFamily,
    this.fontFamilyFallback,
  });
  final Color surface, onSurface, muted, accent;
  final String? fontFamily;
  final List<String>? fontFamilyFallback;
}

class ChatExportPart {
  const ChatExportPart(this.name, this.bytes, this.mimeType);
  final String name, mimeType;
  final Uint8List bytes;
}

/// A snapshot of what is visible in the selected chat. It never includes
/// credentials, reasoning blocks, local file paths or Files API identifiers.
class ChatExportSnapshot {
  ChatExportSnapshot.fromSession(ChatSession session)
    : title = _singleLine(session.title).trim(),
      turns = List.unmodifiable([
        for (final message in session.messages)
          if (message.content.trim().isNotEmpty ||
              message.attachments.isNotEmpty)
            (
              label: message.isUser ? '你' : 'DeepSeek',
              body: message.content,
              attachments: List<String>.unmodifiable(
                message.attachments.map(_singleLine),
              ),
            ),
      ]);

  final String title;
  final List<({String label, String body, List<String> attachments})> turns;
  static String _singleLine(String value) =>
      value.replaceAll(RegExp(r'[\r\n\t]+'), ' ');

  String get markdown {
    final result = StringBuffer('# $title\n\n');
    for (final turn in turns) {
      result.writeln('## ${turn.label}\n');
      if (turn.attachments.isNotEmpty) {
        result.writeln('附件：${turn.attachments.join('、')}\n');
      }
      if (turn.body.trim().isNotEmpty) result.writeln('${turn.body}\n');
    }
    return result.toString();
  }

  String get _fileStem {
    final cleaned = title
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
        .trim();
    final clipped = String.fromCharCodes(cleaned.runes.take(55));
    return clipped.isEmpty || clipped == '.' || clipped == '..'
        ? 'GlassSeek'
        : clipped;
  }

  Future<List<ChatExportPart>> build(
    ChatExportFormat format,
    ChatExportTheme theme, {
    double pixelRatio = 2,
  }) async {
    if (format == ChatExportFormat.markdown) {
      return [
        ChatExportPart(
          '$_fileStem.md',
          Uint8List.fromList(utf8.encode(markdown)),
          format.mimeType,
        ),
      ];
    }
    final pdf = format == ChatExportFormat.pdf;
    final width = pdf ? PdfPageFormat.a4.width : 560.0;
    final maxHeight = pdf ? PdfPageFormat.a4.height : 3600.0;
    final pages = _ExportPages(this, theme, width, maxHeight);
    try {
      if (pdf) {
        final document = pw.Document(title: title, creator: 'GlassSeek');
        for (var i = 0; i < pages.slices.length; i++) {
          final image = pw.MemoryImage(
            await pages.render(i, pixelRatio, paginated: true),
          );
          document.addPage(
            pw.Page(
              pageFormat: PdfPageFormat.a4,
              margin: pw.EdgeInsets.zero,
              build: (_) => pw.FullPage(
                ignoreMargins: true,
                child: pw.Image(image, fit: pw.BoxFit.fill),
              ),
            ),
          );
        }
        return [
          ChatExportPart(
            '$_fileStem.pdf',
            await document.save(),
            format.mimeType,
          ),
        ];
      }
      return [
        for (var i = 0; i < pages.slices.length; i++)
          ChatExportPart(
            '$_fileStem${pages.slices.length == 1 ? '' : '-${(i + 1).toString().padLeft(2, '0')}'}'
            '.png',
            await pages.render(i, pixelRatio, paginated: false),
            format.mimeType,
          ),
      ];
    } finally {
      pages.dispose();
    }
  }
}

class _ExportPages {
  _ExportPages(
    ChatExportSnapshot snapshot,
    this.theme,
    this.width,
    this.maxHeight,
  ) {
    _brand = _text(
      'GLASSSEEK',
      14,
      theme.accent,
      weight: FontWeight.w800,
      letterSpacing: 2.5,
    );
    _title = _text(
      snapshot.title,
      26,
      theme.onSurface,
      weight: FontWeight.w700,
      maxLines: 2,
    );
    _header = _title.height + 91;
    var cursor = 0.0;
    final cuts = <double>[0];
    for (final turn in snapshot.turns) {
      final header = _text(
        turn.label,
        15,
        theme.accent,
        weight: FontWeight.w700,
      );
      _items.add((offset: cursor, painter: header));
      cursor += header.height + 7;
      final attached = turn.attachments.isEmpty
          ? ''
          : '附件：${turn.attachments.join('、')}';
      final content = [
        if (attached.isNotEmpty) attached,
        if (turn.body.trim().isNotEmpty) turn.body,
      ].join('\n\n');
      final body = _text(content, 15, theme.onSurface);
      _items.add((offset: cursor, painter: body));
      final lines = body.computeLineMetrics();
      for (var i = 1; i < lines.length; i++) {
        final next = lines[i];
        // Break at a line boundary, using the shaped glyph positions from
        // Flutter's text engine (including CJK and system font fallback).
        cuts.add(cursor + next.baseline - next.ascent);
      }
      cursor += body.height + 23;
      cuts.add(cursor);
    }
    final maxBody = maxHeight - _header - _footerHeight;
    var start = 0.0, last = 0.0;
    for (final cut in cuts.skip(1)) {
      if (cut - start > maxBody) {
        slices.add((start, last));
        start = last;
      }
      last = cut;
    }
    if (slices.isEmpty || last > start) slices.add((start, last));
  }

  final ChatExportTheme theme;
  final double width, maxHeight;
  static const _margin = 36.0, _footerHeight = 39.0;
  final _items = <({double offset, TextPainter painter})>[];
  final slices = <(double, double)>[];
  late final TextPainter _brand, _title;
  late final double _header;

  TextPainter _text(
    String value,
    double size,
    Color color, {
    FontWeight weight = FontWeight.w400,
    double? letterSpacing,
    int? maxLines,
  }) => TextPainter(
    text: TextSpan(
      text: value,
      style: TextStyle(
        color: color,
        fontSize: size,
        fontFamily: theme.fontFamily,
        fontFamilyFallback: theme.fontFamilyFallback,
        height: 1.4,
        fontWeight: weight,
        letterSpacing: letterSpacing,
      ),
    ),
    textDirection: TextDirection.ltr,
    locale: const ui.Locale('zh', 'CN'),
    maxLines: maxLines,
    ellipsis: maxLines == null ? null : '…',
  )..layout(maxWidth: width - 2 * _margin);

  Future<Uint8List> render(
    int index,
    double pixelRatio, {
    required bool paginated,
  }) async {
    final (start, end) = slices[index];
    final h = paginated
        ? maxHeight
        : math.max(_header + end - start + _footerHeight, 212.0);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder)..scale(pixelRatio, pixelRatio);
    final page = Offset.zero & Size(width, h);
    canvas.drawRect(
      page,
      Paint()
        ..shader = ui.Gradient.linear(
          const Offset(0, 0),
          Offset(width, math.min(h, 870)),
          [
            Color.alphaBlend(
              theme.accent.withValues(alpha: .13),
              theme.surface,
            ),
            theme.surface,
          ],
        ),
    );
    canvas.drawCircle(
      Offset(width - 34, 40),
      109,
      Paint()..color = theme.accent.withValues(alpha: .085),
    );
    final cap = RRect.fromRectAndRadius(
      Rect.fromLTWH(_margin - 9, 31, _brand.width + 18, 28),
      const Radius.circular(14),
    );
    canvas.drawRRect(cap, Paint()..color = theme.accent.withValues(alpha: .12));
    canvas.drawRRect(
      cap,
      Paint()
        ..color = theme.accent.withValues(alpha: .27)
        ..style = PaintingStyle.stroke,
    );
    _brand.paint(canvas, const Offset(_margin, 35));
    _title.paint(canvas, const Offset(_margin, 67));
    canvas.drawLine(
      Offset(_margin, _header - 11),
      Offset(width - _margin, _header - 11),
      Paint()..color = theme.accent.withValues(alpha: .22),
    );
    canvas.save();
    canvas.clipRect(
      Rect.fromLTWH(
        _margin,
        _header,
        width - 2 * _margin,
        math.max(0.0, end - start),
      ),
    );
    for (final item in _items) {
      if (item.offset >= end) break;
      if (item.offset + item.painter.height <= start) continue;
      item.painter.paint(
        canvas,
        Offset(_margin, _header + item.offset - start),
      );
    }
    canvas.restore();
    final foot = _text('${index + 1} / ${slices.length}', 11, theme.muted);
    foot.paint(canvas, Offset(width - _margin - foot.width, h - 25));
    foot.dispose();
    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(
        (width * pixelRatio).ceil(),
        (h * pixelRatio).ceil(),
      );
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        if (bytes == null) throw StateError('图像导出失败');
        return bytes.buffer.asUint8List(
          bytes.offsetInBytes,
          bytes.lengthInBytes,
        );
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  void dispose() {
    _brand.dispose();
    _title.dispose();
    for (final item in _items) {
      item.painter.dispose();
    }
  }
}
