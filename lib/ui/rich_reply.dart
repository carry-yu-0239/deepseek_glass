import 'dart:async';

import 'package:flutter/material.dart' as material;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:highlight/highlight.dart' as syntax;
import 'package:markdown/markdown.dart' as md;
import 'package:prism_ui/prism_ui.dart' as prism;

import 'appearance_scope.dart';
import 'prism_motion.dart';
import 'rich_flowchart.dart';

enum ReplyPartKind { markdown, table, code, equation }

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
    if (complexMarkdown.hasMatch(text)) {
      parts.add(ReplyPart(offsets[plainStart], ReplyPartKind.markdown, text));
      return;
    }
    final blankLines = RegExp(r'\n[ \t]*\n(?:[ \t]*\n)*');
    int start = 0;
    void append(int end) {
      final segment = text.substring(start, end);
      if (segment.trim().isNotEmpty) {
        parts.add(
          ReplyPart(
            offsets[plainStart] + start,
            ReplyPartKind.markdown,
            segment,
          ),
        );
      }
    }

    for (final blank in blankLines.allMatches(text)) {
      append(blank.start);
      start = blank.end;
    }
    append(text.length);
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

class RichReply extends StatefulWidget {
  const RichReply({
    super.key,
    required this.text,
    required this.scheme,
    required this.streaming,
    required this.onOpen,
    this.reasoning = false,
  });

  final String text;
  final prism.ColorScheme scheme;
  final bool streaming;
  final ValueChanged<String?> onOpen;
  final bool reasoning;

  @override
  State<RichReply> createState() => _RichReplyState();
}

class _RichReplyState extends State<RichReply> {
  late String _shown = widget.text;
  Timer? _revealTimer;
  bool _reducedMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reducedMotion = MediaQuery.disableAnimationsOf(context);
    if (_reducedMotion) {
      _revealTimer?.cancel();
      _revealTimer = null;
      _shown = widget.text;
    }
  }

  @override
  void didUpdateWidget(RichReply oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.streaming ||
        _reducedMotion ||
        !widget.text.startsWith(_shown)) {
      _revealTimer?.cancel();
      _revealTimer = null;
      _shown = widget.text;
      return;
    }
    if (_shown.length == widget.text.length || _revealTimer != null) return;
    _revealTimer = Timer.periodic(const Duration(milliseconds: 24), (timer) {
      final target = widget.text;
      final remaining = target.length - _shown.length;
      // Ease tiny packets into the next paragraph; large responses retain
      // their throughput. Never leave a UTF-16 surrogate split on screen.
      int end = remaining <= 6
          ? target.length
          : _shown.length + (remaining / 2).ceil();
      if (end < target.length) {
        final previous = target.codeUnitAt(end - 1);
        if (previous >= 0xd800 && previous <= 0xdbff) end += 1;
      }
      setState(() => _shown = target.substring(0, end));
      if (end == target.length) {
        timer.cancel();
        _revealTimer = null;
      }
    });
  }

  @override
  void dispose() {
    _revealTimer?.cancel();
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
    return LayoutBuilder(
      builder: (context, size) {
        final width = size.hasBoundedWidth ? size.maxWidth : 420.0;
        final parts = splitRichReply(_shown);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, part) in parts.indexed)
              PrismPresence(
                key: ValueKey((part.offset, part.kind)),
                token: part.offset,
                animateOnMount: widget.streaming && index >= parts.length - 3,
                child: Padding(
                  padding: EdgeInsets.only(
                    bottom: index + 1 == parts.length
                        ? 0
                        : switch (part.kind) {
                            ReplyPartKind.markdown => widget.reasoning ? 9 : 13,
                            ReplyPartKind.table ||
                            ReplyPartKind.code ||
                            ReplyPartKind.equation => 16,
                          },
                  ),
                  child: switch (part.kind) {
                    ReplyPartKind.markdown || ReplyPartKind.table => _Prose(
                      source: part.text,
                      scheme: widget.scheme,
                      textStyle: style,
                      width: width,
                      onOpen: widget.onOpen,
                      reasoning: widget.reasoning,
                      table: part.kind == ReplyPartKind.table,
                    ),
                    ReplyPartKind.equation => _DisplayMath(
                      source: part.text,
                      style: style,
                      scheme: widget.scheme,
                    ),
                    ReplyPartKind.code => _CodeBlock(
                      part: part,
                      scheme: widget.scheme,
                      reasoning: widget.reasoning,
                      rendersGraph:
                          part.closed &&
                          part.language.toLowerCase() == 'mermaid',
                    ),
                  },
                ),
              ),
          ],
        );
      },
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
  });

  final String source;
  final prism.ColorScheme scheme;
  final TextStyle textStyle;
  final double width;
  final ValueChanged<String?> onOpen;
  final bool reasoning;
  final bool table;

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
        inlineSyntaxes: [_MathSyntax()],
        builders: {'glass-math': _InlineMathBuilder(width, textStyle)},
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
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 13),
        child: _formula(source, style, MathStyle.display),
      ),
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
  bool _copied = false;
  bool _source = false;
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
        if (graph)
          MermaidFlowchart(
            source: part.text,
            scheme: scheme,
            fallback: _code(context),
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
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsetsDirectional.fromSTEB(13, 10, 13, 13),
      child: prism.SelectionArea(
        child: Text.rich(
          TextSpan(
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 13,
              height: 1.5,
              color: scheme.onSurface,
            ),
            children: [
              if (_parsed(part.text, part.language) case final nodes?)
                for (final node in nodes) _token(node, scheme)
              else
                TextSpan(text: part.text),
            ],
          ),
          softWrap: false,
        ),
      ),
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

TextSpan _token(syntax.Node node, prism.ColorScheme scheme) {
  final role = node.className;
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
  return TextSpan(
    text: node.value,
    style: color == null
        ? null
        : TextStyle(
            color: color,
            fontWeight: role == 'keyword' ? FontWeight.w600 : null,
            fontStyle: role == 'comment' ? FontStyle.italic : null,
          ),
    children: node.children?.map((child) => _token(child, scheme)).toList(),
  );
}
