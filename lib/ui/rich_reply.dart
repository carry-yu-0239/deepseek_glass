import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart' as material;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:highlight/highlight.dart' as syntax;
import 'package:markdown/markdown.dart' as md;
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/web_reply_citation.dart';
import 'appearance_scope.dart';
import 'glass_chip.dart';
import 'prism_motion.dart';
import 'rich_flowchart.dart';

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

/// Incremental, bounded **preview** segmentation for an append-only stream.
/// The completed response always re-enters the full Markdown splitter.
/// Once a block is outside the tail its widgets need not parse again.
class StreamingReplyParts {
  static const maxParseUnits = 6144;
  static const _stableWindowCount = 2;

  final List<ReplyPart> _sealed = [];
  int _cursor = 0;
  String _previous = '';
  int _parsedUnits = 0;
  bool _literalPreview = false;

  /// Number of source units passed to the parser by the latest update.
  int get parsedUnits => _parsedUnits;

  List<ReplyPart> update(String source) {
    final normalized = source.replaceAll('\r\n', '\n');
    if (!normalized.startsWith(_previous)) reset();
    _previous = normalized;
    _parsedUnits = 0;

    int boundary(int index) {
      if (index > 0 && index < normalized.length) {
        final previous = normalized.codeUnitAt(index - 1);
        if (previous >= 0xd800 && previous <= 0xdbff) return index - 1;
      }
      return index;
    }

    List<ReplyPart> parseUntil(int end) {
      _parsedUnits += end - _cursor;
      return splitRichReply(normalized.substring(_cursor, end))
          .map(
            (part) => ReplyPart(
              _cursor + part.offset,
              part.kind,
              part.text,
              language: part.language,
              closed: part.closed,
            ),
          )
          .toList();
    }

    List<ReplyPart> literalTail() {
      while (normalized.length - _cursor > maxParseUnits) {
        final end = boundary(_cursor + maxParseUnits ~/ 2);
        _sealed.add(
          ReplyPart(
            _cursor,
            ReplyPartKind.literal,
            normalized.substring(_cursor, end),
          ),
        );
        _cursor = end;
      }
      return [
        ..._sealed,
        if (_cursor < normalized.length)
          ReplyPart(
            _cursor,
            ReplyPartKind.literal,
            normalized.substring(_cursor),
          ),
      ];
    }

    if (_literalPreview) return literalTail();
    while (normalized.length - _cursor > maxParseUnits) {
      final parsed = parseUntil(boundary(_cursor + maxParseUnits));
      if (parsed.length > _stableWindowCount) {
        final count = parsed.length - _stableWindowCount;
        _sealed.addAll(parsed.take(count));
        _cursor = parsed[count].offset;
      } else {
        // One unclosed code fence, table, or long paragraph can exceed the
        // entire window. Keep its full text visible as bounded literal
        // preview chunks instead of repeatedly parsing an unbounded block.
        _literalPreview = true;
        return literalTail();
      }
    }

    final tail = parseUntil(normalized.length);
    if (tail.length <= _stableWindowCount) return [..._sealed, ...tail];
    final count = tail.length - _stableWindowCount;
    _sealed.addAll(tail.take(count));
    _cursor = tail[count].offset;
    return [..._sealed, ...tail.skip(count)];
  }

  void reset() {
    _sealed.clear();
    _previous = '';
    _cursor = 0;
    _parsedUnits = 0;
    _literalPreview = false;
  }
}

bool _samePart(ReplyPart a, ReplyPart b) =>
    a.offset == b.offset &&
    a.kind == b.kind &&
    a.language == b.language &&
    a.closed == b.closed &&
    a.text == b.text;

class RichReply extends StatefulWidget {
  const RichReply({
    super.key,
    required this.text,
    required this.scheme,
    required this.streaming,
    required this.onOpen,
    this.reasoning = false,
    this.classroomMarkers,
    this.onClassroomMarker,
    this.webCitations = const [],
    this.searchStart,
    this.readingStart,
    this.onReadingAnchor,
  });

  final String text;
  final prism.ColorScheme scheme;
  final bool streaming;
  final ValueChanged<String?> onOpen;
  final bool reasoning;
  final Set<String>? classroomMarkers;
  final ValueChanged<String>? onClassroomMarker;
  final List<WebReplyCitation> webCitations;
  final int? searchStart, readingStart;
  final ValueChanged<int>? onReadingAnchor;

  @override
  State<RichReply> createState() => _RichReplyState();
}

class _RichReplyState extends State<RichReply> {
  String _shown = '';
  bool _firstDependencies = true;
  final _incremental = StreamingReplyParts();
  Timer? _revealTimer;
  bool _tickerEnabled = true;
  bool _reducedMotion = false;
  String? _parsedText;
  bool? _parsedStreaming;
  List<ReplyPart> _parts = const [];
  Map<ReplyPart, Widget> _children = {};
  (double, TextStyle, prism.ColorScheme, bool, Set<String>?)? _renderTheme;

  final _searchKey = GlobalKey();
  (int, double, TextStyle)? _jumpedAnchor;
  int? _readingPart(List<ReplyPart> parts) {
    final start = widget.searchStart;
    final normalized = start != null && start >= 0 && start < _shown.length
        ? _shown.substring(0, start).replaceAll('\r\n', '\n').length
        : widget.readingStart;
    if (normalized == null || normalized < 0) return null;
    final index = parts.lastIndexWhere((part) => part.offset <= normalized);
    return index < 0 ? null : parts[index].offset;
  }

  Widget _decorateFound(bool found, Widget child) => !found
      ? child
      : widget.searchStart != null
      ? _highlightSearch(child)
      : KeyedSubtree(
          key: _searchKey,
          child: KeyedSubtree(
            key: const ValueKey('reply-reading-block'),
            child: child,
          ),
        );

  Widget _highlightSearch(Widget child) => DecoratedBox(
    key: _searchKey,
    decoration: BoxDecoration(
      border: Border(
        left: BorderSide(
          color: widget.scheme.primary.withValues(alpha: .62),
          width: 2,
        ),
      ),
    ),
    child: Padding(
      key: const ValueKey('active-history-reply-hit'),
      padding: const EdgeInsetsDirectional.only(start: 6),
      child: child,
    ),
  );

  final _outlineKeys = <int, GlobalKey>{};
  final _folded = <int>{};
  List<ReplyHeading> _outline = const [];
  List<ReplyPart>? _outlineSource;
  ScrollPosition? _outlineScroll;
  ScrollableState? _outlineViewport;
  Timer? _outlineMeasure;
  int _readingSection = 0;

  void _observeOutline() {
    if (_outline.length < 2 || _outlineMeasure?.isActive == true) return;
    _outlineMeasure = Timer(const Duration(milliseconds: 100), () {
      if (!mounted || _outline.length < 2) return;
      final viewport = _outlineViewport?.context.findRenderObject();
      if (viewport is! RenderBox || !viewport.attached || !viewport.hasSize)
        return;
      final threshold =
          viewport.localToGlobal(Offset.zero).dy + viewport.size.height * .18;
      var index = 0;
      for (final (i, heading) in _outline.indexed) {
        final target = _outlineKeys[heading.offset]?.currentContext
            ?.findRenderObject();
        if (target is! RenderBox || !target.attached || !target.hasSize)
          continue;
        if (target.localToGlobal(Offset.zero).dy <= threshold) index = i;
      }
      if (index != _readingSection) setState(() => _readingSection = index);
    });
  }

  Future<void> _readFrom(ReplyHeading heading) async {
    if (!mounted) return;
    final index = _outline.indexOf(heading);
    if (index < 0) return;
    widget.onReadingAnchor?.call(heading.offset);
    setState(() {
      _readingSection = index;
      _folded.remove(heading.offset);
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    if (_outlineKeys[heading.offset]?.currentContext case final anchor?) {
      await Scrollable.ensureVisible(
        anchor,
        alignment: .09,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> _openOutline() async {
    final selected = await prism.showFormSheet<ReplyHeading>(
      context: context,
      builder: (context) => SizedBox(
        height: (MediaQuery.sizeOf(context).height * .68)
            .clamp(230, 560)
            .toDouble(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (prism.ScaffoldSurface.of(context).hasDragHandle)
              const Center(child: prism.SheetDragHandle()),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 7),
              child: Text('回答目录', style: prism.AppTextStyle.title2.of(context)),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(13, 0, 13, 14),
                children: [
                  for (final (i, heading) in _outline.indexed)
                    Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: (heading.level - 1) * 7.0,
                      ),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: ElasticControl(
                          child: prism.TextButton(
                            key: ValueKey(
                              'reply-outline-target-${heading.offset}',
                            ),
                            onPressed: () => Navigator.pop(context, heading),
                            child: Text(
                              i == _readingSection
                                  ? '• ${heading.title}'
                                  : heading.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (selected != null) await _readFrom(selected);
  }

  void _cancelReveal() {
    _revealTimer?.cancel();
    _revealTimer = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final viewport = Scrollable.maybeOf(context);
    final position = viewport?.position;
    if (!identical(position, _outlineScroll)) {
      _outlineScroll?.removeListener(_observeOutline);
      _outlineViewport = viewport;
      _outlineScroll = position;
      position?.addListener(_observeOutline);
    }
    final wasEnabled = _tickerEnabled;
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    if (!_tickerEnabled) {
      _cancelReveal();
    } else if (_firstDependencies || _reducedMotion || !wasEnabled) {
      _cancelReveal();
      _shown = widget.text;
    }
    _firstDependencies = false;
  }

  @override
  void didUpdateWidget(RichReply oldWidget) {
    super.didUpdateWidget(oldWidget);
    // This element can receive its widget before didChangeDependencies on
    // the same frame as an ancestor TickerMode change. Read the live scope.
    if (!_tickerEnabled || !TickerMode.valuesOf(context).enabled) return;
    if (!widget.streaming ||
        MediaQuery.disableAnimationsOf(context) ||
        !widget.text.startsWith(_shown)) {
      _cancelReveal();
      _shown = widget.text;
      return;
    }
    if (_shown.length == widget.text.length || _revealTimer != null) return;
    var frame = 0;
    _revealTimer = Timer.periodic(const Duration(milliseconds: 32), (timer) {
      final target = widget.text;
      final remaining = target.length - _shown.length;
      int end = remaining <= 12 || ++frame >= 3 || target.length > 24000
          ? target.length
          : _shown.length + (remaining / 2).ceil();
      if (end < target.length) {
        final previous = target.codeUnitAt(end - 1);
        if (previous >= 0xd800 && previous <= 0xdbff) end++;
      }
      setState(() => _shown = target.substring(0, end));
      if (end == target.length) _cancelReveal();
    });
  }

  List<ReplyPart> _currentParts() {
    final streaming = _tickerEnabled
        ? widget.streaming
        : _parsedStreaming ?? widget.streaming;
    if (_parsedText == _shown && _parsedStreaming == streaming) return _parts;
    final previous = {for (final part in _parts) part.offset: part};
    final next = streaming
        ? _incremental.update(_shown)
        : splitRichReply(_shown);
    if (!streaming) _incremental.reset();
    _parsedText = _shown;
    _parsedStreaming = streaming;
    return _parts = [
      for (final part in next)
        if (previous[part.offset] case final old? when _samePart(old, part))
          old
        else
          part,
    ];
  }

  @override
  void dispose() {
    _outlineMeasure?.cancel();
    _outlineScroll?.removeListener(_observeOutline);
    _cancelReveal();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final appearance = GlassAppearanceScope.of(context);
    final base = widget.reasoning
        ? prism.AppTextStyle.footnote.of(context)
        : prism.AppTextStyle.body.of(context);
    final style = appearance.applyReadingTypography(
      base.copyWith(
        color: widget.reasoning
            ? widget.scheme.onSurfaceVariant
            : widget.scheme.onSurface,
      ),
    );
    return SizeChangedLayoutNotifier(
      child: LayoutBuilder(
        builder: (context, size) {
          final width = size.hasBoundedWidth ? size.maxWidth : 420.0;
          final parts = _currentParts();
          final searchPart = _readingPart(parts);
          final anchorStamp = searchPart == null
              ? null
              : (searchPart, width, style);
          if (anchorStamp != _jumpedAnchor) {
            _jumpedAnchor = anchorStamp;
            if (anchorStamp != null) {
              WidgetsBinding.instance.addPostFrameCallback((_) async {
                // The outer chat first places the message sliver at its
                // center. Align the inner block after that correction.
                await WidgetsBinding.instance.endOfFrame;
                if (!mounted || anchorStamp != _jumpedAnchor) return;
                final anchor = _searchKey.currentContext;
                if (anchor != null) {
                  unawaited(Scrollable.ensureVisible(anchor, alignment: .14));
                }
              });
            }
          }
          if (!identical(parts, _outlineSource)) {
            _outlineSource = parts;
            final found = widget.streaming || widget.reasoning
                ? const <ReplyHeading>[]
                : parts.map(ReplyHeading.at).nonNulls.take(60).toList();
            _outline = found.length > 1 ? found : const [];
            final offsets = _outline.map((heading) => heading.offset).toSet();
            if (offsets.length != _outlineKeys.length ||
                !offsets.every(_outlineKeys.containsKey)) {
              _children = {};
            }
            _outlineKeys.removeWhere((offset, _) => !offsets.contains(offset));
            _folded.removeWhere((offset) => !offsets.contains(offset));
            _readingSection = _outline.isEmpty
                ? 0
                : _readingSection.clamp(0, _outline.length - 1);
            for (final heading in _outline) {
              _outlineKeys.putIfAbsent(heading.offset, GlobalKey.new);
            }
          }
          final anchors = {
            for (final heading in _outline) heading.offset: heading,
          };
          final shownParts = <ReplyPart>[];
          var folded = false;
          for (final part in parts) {
            if (anchors.containsKey(part.offset)) {
              folded = _folded.contains(part.offset);
              shownParts.add(part);
            } else if (!folded) {
              shownParts.add(part);
            }
          }

          final theme = (
            width,
            style,
            widget.scheme,
            widget.reasoning,
            widget.classroomMarkers,
          );
          if (_renderTheme != theme) {
            _renderTheme = theme;
            _children = {};
          }
          final previous = _children;
          _children = {};
          final reasoning = widget.reasoning;
          final scheme = widget.scheme;
          final webMarkers = <ReplyPart, List<(int, WebReplyCitation)>>{};
          if (!reasoning && widget.webCitations.isNotEmpty) {
            final hasCr = _shown.contains('\r\n');
            for (final (i, citation) in widget.webCitations.indexed) {
              if (citation.offset > _shown.length) continue;
              final offset = hasCr
                  ? _shown
                        .substring(0, citation.offset)
                        .replaceAll('\r\n', '\n')
                        .length
                  : citation.offset;
              // An emitted marker belongs after the part containing the
              // final text character at its observed stream position.
              final anchor = parts.lastIndexWhere(
                (part) => part.offset < offset,
              );
              if (anchor < 0 ||
                  parts[anchor].kind != ReplyPartKind.markdown ||
                  _folded.contains(parts[anchor].offset))
                continue;
              (webMarkers[parts[anchor]] ??= []).add((i + 1, citation));
            }
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_outline.isNotEmpty) ...[
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 5,
                    children: [
                      GlassChip(
                        key: const ValueKey('reply-outline'),
                        label: '目录 · ${_readingSection + 1}/${_outline.length}',
                        glass: prism.LiquidGlassStyle.pill(scheme),
                        onTap: _openOutline,
                      ),
                      if (_readingSection > 0 || _folded.isNotEmpty)
                        GlassChip(
                          label: _folded.isEmpty ? '折叠前文' : '展开前文',
                          glass: prism.LiquidGlassStyle.pill(scheme),
                          onTap: () {
                            final keep = _outline[_readingSection];
                            setState(() {
                              if (_folded.isNotEmpty) {
                                _folded.clear();
                              } else {
                                _folded.addAll(
                                  _outline
                                      .take(_readingSection)
                                      .map((e) => e.offset),
                                );
                              }
                            });
                            unawaited(_readFrom(keep));
                          },
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 9),
              ],
              for (final (index, part) in shownParts.indexed) ...[
                if (index != 0)
                  SizedBox(
                    height: switch (shownParts[index - 1].kind) {
                      ReplyPartKind.markdown => reasoning ? 9 : 13,
                      ReplyPartKind.literal => 0,
                      _ => 16,
                    },
                  ),
                if (_folded.contains(part.offset))
                  Align(
                    key: _outlineKeys[part.offset],
                    alignment: AlignmentDirectional.centerStart,
                    child: GlassChip(
                      label: '${anchors[part.offset]!.title} · 已折叠',
                      glass: prism.LiquidGlassStyle.pill(scheme),
                      onTap: () => _readFrom(anchors[part.offset]!),
                    ),
                  )
                else
                  _decorateFound(
                    part.offset == searchPart,
                    _children[part] =
                        previous[part] ??
                        PrismPresence(
                          key:
                              _outlineKeys[part.offset] ??
                              ValueKey((part.offset, part.kind)),
                          token: part.offset,
                          animateOnMount:
                              widget.streaming && index >= parts.length - 3,
                          child: switch (part.kind) {
                            ReplyPartKind.markdown ||
                            ReplyPartKind.table => _Prose(
                              source: part.text,
                              scheme: scheme,
                              textStyle: style,
                              width: width,
                              onOpen: (url) => widget.onOpen(url),
                              reasoning: reasoning,
                              table: part.kind == ReplyPartKind.table,
                              classroomMarkers: widget.classroomMarkers,
                              onClassroomMarker: (id) =>
                                  widget.onClassroomMarker?.call(id),
                            ),
                            ReplyPartKind.equation => _DisplayMath(
                              source: part.text,
                              style: style,
                              scheme: scheme,
                            ),
                            ReplyPartKind.code => _CodeBlock(
                              part: part,
                              scheme: scheme,
                              reasoning: reasoning,
                              rendersGraph:
                                  part.closed &&
                                  part.language.toLowerCase() == 'mermaid',
                            ),
                            ReplyPartKind.literal => Text(
                              part.text,
                              style: style,
                            ),
                          },
                        ),
                  ),
                if (part.kind == ReplyPartKind.table && !reasoning)
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: Wrap(
                      children: [
                        ElasticControl(
                          child: prism.TextButton(
                            onPressed: () => _chooseCell(context, part.text),
                            child: const Text('复制单元格'),
                          ),
                        ),
                        _CopyReadingValue(
                          label: '复制 CSV',
                          value: () => replyTableCsv(part.text),
                        ),
                      ],
                    ),
                  ),
                if (webMarkers[part] case final markers?)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        children: [
                          for (final (number, cite) in markers)
                            GlassChip(
                              key: ValueKey('inline-web-cite-$number'),
                              label: '$number · ${cite.title}',
                              glass: prism.LiquidGlassStyle.pill(scheme),
                              onTap: () => widget.onOpen(cite.url),
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _Prose extends StatelessWidget {
  const _Prose({
    required this.source,
    required this.scheme,
    required this.textStyle,
    required this.width,
    required this.onOpen,
    required this.reasoning,
    required this.table,
    required this.classroomMarkers,
    required this.onClassroomMarker,
  });

  final String source;
  final prism.ColorScheme scheme;
  final TextStyle textStyle;
  final double width;
  final ValueChanged<String?> onOpen;
  final bool reasoning;
  final bool table;
  final Set<String>? classroomMarkers;
  final ValueChanged<String> onClassroomMarker;

  @override
  Widget build(BuildContext context) {
    final appearance = GlassAppearanceScope.of(context);
    final textColor = textStyle.color ?? scheme.onSurface;
    final baseSize = textStyle.fontSize ?? 16.0;
    final hairline = BorderSide(
      color: scheme.onSurface.withValues(alpha: .12),
      width: .75,
    );
    TextStyle heading(double growth, [FontWeight weight = FontWeight.w700]) {
      return appearance
          .applyReadingTypography(
            textStyle.copyWith(
              fontSize: baseSize + growth * (reasoning ? .63 : 1),
              fontWeight: weight,
              color: scheme.onSurface,
            ),
          )
          .copyWith(height: 1.22 + (appearance.lineHeight - 1.5) * .35);
    }

    // Fixed, readable columns let the Markdown library expose its horizontal
    // viewport, unlike FlexColumnWidth which squeezes every column on a phone.
    final tableWidth = (width * .42).clamp(148.0, 226.0).toDouble();
    final tableText = textStyle.copyWith(fontSize: baseSize - 1);
    return material.Material(
      type: material.MaterialType.transparency,
      child: MarkdownBody(
        data: source,
        selectable: !table,
        onTapLink: reasoning ? null : (_, href, title) => onOpen(href),
        inlineSyntaxes: [
          _MathSyntax(),
          if (!reasoning && classroomMarkers != null) _ClassroomMarkerSyntax(),
        ],
        builders: {
          'glass-math': _InlineMathBuilder(width, textStyle),
          if (classroomMarkers case final ids? when !reasoning)
            'classroom-marker': _ClassroomMarkerBuilder(
              ids,
              textStyle,
              scheme,
              onClassroomMarker,
            ),
        },
        // An answer can open a reference explicitly. Never fetch model-
        // provided image URLs as part of Markdown layout or rendering.
        sizedImageBuilder: (image) {
          final label = image.alt?.trim();
          if (reasoning)
            return Text(
              label?.isNotEmpty == true ? label! : '图片',
              style: textStyle,
            );
          return prism.TextButton(
            onPressed: () => onOpen(image.uri.toString()),
            child: Text(
              label?.isNotEmpty == true ? label! : '打开图片',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          );
        },
        styleSheet: MarkdownStyleSheet.fromTheme(material.Theme.of(context))
            .copyWith(
              p: textStyle,
              pPadding: const EdgeInsets.symmetric(vertical: 1),
              a: TextStyle(
                color: reasoning ? textColor : scheme.primary,
                decoration: reasoning ? null : TextDecoration.underline,
                decorationColor: scheme.primary.withValues(alpha: .52),
              ),
              strong: TextStyle(
                color: scheme.onSurface,
                fontWeight: FontWeight.w700,
              ),
              em: const TextStyle(fontStyle: FontStyle.italic),
              h1: heading(10),
              h2: heading(7),
              h3: heading(4),
              h4: heading(2),
              h5: heading(1, FontWeight.w600),
              h6: heading(0, FontWeight.w600),
              h1Padding: const EdgeInsets.only(top: 9, bottom: 4),
              h2Padding: const EdgeInsets.only(top: 7, bottom: 3),
              h3Padding: const EdgeInsets.only(top: 5, bottom: 2),
              h4Padding: const EdgeInsets.only(top: 3),
              blockSpacing: reasoning ? 9 : 13,
              listIndent: 21,
              listBullet: textStyle.copyWith(color: scheme.primary),
              blockquote: textStyle.copyWith(color: scheme.onSurfaceVariant),
              blockquotePadding: const EdgeInsets.fromLTRB(13, 9, 12, 9),
              blockquoteDecoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: .035),
                borderRadius: BorderRadius.circular(12),
                border: Border.fromBorderSide(hairline),
              ),
              code: TextStyle(
                fontFamily: 'monospace',
                fontSize: baseSize * .90,
                color: scheme.primary,
                backgroundColor: scheme.primary.withValues(alpha: .075),
              ),
              codeblockDecoration: ShapeDecoration(
                color: scheme.onSurface.withValues(alpha: .035),
                shape: prism.AppShape.md,
              ),
              horizontalRuleDecoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: scheme.onSurface.withValues(alpha: .14),
                    width: .65,
                  ),
                ),
              ),
              tableHead: tableText.copyWith(
                color: scheme.onSurface,
                fontWeight: FontWeight.w700,
                height: 1.32,
              ),
              tableBody: tableText,
              tableHeadAlign: TextAlign.start,
              tableColumnWidth: FixedColumnWidth(tableWidth),
              tableScrollbarThumbVisibility: true,
              tableCellsPadding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
              tableCellsDecoration: BoxDecoration(
                color: scheme.onSurface.withValues(alpha: .024),
              ),
              tableBorder: TableBorder(
                top: hairline,
                right: hairline,
                bottom: hairline,
                left: hairline,
                horizontalInside: hairline,
                verticalInside: hairline,
                borderRadius: BorderRadius.circular(11),
              ),
              tablePadding: const EdgeInsets.only(bottom: 2),
            ),
      ),
    );
  }
}

/// Parse a standalone bracketed classroom marker as presentation only. Inline
/// code is consumed by the Markdown code syntax; fenced code never enters
/// the Markdown widget. A real Markdown link or reference remains a link.
class _ClassroomMarkerSyntax extends md.InlineSyntax {
  _ClassroomMarkerSyntax()
    : super(
        r'\[(C[1-9][0-9]{0,8}|D[1-9][0-9]{0,8}\.[1-9][0-9]{0,8}|Q[1-9][0-9]{0,8})\](?![\[(:])',
      );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final id = match[1]!;
    if (parser.document.linkReferences.containsKey(id.toLowerCase()))
      return false;
    parser.addNode(md.Element.empty('classroom-marker')..attributes['id'] = id);
    return true;
  }
}

class _ClassroomMarkerBuilder extends MarkdownElementBuilder {
  _ClassroomMarkerBuilder(this.ids, this.style, this.scheme, this.open);
  final Set<String> ids;
  final TextStyle style;
  final prism.ColorScheme scheme;
  final ValueChanged<String> open;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final id = element.attributes['id']!;
    final valid = ids.contains(id);
    final source = id.startsWith('Q') ? '对话引用' : '课堂来源';
    final body = Text(
      '[$id]',
      style: (parentStyle ?? style).copyWith(
        color: valid ? scheme.primary : scheme.onSurfaceVariant,
        decoration: valid ? TextDecoration.underline : null,
        decorationColor: valid ? scheme.primary : null,
      ),
    );
    if (!valid) {
      return Semantics(
        label: '无法验证的$source $id',
        container: true,
        excludeSemantics: true,
        child: prism.Tooltip(
          message: '无法验证的$source',
          excludeFromSemantics: true,
          child: body,
        ),
      );
    }
    return Semantics(
      label: '查看$source $id',
      container: true,
      button: true,
      excludeSemantics: true,
      onTap: () => open(id),
      child: GestureDetector(
        excludeFromSemantics: true,
        onTap: () => open(id),
        child: body,
      ),
    );
  }
}

class _MathSyntax extends md.InlineSyntax {
  _MathSyntax()
    : super(
        r'\$\$(?![\s$])((?:\\.|[^\\$\r\n])+?)(?<!\s)\$\$(?!\$)'
        r'|\$(?![\s$])((?:\\.|[^\\$\r\n])+?)(?<!\s)\$(?![$0-9])'
        r'|\\\(((?:[^\\\r\n]|\\(?!\)))+?)\\\)',
      );

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final source =
        (match[1] ??
                match[2] ??
                (match.groupCount >= 3 ? match[3] : null) ??
                '')
            .trim();
    if (source.isEmpty || source.length > 1800) return false;
    parser.addNode(md.Element.empty('glass-math')..attributes['tex'] = source);
    return true;
  }
}

class _InlineMathBuilder extends MarkdownElementBuilder {
  _InlineMathBuilder(this.width, this.textStyle);

  final double width;
  final TextStyle textStyle;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: _formula(
          element.attributes['tex']!,
          (parentStyle ?? textStyle).copyWith(color: textStyle.color),
          MathStyle.text,
        ),
      ),
    );
  }
}

Widget _formula(String tex, TextStyle style, MathStyle mathStyle) {
  if (tex.isEmpty || tex.length > 1800) return Text(tex, style: style);
  return Semantics(
    label: tex,
    excludeSemantics: true,
    child: Math.tex(
      tex,
      mathStyle: mathStyle,
      textStyle: style,
      onErrorFallback: (_) => Text(tex, style: style),
    ),
  );
}

List<List<String>> replyTableCells(String source) {
  final doc = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  final rows = <List<String>>[];
  void visit(md.Node node) {
    if (node is! md.Element) return;
    if (node.tag == 'tr') {
      rows.add([
        for (final cell
            in (node.children ?? const <md.Node>[]).whereType<md.Element>())
          if (cell.tag == 'td' || cell.tag == 'th') cell.textContent,
      ]);
    } else if (const {'table', 'thead', 'tbody', 'tfoot'}.contains(node.tag)) {
      for (final child in node.children ?? const <md.Node>[]) {
        visit(child);
      }
    }
  }

  for (final node in doc.parseLines(source.split('\n'))) {
    visit(node);
  }
  return rows;
}

String replyTableCsv(String source) {
  String escape(String text) {
    final safe = RegExp(r'^[=\t\r]|^[+@-][A-Za-z_]').hasMatch(text)
        ? "'$text"
        : text;
    return '"${safe.replaceAll('"', '""')}"';
  }

  return replyTableCells(
    source,
  ).map((row) => row.map(escape).join(',')).join('\r\n');
}

Future<void> _chooseCell(BuildContext context, String source) async {
  final cells = replyTableCells(source);
  final selected = await prism.showFormSheet<String>(
    context: context,
    builder: (context) => SizedBox(
      height: (MediaQuery.sizeOf(context).height * .62)
          .clamp(160, 500)
          .toDouble(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Text('复制单元格', style: prism.AppTextStyle.title2.of(context)),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: cells.length,
              itemBuilder: (_, index) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    for (final cell in cells[index])
                      SizedBox(
                        width: 124,
                        child: prism.TextButton(
                          onPressed: () => Navigator.pop(context, cell),
                          child: Text(
                            cell,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
  if (selected != null) await Clipboard.setData(ClipboardData(text: selected));
}

class _CopyReadingValue extends StatefulWidget {
  const _CopyReadingValue({required this.label, required this.value});
  final String label;
  final String Function() value;
  @override
  State<_CopyReadingValue> createState() => _CopyReadingValueState();
}

class _CopyReadingValueState extends State<_CopyReadingValue> {
  bool _copied = false;
  Timer? _timer;
  Future<void> _copy() async {
    final text = widget.value();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _timer?.cancel();
    setState(() => _copied = true);
    _timer = Timer(const Duration(seconds: 1), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ElasticControl(
    child: prism.TextButton(
      onPressed: _copy,
      child: Text(_copied ? '已复制' : widget.label),
    ),
  );
}

class _DisplayMath extends StatelessWidget {
  const _DisplayMath({
    required this.source,
    required this.style,
    required this.scheme,
  });
  final String source;
  final TextStyle style;
  final prism.ColorScheme scheme;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(
      color: scheme.primary.withValues(alpha: .04),
      shape: prism.AppShape.md,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 13),
          child: _formula(source, style, MathStyle.display),
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: _CopyReadingValue(label: '复制 LaTeX', value: () => source),
        ),
      ],
    ),
  );
}

class _CodeBlock extends StatefulWidget {
  const _CodeBlock({
    required this.part,
    required this.scheme,
    required this.rendersGraph,
    required this.reasoning,
  });

  final ReplyPart part;
  final prism.ColorScheme scheme;
  final bool rendersGraph;
  final bool reasoning;

  @override
  State<_CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<_CodeBlock> {
  bool _copied = false, _saving = false;
  String? _saveError;
  bool _source = false, _wrap = false;
  Timer? _timer;
  String? _lastSource;
  String? _lastLanguage;
  List<syntax.Node>? _nodes;

  Future<void> _copy() async {
    final text = widget.part.text;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _timer?.cancel();
    setState(() => _copied = true);
    _timer = Timer(const Duration(seconds: 1), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Future<void> _saveDiagram() async {
    if (_saving) return;
    final data = mermaidFlowchartSvg(widget.part.text);
    if (data == null) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await FilePicker.platform.saveFile(
        fileName: '流程图.svg',
        bytes: Uint8List.fromList(utf8.encode(data)),
      );
    } catch (_) {
      if (mounted) setState(() => _saveError = '无法保存流程图');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _enlargeDiagram() => prism.showFormSheet<void>(
    context: context,
    builder: (context) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (prism.ScaffoldSurface.of(context).hasDragHandle)
          const Center(child: prism.SheetDragHandle()),
        MermaidFlowchart(
          source: widget.part.text,
          scheme: widget.scheme,
          maxHeight: (MediaQuery.sizeOf(context).height * .63)
              .clamp(120, 580)
              .toDouble(),
          fallback: const Text('此图仅支持查看源码'),
        ),
      ],
    ),
  );

  Future<void> _saveSource() async {
    if (_saving) return;
    final extension = switch (widget.part.language.toLowerCase()) {
      'dart' => 'dart',
      'python' || 'py' => 'py',
      'javascript' || 'js' => 'js',
      'typescript' || 'ts' => 'ts',
      'cpp' || 'c++' => 'cpp',
      'c' ||
      'cs' ||
      'java' ||
      'kt' ||
      'go' ||
      'rs' ||
      'html' ||
      'css' ||
      'sql' ||
      'json' ||
      'xml' ||
      'yaml' ||
      'sh' ||
      'swift' => widget.part.language.toLowerCase(),
      'mermaid' => 'mmd',
      _ => 'txt',
    };
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      await FilePicker.platform.saveFile(
        fileName: '代码.$extension',
        bytes: Uint8List.fromList(utf8.encode(widget.part.text)),
      );
    } catch (_) {
      if (mounted) setState(() => _saveError = '无法保存源码');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  List<syntax.Node>? _parsed(String source, String lang) {
    if (source == _lastSource && lang == _lastLanguage) return _nodes;
    _lastSource = source;
    _lastLanguage = lang;
    return _nodes = _highlight(source, lang);
  }

  @override
  Widget build(BuildContext context) {
    final part = widget.part;
    final scheme = widget.scheme;
    final graph = widget.rendersGraph && !_source;
    final label = part.language.isEmpty ? '代码' : part.language;
    final decoration = prism.LiquidGlassStyle.lerp(
      prism.LiquidGlassStyle.regular(scheme),
      prism.LiquidGlassStyle.tinted(scheme, scheme.primary),
      0.10,
    );
    final contents = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: scheme.onSurface.withValues(alpha: .035),
            border: Border(
              bottom: BorderSide(
                color: scheme.onSurface.withValues(alpha: .11),
                width: .75,
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(13, 1, 5, 1),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final language = Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: prism.AppTextStyle.caption1
                      .of(context, emphasized: true)
                      .copyWith(
                        color: scheme.onSurfaceVariant,
                        letterSpacing: .45,
                      ),
                );
                final actions = Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (widget.rendersGraph)
                      prism.TextButton(
                        onPressed: () => setState(() => _source = !_source),
                        child: Text(_source ? '流程图' : '源码'),
                      ),
                    prism.TextButton(
                      onPressed: () => unawaited(_copy()),
                      child: Text(_copied ? '已复制' : '复制代码'),
                    ),
                    if (graph && !widget.reasoning) ...[
                      prism.TextButton(
                        onPressed: _enlargeDiagram,
                        child: const Text('放大'),
                      ),
                      prism.TextButton(
                        onPressed: _saving ? null : _saveDiagram,
                        child: const Text('保存 SVG'),
                      ),
                    ],
                    if (!graph && part.closed)
                      prism.TextButton(
                        key: const ValueKey('code-wrap-toggle'),
                        onPressed: () => setState(() => _wrap = !_wrap),
                        child: Text(_wrap ? '取消换行' : '自动换行'),
                      ),
                    if (!widget.reasoning && part.closed)
                      prism.TextButton(
                        onPressed: _saving ? null : _saveSource,
                        child: const Text('保存源码'),
                      ),
                  ],
                );
                final narrow =
                    constraints.maxWidth < 215 &&
                    (widget.rendersGraph ||
                        MediaQuery.textScalerOf(context).scale(14) > 19);
                return narrow
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: language,
                          ),
                          actions,
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(child: language),
                          Flexible(flex: 3, fit: FlexFit.loose, child: actions),
                        ],
                      );
              },
            ),
          ),
        ),
        if (_saveError case final error?)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
            child: Semantics(liveRegion: true, child: Text(error)),
          ),
        if (graph)
          MermaidFlowchart(
            source: part.text,
            scheme: scheme,
            fallback: Builder(builder: _code),
          )
        else
          _code(context),
      ],
    );
    // Reasoning already lives inside a glass pane; use one composited glass
    // layer there and a compact tinted surface for nested code.
    return widget.reasoning
        ? ClipRRect(
            borderRadius: const BorderRadius.all(Radius.circular(12)),
            child: ColoredBox(
              color: scheme.onSurface.withValues(alpha: .04),
              child: contents,
            ),
          )
        : prism.LiquidGlass(
            style: decoration,
            borderRadius: prism.AppRadius.lg,
            child: contents,
          );
  }

  Widget _code(BuildContext context) {
    final part = widget.part;
    final scheme = widget.scheme;
    if (part.text.length > 16000 || part.text.split('\n').length > 180) {
      return _LazyCodeBody(
        source: part.text,
        language: part.closed ? part.language : '',
        wrap: _wrap,
        scheme: scheme,
      );
    }
    const inset = EdgeInsetsDirectional.fromSTEB(13, 10, 13, 13);
    final code = prism.SelectionArea(
      child: Text.rich(
        TextSpan(
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 13,
            height: 1.5,
            color: scheme.onSurface,
          ),
          children: [
            if (part.closed && _parsed(part.text, part.language) != null)
              for (final node in _nodes!) _token(node, scheme)
            else
              TextSpan(text: part.text),
          ],
        ),
        softWrap: _wrap,
      ),
    );
    return _wrap
        ? Padding(padding: inset, child: code)
        : SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: inset,
            child: code,
          );
  }
}

/// True lazy vertical viewport for long **completed** snippets. Explicitly
/// preserve the original byte-for-byte text in the independent copy button;
/// split extreme single lines only for painted preview layout.
class _LazyCodeBody extends StatefulWidget {
  const _LazyCodeBody({
    required this.source,
    required this.language,
    required this.scheme,
    required this.wrap,
  });

  final String source, language;
  final bool wrap;
  final prism.ColorScheme scheme;

  @override
  State<_LazyCodeBody> createState() => _LazyCodeBodyState();
}

class _LazyCodeBodyState extends State<_LazyCodeBody> {
  final _scroll = ScrollController();
  late List<(String, int)> _rows;
  late List<(int, int, String)> _runs;
  late int _widest;

  void _indexRows() {
    final rows = <(String, int)>[];
    int maxWidth = 1;
    int offset = 0;
    for (final line in widget.source.split('\n')) {
      if (line.isEmpty) rows.add(('', offset));
      int start = 0;
      while (start < line.length) {
        var end = (start + 360).clamp(0, line.length).toInt();
        if (end < line.length) {
          final previous = line.codeUnitAt(end - 1);
          if (previous >= 0xd800 && previous <= 0xdbff) end++;
        }
        rows.add((line.substring(start, end), offset + start));
        if (end - start > maxWidth) maxWidth = end - start;
        start = end;
      }
      offset += line.length + 1;
    }
    _rows = rows;
    _widest = maxWidth;

    // Retain lexical state across block comments and strings. Index the
    // tokens once; only build styled spans for lines the viewport mounts.
    final runs = <(int, int, String)>[];
    var index = 0;
    void add(syntax.Node node, String? parentStyle) {
      final style = node.className ?? parentStyle;
      if (node.value case final text?) {
        final end = index + text.length;
        if (style != null && index < end) runs.add((index, end, style));
        index = end;
      }
      for (final child in node.children ?? const <syntax.Node>[]) {
        add(child, style);
      }
    }

    for (final root
        in _highlight(widget.source, widget.language) ??
            const <syntax.Node>[]) {
      add(root, null);
    }
    _runs = index == widget.source.length ? runs : const [];
  }

  Widget _line(int i) {
    final (text, start) = _rows[i];
    final style = TextStyle(
      fontFamily: 'monospace',
      fontSize: 13,
      height: 1.45,
      color: widget.scheme.onSurface,
    );
    if (_runs.isEmpty || text.isEmpty) {
      return Text(
        text,
        maxLines: widget.wrap ? null : 1,
        softWrap: widget.wrap,
        style: style,
      );
    }
    final end = start + text.length;
    var lo = 0, hi = _runs.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (_runs[mid].$2 <= start) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final spans = <InlineSpan>[];
    var cursor = start;
    for (var i = lo; i < _runs.length && _runs[i].$1 < end; i++) {
      final (from, to, role) = _runs[i];
      final a = from.clamp(cursor, end);
      final b = to.clamp(a, end);
      if (a > cursor) {
        spans.add(TextSpan(text: text.substring(cursor - start, a - start)));
      }
      if (b > a) {
        spans.add(
          TextSpan(
            text: text.substring(a - start, b - start),
            style: _syntaxStyle(role, widget.scheme),
          ),
        );
      }
      cursor = b;
    }
    if (end > cursor) spans.add(TextSpan(text: text.substring(cursor - start)));
    return Text.rich(
      TextSpan(children: spans),
      maxLines: widget.wrap ? null : 1,
      softWrap: widget.wrap,
      style: style,
    );
  }

  @override
  void initState() {
    super.initState();
    _indexRows();
  }

  @override
  void didUpdateWidget(_LazyCodeBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        oldWidget.language != widget.language) {
      _indexRows();
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.textScalerOf(context).scale(13);
    final rowHeight = size * 1.58;
    return LayoutBuilder(
      builder: (context, box) {
        final contentWidth = (_widest * size + 26)
            .clamp(box.maxWidth, double.infinity)
            .toDouble();
        final rows = ListView.builder(
          key: const ValueKey('lazy-code-viewport'),
          controller: _scroll,
          primary: false,
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemExtent: widget.wrap ? null : rowHeight,
          itemCount: _rows.length,
          itemBuilder: (_, i) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13),
            child: _line(i),
          ),
        );
        return SizedBox(
          height: (_rows.length * rowHeight + 20).clamp(56.0, 340.0).toDouble(),
          child: RawScrollbar(
            controller: _scroll,
            radius: const Radius.circular(4),
            padding: const EdgeInsets.symmetric(horizontal: 3),
            thumbColor: widget.scheme.onSurface.withValues(alpha: .3),
            notificationPredicate: (note) => note.metrics.axis == Axis.vertical,
            child: widget.wrap
                ? rows
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    primary: false,
                    child: SizedBox(width: contentWidth, child: rows),
                  ),
          ),
        );
      },
    );
  }
}

List<syntax.Node>? _highlight(String source, String language) {
  if (source.isEmpty || source.length > 36000 || language.isEmpty) return null;
  final lang = switch (language.toLowerCase()) {
    'js' || 'jsx' => 'javascript',
    'ts' || 'tsx' => 'typescript',
    'py' => 'python',
    'sh' || 'shell' || 'zsh' => 'bash',
    'c++' || 'cc' || 'cxx' => 'cpp',
    'html' || 'svg' => 'xml',
    'rs' => 'rust',
    'yml' => 'yaml',
    final other => other,
  };
  try {
    return syntax.highlight.parse(source, language: lang).nodes;
  } on Object {
    return null;
  }
}

TextSpan _token(syntax.Node node, prism.ColorScheme scheme) => TextSpan(
  text: node.value,
  style: _syntaxStyle(node.className, scheme),
  children: node.children?.map((child) => _token(child, scheme)).toList(),
);

TextStyle? _syntaxStyle(String? role, prism.ColorScheme scheme) {
  final color = switch (role) {
    'keyword' || 'selector-tag' || 'literal' || 'meta' => scheme.primary,
    'string' || 'regexp' || 'built_in' => scheme.tertiary,
    'number' || 'symbol' || 'bullet' || 'attr' => scheme.secondary,
    'comment' || 'quote' => scheme.onSurfaceVariant,
    'title' || 'type' || 'function' || 'tag' => scheme.primary,
    'addition' => scheme.tertiary,
    'deletion' => scheme.error,
    _ => null,
  };
  return color == null
      ? null
      : TextStyle(
          color: color,
          fontWeight: role == 'keyword' ? FontWeight.w600 : null,
          fontStyle: role == 'comment' ? FontStyle.italic : null,
        );
}
