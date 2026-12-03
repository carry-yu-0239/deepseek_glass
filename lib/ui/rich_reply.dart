import 'dart:async';

import 'package:flutter/material.dart' as material;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:highlight/highlight.dart' as syntax;
import 'package:markdown/markdown.dart' as md;
import 'package:prism_ui/prism_ui.dart' as prism;

import 'prism_motion.dart';
import 'rich_flowchart.dart';

enum ReplyPartKind { markdown, code, equation }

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
  });

  final String text;
  final prism.ColorScheme scheme;
  final bool streaming;
  final ValueChanged<String?> onOpen;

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
    final style = prism.AppTextStyle.body
        .of(context)
        .copyWith(color: widget.scheme.onSurface);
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
                    bottom: index + 1 < parts.length ? 10 : 0,
                  ),
                  child: switch (part.kind) {
                    ReplyPartKind.markdown => _Prose(
                      source: part.text,
                      scheme: widget.scheme,
                      textStyle: style,
                      width: width,
                      onOpen: widget.onOpen,
                    ),
                    ReplyPartKind.equation => _DisplayMath(
                      source: part.text,
                      style: style,
                    ),
                    ReplyPartKind.code => _CodeBlock(
                      part: part,
                      scheme: widget.scheme,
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
  });

  final String source;
  final prism.ColorScheme scheme;
  final TextStyle textStyle;
  final double width;
  final ValueChanged<String?> onOpen;

  @override
  Widget build(BuildContext context) => material.Material(
    type: material.MaterialType.transparency,
    child: MarkdownBody(
      data: source,
      selectable: true,
      onTapLink: (_, href, title) => onOpen(href),
      inlineSyntaxes: [_MathSyntax()],
      builders: {'glass-math': _InlineMathBuilder(width, textStyle)},
      sizedImageBuilder: (image) => prism.TextButton(
        onPressed: () => onOpen(image.uri.toString()),
        child: Text(
          image.alt?.trim().isNotEmpty == true ? image.alt! : '打开图片',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      styleSheet: MarkdownStyleSheet.fromTheme(material.Theme.of(context))
          .copyWith(
            p: textStyle,
            code: TextStyle(fontFamily: 'monospace', color: scheme.onSurface),
            codeblockDecoration: ShapeDecoration(
              color: scheme.surfaceContainerHighest,
              shape: prism.AppShape.md,
            ),
          ),
    ),
  );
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
  const _DisplayMath({required this.source, required this.style});
  final String source;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: _formula(source, style, MathStyle.display),
    ),
  );
}

class _CodeBlock extends StatefulWidget {
  const _CodeBlock({
    required this.part,
    required this.scheme,
    required this.rendersGraph,
  });

  final ReplyPart part;
  final prism.ColorScheme scheme;
  final bool rendersGraph;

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
    return prism.LiquidGlass(
      style: decoration,
      borderRadius: prism.AppRadius.lg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 3, 6, 3),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: prism.AppTextStyle.caption1
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ),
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
      ),
    );
  }

  Widget _code(BuildContext context) {
    final part = widget.part;
    final scheme = widget.scheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsetsDirectional.fromSTEB(12, 3, 12, 12),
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
