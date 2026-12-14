import 'package:markdown/markdown.dart' as md;

enum ReplyPartKind { markdown, table, code, equation, literal }

class ReplyPart {
  const ReplyPart(
    this.offset,
    this.kind,
    this.text, {
    this.language = '',
    this.closed = true,
  });

  final int offset;
  final ReplyPartKind kind;
  final String text;
  final String language;
  final bool closed;
}

class ReplyHeading {
  const ReplyHeading(this.offset, this.level, this.title);

  final int offset, level;
  final String title;

  static final _atx = RegExp(r'^ {0,3}(#{1,6})[ \t]+(\S.*)$');
  static final _setext = RegExp(r'^ {0,3}(=+|-+)[ \t]*$');

  static ReplyHeading? at(ReplyPart part) {
    if (part.kind != ReplyPartKind.markdown) return null;
    final lines = part.text.split('\n');
    final first = lines.first;
    final atx = _atx.firstMatch(first);
    final underline = lines.length < 2 ? null : _setext.firstMatch(lines[1]);
    final raw = atx == null
        ? (underline != null && first.trim().isNotEmpty ? first.trim() : '')
        : atx[2]!.replaceFirst(RegExp(r'[ \t]+#+[ \t]*$'), '').trim();
    if (raw.isEmpty) return null;
    final level =
        atx?.group(1)?.length ??
        (underline?.group(1)?.startsWith('=') == true ? 1 : 2);
    final text = md.Document()
        .parseInline(raw)
        .map((node) => node.textContent)
        .join()
        .trim();
    return text.isEmpty ? null : ReplyHeading(part.offset, level, text);
  }
}

/// Keep CommonMark prose together unless the response consists of standalone
/// paragraphs. Separate top-level fences to give them native block actions.
List<ReplyPart> splitRichReply(String source) {
  final normalized = source.replaceAll('\r\n', '\n');
  final lines = normalized.split('\n');
  final openingFence = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
  final standaloneMath = RegExp(
    r'^ {0,3}(?:\$\$\s*(\S.*?)\s*\$\$|\\\[\s*(\S.*?)\s*\\\])\s*$',
  );
  final complexMarkdown = RegExp(
    r'^(?: {0,3}(?:[-+*]|[0-9]{1,9}[.)])\s| {0,3}>| {4}|\t| {0,3}\[[^\]]+\]:)',
    multiLine: true,
  );
  final tableDelimiter = RegExp(
    r'^ {0,3}\|?[ \t]*:?-+:?[ \t]*(?:\|[ \t]*:?-+:?[ \t]*)+\|?[ \t]*$',
  );
  final parts = <ReplyPart>[];
  final offsets = <int>[0];
  for (final line in lines) {
    offsets.add(offsets.last + line.length + 1);
  }

  int plainStart = 0;
  void proseUntil(int end) {
    if (end <= plainStart) return;
    final text = lines.sublist(plainStart, end).join('\n');
    if (text.trim().isEmpty) return;
    final references = RegExp(r'^ {0,3}\[[^\]]+\]:', multiLine: true);
    if (references.hasMatch(text)) {
      // A later definition can serve an earlier link; keep this document's
      // link resolver together rather than splitting at heading boundaries.
      parts.add(ReplyPart(offsets[plainStart], ReplyPartKind.markdown, text));
      return;
    }
    final headingLine = RegExp(r'^#{1,6}[ \t]+\S');
    final setextLine = RegExp(r'^(?:=+|-+)[ \t]*$');
    final blankLines = RegExp(r'\n[ \t]*\n(?:[ \t]*\n)*');
    void section(int lo, int hi) {
      if (hi <= lo) return;
      final value = lines.getRange(lo, hi).join('\n');
      if (value.trim().isEmpty) return;
      if (complexMarkdown.hasMatch(value)) {
        parts.add(ReplyPart(offsets[lo], ReplyPartKind.markdown, value));
        return;
      }
      var start = 0;
      void append(int right) {
        final segment = value.substring(start, right);
        if (segment.trim().isNotEmpty) {
          parts.add(
            ReplyPart(offsets[lo] + start, ReplyPartKind.markdown, segment),
          );
        }
      }

      for (final blank in blankLines.allMatches(value)) {
        append(blank.start);
        start = blank.end;
      }
      append(value.length);
    }

    var from = plainStart;
    for (var i = plainStart + 1; i < end; i++) {
      final startOfSetext =
          i + 1 < end &&
          lines[i - 1].trim().isEmpty &&
          lines[i].trim().isNotEmpty &&
          !lines[i].startsWith(' ') &&
          setextLine.hasMatch(lines[i + 1]);
      if (!headingLine.hasMatch(lines[i]) && !startOfSetext) continue;
      section(from, i);
      from = i;
    }
    section(from, end);
  }

  for (int i = 0; i < lines.length; i++) {
    final line = lines[i];
    final fence = openingFence.firstMatch(line);
    if (fence != null &&
        (!fence[1]!.startsWith('`') || !fence[2]!.contains('`'))) {
      final match = fence[1]!;
      final indent = line.length - line.trimLeft().length;
      final closer = RegExp('^ {0,3}${match[0]}{${match.length},}[ \\t]*\$');
      int closing = i + 1;
      while (closing < lines.length && !closer.hasMatch(lines[closing])) {
        closing++;
      }
      proseUntil(i);
      final body = lines
          .sublist(i + 1, closing)
          .map((line) {
            var cut = 0;
            while (cut < indent && cut < line.length && line[cut] == ' ') {
              cut++;
            }
            return line.substring(cut);
          })
          .join('\n');
      parts.add(
        ReplyPart(
          offsets[i],
          ReplyPartKind.code,
          body,
          language: fence[2]!.trim().split(RegExp(r'\s+')).first,
          closed: closing < lines.length,
        ),
      );
      i = closing;
      plainStart = i + 1;
      continue;
    }

    final equation = standaloneMath.firstMatch(line);
    if (equation != null) {
      proseUntil(i);
      parts.add(
        ReplyPart(
          offsets[i],
          ReplyPartKind.equation,
          (equation[1] ?? equation[2])!,
        ),
      );
      plainStart = i + 1;
      continue;
    }
    final open = line.trim();
    final canStartMath = line.length - line.trimLeft().length <= 3;
    if (canStartMath && (open == r'$$' || open == r'\[')) {
      final close = open == r'$$' ? r'$$' : r'\]';
      int closing = i + 1;
      while (closing < lines.length && lines[closing].trim() != close) {
        closing++;
      }
      if (closing == lines.length) continue;
      proseUntil(i);
      parts.add(
        ReplyPart(
          offsets[i],
          ReplyPartKind.equation,
          lines.sublist(i + 1, closing).join('\n').trim(),
        ),
      );
      i = closing;
      plainStart = i + 1;
      continue;
    }

    // Isolate GFM tables so their native horizontal drag is not captured by
    // individual selectable text cells. Other Markdown stays selectable.
    if (i + 1 < lines.length &&
        canStartMath &&
        line.contains('|') &&
        !line.trimLeft().startsWith('>') &&
        tableDelimiter.hasMatch(lines[i + 1])) {
      var next = i + 2;
      while (next < lines.length &&
          lines[next].trim().isNotEmpty &&
          lines[next].contains('|')) {
        next++;
      }
      proseUntil(i);
      parts.add(
        ReplyPart(
          offsets[i],
          ReplyPartKind.table,
          lines.sublist(i, next).join('\n'),
        ),
      );
      plainStart = next;
      i = next - 1;
    }
  }
  proseUntil(lines.length);
  return parts;
}
