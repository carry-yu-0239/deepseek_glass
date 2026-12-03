import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart' as material;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:prism_ui/icons/icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/chat_message.dart';
import 'glass_chip.dart';
import 'prism_motion.dart';

class MessageBubble extends StatefulWidget {
  const MessageBubble({
    required this.message,
    required this.scheme,
    this.onRetry,
    this.onContinue,
    this.onEdit,
  });
  final ChatMessage message;
  final prism.ColorScheme scheme;
  final VoidCallback? onRetry, onContinue, onEdit;
  @override
  State<MessageBubble> createState() => MessageBubbleState();
}

class MessageBubbleState extends State<MessageBubble> {
  bool _showThinking = false;
  bool _showSources = false;
  bool _copied = false;
  Timer? _copyTimer;
  String? _parsedSource;
  List<String> _code = const [];

  List<String> _codeBlocks(String source) {
    if (source == _parsedSource) return _code;
    _parsedSource = source;
    if (!source.contains('```') && !source.contains('~~~'))
      return _code = const [];
    final document = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored);
    final blocks = <String>[];
    void scan(md.Node node) {
      if (node is! md.Element) return;
      if (node.tag == 'pre' && node.textContent.isNotEmpty) {
        blocks.add(node.textContent);
        return;
      }
      node.children?.forEach(scan);
    }

    document.parse(source).forEach(scan);
    return _code = blocks;
  }

  static const _urlSchemes = {'http', 'https'};

  void _open(String? url) {
    final uri = Uri.tryParse(url ?? '');
    if (uri != null && uri.hasAuthority && _urlSchemes.contains(uri.scheme)) {
      unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
    }
  }

  Future<void> _copy(String content) async {
    await Clipboard.setData(ClipboardData(text: content));
    if (!mounted) return;
    _copyTimer?.cancel();
    setState(() => _copied = true);
    _copyTimer = Timer(const Duration(seconds: 1), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message, scheme = widget.scheme;
    final glass = prism.LiquidGlassStyle.pill(scheme);
    final caption = prism.AppTextStyle.caption1
        .of(context)
        .copyWith(color: scheme.onSurfaceVariant);
    if (message.isUser)
      return Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 12, left: 36),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              prism.LiquidGlass(
                style: prism.LiquidGlassStyle.lerp(
                  prism.LiquidGlassStyle.regular(scheme),
                  prism.LiquidGlassStyle.tinted(scheme, scheme.primary),
                  .24,
                ),
                borderRadius: prism.AppRadius.lg,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 15,
                    vertical: 11,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final file in message.attachments)
                        Text(
                          file,
                          style: caption,
                          overflow: TextOverflow.ellipsis,
                        ),
                      if (message.content.isNotEmpty)
                        Text(
                          message.content,
                          style: prism.AppTextStyle.body
                              .of(context)
                              .copyWith(color: scheme.onSurface),
                        ),
                    ],
                  ),
                ),
              ),
              if (widget.onEdit != null)
                prism.IconButton(
                  tooltip: '编辑提问',
                  onPressed: widget.onEdit,
                  icon: const GlyphIcon(ChatGlyphs.edit),
                ),
            ],
          ),
        ),
      );
    final generating =
        message.status == MessageStatus.pending ||
        message.status == MessageStatus.streaming;
    final code = generating ? const <String>[] : _codeBlocks(message.content);
    final thought = message.blocks
        .where((b) => b['type'] == 'thinking')
        .map((b) => b['thinking']?.toString() ?? '')
        .where((text) => text.trim().isNotEmpty)
        .join('\n\n');
    final sources = <String, String>{};
    void addSource(Object? value) {
      if (value is! Map) return;
      final url = value['url'];
      if (url is! String) return;
      final uri = Uri.tryParse(url);
      if (uri == null || !uri.hasAuthority || !_urlSchemes.contains(uri.scheme))
        return;
      final document = value['content'];
      final title =
          value['title'] ?? (document is Map ? document['title'] : null);
      sources.putIfAbsent(
        url,
        () => title is String && title.trim().isNotEmpty ? title : uri.host,
      );
    }

    for (final block in message.blocks) {
      if (block['type'] == 'text' && block['citations'] is List) {
        for (final source in block['citations'] as List) {
          addSource(source);
        }
      }
      if (block['type'] == 'web_search_tool_result' &&
          block['content'] is List) {
        for (final source in block['content'] as List) {
          addSource(source);
        }
      }
      if (block['type'] == 'web_fetch_tool_result') addSource(block['content']);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 10, top: 1),
            child: prism.LiquidGlass(
              style: glass,
              borderRadius: prism.AppRadius.sm,
              child: SizedBox(
                width: 30,
                height: 30,
                child: Center(
                  child: GlyphIcon(
                    ChatGlyphs.sparkle,
                    size: 17,
                    color: scheme.primary,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'DeepSeek',
                  style: prism.AppTextStyle.caption1
                      .of(context, emphasized: true)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
                const SizedBox(height: 5),
                if (thought.isNotEmpty) ...[
                  GlassChip(
                    label: _showThinking
                        ? '收起思考'
                        : (generating ? '正在思考' : '查看思考'),
                    onTap: () => setState(() => _showThinking = !_showThinking),
                    glass: glass,
                  ),
                  if (_showThinking)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        thought,
                        style: prism.AppTextStyle.footnote.of(context),
                      ),
                    ),
                ],
                if (message.content.isEmpty && generating)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 8),
                    child: prism.ActivityIndicator(
                      size: 22,
                      semanticLabel: '正在生成',
                    ),
                  )
                else if (message.content.isNotEmpty)
                  material.Material(
                    type: material.MaterialType.transparency,
                    child: MarkdownBody(
                      data: message.content,
                      selectable: true,
                      onTapLink: (_, href, title) => _open(href),
                      sizedImageBuilder: (image) => prism.TextButton(
                        onPressed: () => _open(image.uri.toString()),
                        child: Text(
                          image.alt?.trim().isNotEmpty == true
                              ? image.alt!
                              : '打开图片',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      styleSheet:
                          MarkdownStyleSheet.fromTheme(
                            material.Theme.of(context),
                          ).copyWith(
                            p: prism.AppTextStyle.body
                                .of(context)
                                .copyWith(color: scheme.onSurface),
                            code: TextStyle(
                              fontFamily: 'monospace',
                              color: scheme.onSurface,
                            ),
                            codeblockDecoration: ShapeDecoration(
                              color: scheme.surfaceContainerHighest,
                              shape: prism.AppShape.md,
                            ),
                          ),
                    ),
                  ),
                if (sources.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  GlassChip(
                    label: _showSources ? '收起来源' : '来源 ${sources.length}',
                    onTap: () => setState(() => _showSources = !_showSources),
                    glass: glass,
                  ),
                  if (_showSources)
                    for (final entry in sources.entries)
                      prism.TextButton(
                        onPressed: () => _open(entry.key),
                        child: Text(
                          entry.value,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                ],
                if (!generating) ...[
                  if (message.status == MessageStatus.interrupted ||
                      message.status == MessageStatus.failed)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(switch (message.stopReason) {
                        'max_tokens' => '已达输出上限',
                        'stopped' => '已停止',
                        _ =>
                          message.status == MessageStatus.interrupted
                              ? '回复已中断'
                              : '生成失败',
                      }, style: caption),
                    ),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (widget.onContinue != null)
                        GlassChip(
                          label: '继续生成',
                          onTap: widget.onContinue!,
                          glass: glass,
                        ),
                      if (message.content.isNotEmpty)
                        prism.IconButton(
                          tooltip: _copied ? '已复制' : '复制回复',
                          icon: GlyphIcon(_copied ? Glyphs.check : Glyphs.copy),
                          onPressed: () => _copy(message.content),
                        ),
                      for (var i = 0; i < code.length; i++)
                        GlassChip(
                          label: code.length == 1 ? '复制代码' : '复制代码 ${i + 1}',
                          onTap: () => _copy(code[i]),
                          glass: glass,
                        ),
                      if (widget.onRetry != null)
                        prism.TextButton(
                          onPressed: widget.onRetry,
                          child: const Text('重新生成'),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
