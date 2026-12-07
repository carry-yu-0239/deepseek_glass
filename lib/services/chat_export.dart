import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:pdf/pdf.dart';

import '../models/chat_message.dart';
import '../models/generation_settings.dart';
import '../models/message_quote.dart';
import 'chat_export_pdf.dart';

typedef ChatExportImages =
    Map<MessageOrigin, List<({String label, Uint8List bytes})>>;

enum ChatExportFormat {
  markdown('Markdown', 'md', 'text/markdown'),
  pdf('PDF', 'pdf', 'application/pdf'),
  data('数据备份 · JSON', 'json', 'application/json'),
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

/// An immutable allowlist of the content that may enter an export.
class ChatExportTurn {
  ChatExportTurn._(ChatMessage message, String Function(String) redact)
    : origin = MessageOrigin(message.id, message.versionId),
      isUser = message.isUser,
      body = redact(message.content),
      time = message.createdAt.toUtc(),
      status = message.status,
      attachments = List.unmodifiable(
        message.attachments.map((name) {
          return _line(redact(name.split(RegExp(r'[/\\]')).last));
        }),
      ),
      citations = List.unmodifiable({
        for (final cite in message.projectCitations)
          (
            kind: 'project',
            id: _line(redact(cite.label)),
            label: _line(redact(cite.name.split(RegExp(r'[/\\]')).last)),
            detail: _line(redact(cite.location?.label ?? '')),
          ),
        for (final cite in message.classroomManifest?.excerpts ?? const [])
          (
            kind: 'classroom',
            id: _line(redact(cite.range.snippetId)),
            label: _line(redact(cite.label)),
            detail: '',
          ),
        for (final cite in message.webCitations)
          (
            kind: 'web',
            id: '',
            label: _line(redact(cite.title)),
            detail: _line(redact(_publicCitationUrl(cite.url))),
          ),
      }),
      generation = _generation(
        message.effectiveGeneration ?? message.generation,
      );

  final MessageOrigin origin;
  final bool isUser;
  final String body;
  final List<String> attachments;
  final List<({String kind, String id, String label, String detail})> citations;
  List<String> get references => [
    for (final cite in citations)
      '${cite.id.isEmpty ? '' : '[${cite.id}] '}${cite.label}${cite.detail.isEmpty ? '' : ' · ${cite.detail}'}',
  ];
  final DateTime time;
  final MessageStatus status;
  final Map<String, Object?>? generation;
  String get label => isUser ? '你' : 'DeepSeek';

  static Map<String, Object?>? _generation(GenerationSettings? value) =>
      value == null
      ? null
      : Map.unmodifiable({
          'model': value.isPro ? 'deepseek-v4-pro' : 'deepseek-flash',
          'maxTokens': value.maxTokens,
          'effort': const {'low', 'high', 'max'}.contains(value.effort)
              ? value.effort
              : 'high',
          'sampling': value.sampling.name,
          if (value.temperature.isFinite) 'temperature': value.temperature,
          if (value.topP.isFinite) 'topP': value.topP,
          'thinking': value.thinking,
          'search': value.search,
          'readLinks': value.readLinks,
        });

  Map<String, Object?> get data => {
    'id': origin.id,
    'revision': origin.revision,
    'role': isUser ? 'user' : 'assistant',
    'content': body,
    'createdAt': time.toIso8601String(),
    'status': status.name,
    'attachments': attachments,
    'references': [
      for (final cite in citations)
        {
          'kind': cite.kind,
          if (cite.id.isNotEmpty) 'label': cite.id,
          'title': cite.label,
          if (cite.detail.isNotEmpty)
            (cite.kind == 'web' ? 'url' : 'location'): cite.detail,
        },
    ],
    if (generation != null) 'generation': generation,
  };
}

/// Immutable user-selected snapshot. No source document, credential, reasoning
/// block, local file path or provider request data crosses this boundary.
class ChatExportSnapshot {
  ChatExportSnapshot._(this.title, Iterable<ChatExportTurn> values)
    : turns = List.unmodifiable(values);

  factory ChatExportSnapshot.fromSession(
    ChatSession session, {
    required Set<MessageOrigin> allowed,
    String? apiKey,
  }) {
    String redact(String value) {
      final key = apiKey?.trim();
      final safe = key != null && key.length >= 12
          ? value.replaceAll(key, '[已隐藏]')
          : value;
      return safe.replaceAll(_credential, '[已隐藏]');
    }

    final available = <ChatMessage>[
      for (final message in session.messages)
        if (allowed.contains(MessageOrigin(message.id, message.versionId)) &&
            (message.content.trim().isNotEmpty ||
                message.attachments.isNotEmpty))
          message,
    ];
    final safeTitle =
        available.isEmpty ||
            !identical(session.messages.firstOrNull, available.first) ||
            session.messages.any(
              (m) => !allowed.contains(MessageOrigin(m.id, m.versionId)),
            )
        ? '对话'
        : _line(redact(session.title)).trim();
    return ChatExportSnapshot._(
      safeTitle.isEmpty ? '对话' : safeTitle,
      available.map((message) => ChatExportTurn._(message, redact)),
    );
  }

  static final _credential = RegExp(r'\bsk-[A-Za-z0-9_-]{24,}\b');
  final String title;
  final List<ChatExportTurn> turns;

  ChatExportSnapshot select(Set<MessageOrigin> origins) => ChatExportSnapshot._(
    turns.every((turn) => origins.contains(turn.origin)) ? title : '对话摘录',
    turns.where((turn) => origins.contains(turn.origin)),
  );

  Map<String, Object> get _data => {
    'schema': 1,
    'type': 'glassseek.chat',
    'title': title,
    'messages': [for (final turn in turns) turn.data],
  };

  String get json => const JsonEncoder.withIndent('  ').convert(_data);
  // Compare the exact selection and export fields, not just row IDs.
  bool sameContent(ChatExportSnapshot other) => json == other.json;

  String get markdown {
    final result = StringBuffer('# $title\n\n');
    for (final turn in turns) {
      result.writeln('## ${turn.label}\n');
      if (turn.attachments.isNotEmpty) {
        result.writeln('附件：${turn.attachments.join('、')}\n');
      }
      if (turn.body.trim().isNotEmpty) result.writeln('${turn.body}\n');
      if (turn.references.isNotEmpty) {
        for (final reference in turn.references) {
          result.writeln('- $reference');
        }
        result.writeln();
      }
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
    ChatExportImages images = const {},
  }) async {
    if (format == ChatExportFormat.markdown ||
        format == ChatExportFormat.data) {
      return [
        ChatExportPart(
          '$_fileStem.${format.extension}',
          Uint8List.fromList(
            utf8.encode(format == ChatExportFormat.data ? json : markdown),
          ),
          format.mimeType,
        ),
      ];
    }
    if (format == ChatExportFormat.pdf) {
      return [
        ChatExportPart(
          '$_fileStem.pdf',
          await buildChatDocumentPdf(
            title: title,
            turns: [
              for (final turn in turns)
                ChatPdfTurn(
                  label: turn.label,
                  body: turn.body,
                  attachments: turn.attachments,
                  references: turn.references,
                  images: images[turn.origin] ?? const [],
                ),
            ],
            accent: PdfColor.fromInt(theme.accent.toARGB32()),
          ),
          format.mimeType,
        ),
      ];
    }
    final pages = _ExportPages(this, theme, 560, 3600);
    try {
      return [
        for (var i = 0; i < pages.slices.length; i++)
          ChatExportPart(
            '$_fileStem${pages.slices.length == 1 ? '' : '-${(i + 1).toString().padLeft(2, '0')}'}'
            '.png',
            await pages.render(i, pixelRatio),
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
        ...turn.references,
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

  Future<Uint8List> render(int index, double pixelRatio) async {
    final (start, end) = slices[index];
    final h = math.max(_header + end - start + _footerHeight, 212.0);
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

String _line(String value) => value.replaceAll(RegExp(r'[\x00-\x1f]+'), ' ');

String _publicCitationUrl(String value) {
  final uri = Uri.parse(value);
  if (!uri.hasQuery) return uri.removeFragment().toString();
  final filter = RegExp(
    r'token|signature|auth|session|secret|credential|key|^sig$',
    caseSensitive: false,
  );
  final query = Map.of(uri.queryParametersAll)
    ..removeWhere((key, _) => filter.hasMatch(key));
  return (query.isEmpty
          ? uri.replace(query: '')
          : uri.replace(queryParameters: query))
      .removeFragment()
      .toString();
}
