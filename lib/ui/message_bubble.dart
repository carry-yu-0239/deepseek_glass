import 'dart:async';
import 'package:file_picker/file_picker.dart' show PlatformFile;

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:prism_ui/icons/icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/chat_message.dart';
import '../models/message_quote.dart';
import '../models/reading_metrics.dart';
import '../models/content_anchor.dart';
import '../models/draft_snapshot.dart';
import '../models/request_evidence.dart';
import '../models/project_citation.dart';
import 'appearance_scope.dart';
import 'attachment_preview.dart';
import 'glass_chip.dart';
import 'glass_controls.dart';
import 'prism_motion.dart';
import 'rich_reply.dart';

typedef _ReplyAction = ({
  String label,
  Glyph glyph,
  VoidCallback run,
  Key? key,
});

class MessageBubble extends StatefulWidget {
  const MessageBubble({
    required this.message,
    required this.scheme,
    this.historyHit,
    this.readingStart,
    this.onReadingAnchor,
    this.onQuote,
    this.onSaveKnowledge,
    this.onStudy,
    this.onLessonNote,
    this.savedVersions = const {},
    this.onOpenQuote,
    this.onCopyLocation,
    this.quoteAvailable,
    this.onRetry,
    this.onRetryOriginal,
    this.onContinue,
    this.onSelectVersion,
    this.onProjectCitation,
    this.onClassroomCitation,
    this.onEdit,
    this.onSpeak,
    this.speaking = false,
    this.sourceRestricted = false,
    this.liveStatus,
    this.resolveSentAttachment,
    this.onReuseAttachment,
  });
  final ChatMessage message;
  final HistoryHit? historyHit;
  final int? readingStart;
  final ValueChanged<int>? onReadingAnchor;
  final VoidCallback? onQuote, onSaveKnowledge;
  final ValueChanged<ChatMessage>? onStudy, onLessonNote;
  final Set<String> savedVersions;
  final Future<void> Function()? onCopyLocation;
  final ValueChanged<MessageQuote>? onOpenQuote;
  final bool Function(MessageQuote)? quoteAvailable;
  final prism.ColorScheme scheme;
  final VoidCallback? onRetry, onRetryOriginal, onContinue, onEdit, onSpeak;
  final ValueChanged<String>? onSelectVersion;
  final ValueChanged<ProjectCitation>? onProjectCitation;
  final void Function(String, ClassroomEvidenceBinding, DraftClassroomQuote?)?
  onClassroomCitation;
  final bool speaking, sourceRestricted;
  // Optional independently updated phase and timing, shown by the badge.
  final Widget? liveStatus;
  final PlatformFile? Function(String label)? resolveSentAttachment;
  final Future<void> Function(String label)? onReuseAttachment;
  @override
  State<MessageBubble> createState() => MessageBubbleState();
}

class MessageBubbleState extends State<MessageBubble> {
  ChatMessage? _inspectedReply;
  bool _showThinking = false;
  bool _showSources = false;
  String? _linkError;
  bool _copied = false;
  Timer? _copyTimer;
  List<Map<String, dynamic>>? _cachedBlocks;
  List<String> _thoughts = const [];
  String? _joinedThought;
  bool _hasThought = false;
  final _sources = <String, String>{};
  static const _readGlyph = Glyph([
    GlyphPath('M4 9 H8 L12 5 V19 L8 15 H4 Z', role: GlyphRole.line),
    GlyphPath('M15 9 Q18 12 15 15 M18 6 Q23 12 18 18', role: GlyphRole.line),
  ]);
  static const _quoteGlyph = Glyph([
    GlyphPath(
      'M9.5 6 C6 7.5 5 10 5 13 V17 H10 V12 H5.2 M18.5 6 C15 7.5 14 10 14 13 V17 H19 V12 H14.2',
      role: GlyphRole.line,
    ),
  ]);
  static const _refreshGlyph = Glyph([
    GlyphPath('M20 11 A8 8 0 1 0 18 17.5 M20 5 V11 H14', role: GlyphRole.line),
  ]);
  static const _bookmarkGlyph = Glyph([
    GlyphPath(
      'M6 5 Q6 4 7 4 H17 Q18 4 18 5 V20 L12 16 L6 20 Z',
      role: GlyphRole.line,
    ),
  ]);
  static const _linkGlyph = Glyph([
    GlyphPath(
      'M10 8 L12.5 5.5 A4.25 4.25 0 0 1 18.5 11.5 L16 14 M8 10 L5.5 12.5 A4.25 4.25 0 0 0 11.5 18.5 L14 16 M9 15 L15 9',
      role: GlyphRole.line,
    ),
  ]);
  static const _moreHorizontal = Glyph([
    GlyphCircle(5, 12, 1.5, solid: true),
    GlyphCircle(12, 12, 1.5, solid: true),
    GlyphCircle(19, 12, 1.5, solid: true),
  ]);
  static const _detailsGlyph = Glyph([
    GlyphCircle(12, 12, 8.2, role: GlyphRole.line),
    GlyphPath('M12 11 V16', role: GlyphRole.line),
    GlyphCircle(12, 8.1, 1, solid: true),
  ]);
  static const _actionTarget = 48.0;
  static const _urlSchemes = {'http', 'https'};

  Future<void> _open(String? url) async {
    final uri = Uri.tryParse(url ?? '');
    if (uri == null ||
        !uri.hasAuthority ||
        uri.userInfo.isNotEmpty ||
        !_urlSchemes.contains(uri.scheme))
      return;
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Do not surface provider URL strings or platform error dumps.
    }
    if (mounted) setState(() => _linkError = opened ? null : '无法打开链接');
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

  void _updateMetadata(List<Map<String, dynamic>> blocks) {
    if (identical(blocks, _cachedBlocks)) return;
    _cachedBlocks = blocks;
    final nextThoughts = <String>[];
    for (final block in blocks) {
      if (block['type'] != 'thinking') continue;
      if (block['thinking'] case final String text
          when text.trim().isNotEmpty) {
        nextThoughts.add(text);
      }
    }
    if (nextThoughts.length != _thoughts.length ||
        Iterable<int>.generate(
          nextThoughts.length,
        ).any((i) => _thoughts[i] != nextThoughts[i])) {
      _joinedThought = null;
      _thoughts = nextThoughts;
    }
    _hasThought = _thoughts.isNotEmpty;
    _sources.clear();
    void addSource(Object? value) {
      if (value is! Map) return;
      final url = value['url'];
      if (url is! String) return;
      final uri = Uri.tryParse(url);
      if (uri == null ||
          !uri.hasAuthority ||
          uri.userInfo.isNotEmpty ||
          !_urlSchemes.contains(uri.scheme))
        return;
      final document = value['content'];
      final title =
          value['title'] ?? (document is Map ? document['title'] : null);
      _sources.putIfAbsent(
        url,
        () => title is String && title.trim().isNotEmpty ? title : uri.host,
      );
    }

    for (final block in blocks) {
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
  }

  static String _dateLabel(DateTime date) {
    final time = date.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${time.month}月${time.day}日 ${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  Future<void> _userActions(ChatMessage message) async {
    final selection = await prism.showFloatingDialog<String>(
      context: context,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          prism.TextButton(
            onPressed: () => Navigator.pop(context, 'copy'),
            child: const Text('复制提问'),
          ),
          if (widget.onEdit != null)
            prism.TextButton(
              onPressed: () => Navigator.pop(context, 'edit'),
              child: const Text('编辑提问'),
            ),
          if (widget.onQuote != null)
            prism.TextButton(
              onPressed: () => Navigator.pop(context, 'quote'),
              child: const Text('引用提问'),
            ),
          if (widget.onCopyLocation != null)
            prism.TextButton(
              onPressed: () => Navigator.pop(context, 'link'),
              child: const Text('复制定位链接'),
            ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text('发送于 ${_dateLabel(message.createdAt)}'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (selection == 'copy') {
      await _copy(message.content);
    } else if (selection == 'edit') {
      widget.onEdit?.call();
    } else if (selection == 'quote') {
      widget.onQuote?.call();
    } else if (selection == 'link') {
      await widget.onCopyLocation?.call();
    }
  }

  @override
  void didUpdateWidget(MessageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.id != widget.message.id ||
        oldWidget.message.versionId != widget.message.versionId) {
      _inspectedReply = null;
      _showThinking = false;
      _showSources = false;
      _linkError = null;
    }
  }

  void _inspectVersion() {
    final replies = widget.message.previousReplies;
    final at = replies.indexWhere(
      (item) => item.versionId == _inspectedReply?.versionId,
    );
    setState(() {
      _showThinking = false;
      _showSources = false;
      _inspectedReply = at + 1 < replies.length
          ? replies[at + 1].restore()
          : null;
    });
  }

  Future<void> _showRequestDetails(ChatMessage message) async {
    final config = message.effectiveGeneration ?? message.generation;
    if (config == null) return;
    final used = message.usage;
    final when = message.createdAt.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    await prism.showFormSheet<void>(
      context: context,
      builder: (context) => SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('回复详情', style: prism.AppTextStyle.headline.of(context)),
              const SizedBox(height: 8),
              Text(config.isPro ? 'DeepSeek V4 Pro' : 'DeepSeek Flash'),
              Text(
                config.thinking
                    ? '推理：${switch (config.effort) {
                        'low' => '低',
                        'max' => '最高',
                        _ => '高',
                      }}'
                    : '推理：关',
              ),
              Text('联网：${config.search ? '开' : '关'}'),
              if (config.maxTokens case final limit?) Text('输出上限：$limit Token'),
              Text(
                '${when.month}月${when.day}日 ${two(when.hour)}:${two(when.minute)}',
              ),
              if (message.firstResponseMs case final delay?)
                Text('本次首字：${(delay / 1000).toStringAsFixed(2)} 秒'),
              if (message.content.length >= 800)
                Text('预计阅读 ${estimatedReadingMinutes(message.content)} 分钟'),
              if (message.projectCitations.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text('项目资料'),
                for (final citation in message.projectCitations)
                  ElasticControl(
                    child: prism.TextButton(
                      onPressed: widget.onProjectCitation == null
                          ? null
                          : () => widget.onProjectCitation!(citation),
                      child: Text(
                        '[${citation.label}] ${citation.name} · 摘录 ${citation.passage}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
              ],
              if (message.requestEvidence?.classroom case final proof?
                  when proof.citations.isNotEmpty) ...[
                const SizedBox(height: 8),
                const Text('本轮课堂资料'),
                if (message.classroomManifest case final manifest?
                    when manifest.roomId == proof.classroomId) ...[
                  for (final excerpt in manifest.excerpts)
                    if (proof.citations.contains(excerpt.range.snippetId))
                      ElasticControl(
                        child: prism.TextButton(
                          onPressed: widget.onClassroomCitation == null
                              ? null
                              : () => widget.onClassroomCitation!(
                                  excerpt.range.snippetId,
                                  proof,
                                  excerpt.range,
                                ),
                          child: Text(
                            '[${excerpt.range.snippetId}] ${excerpt.label}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                ] else
                  Text(proof.citations.map((id) => '[$id]').join('  ')),
              ],
              if (message.classroomManifest?.review case final review?) ...[
                const SizedBox(height: 8),
                const Text('复习覆盖'),
                if (review.buckets.isNotEmpty)
                  Text(
                    '请求 ${two(review.buckets.first.start.toLocal().hour)}:${two(review.buckets.first.start.toLocal().minute)}'
                    '–${two(review.buckets.last.end.toLocal().hour)}:${two(review.buckets.last.end.toLocal().minute)}',
                  ),
                Text('转录摘录 ${review.included}/${review.available} 段'),
                if (review.available == 0)
                  const Text('范围内没有可核验的转录')
                else if (review.emptyBuckets > 0)
                  Text('${review.emptyBuckets} 个时段没有可用转录'),
                if (review.knownGaps > 0)
                  Text('该范围内有 ${review.knownGaps} 段已知缺口'),
                if (review.boundaryOmitted > 0)
                  Text('${review.boundaryOmitted} 段跨越请求边界，未带入'),
              ],
              if (message.classroomCoverage case final coverage?) ...[
                const SizedBox(height: 8),
                const Text('转录范围'),
                if (coverage.latestSuccessfulAt case final time?)
                  Text(
                    '最新转写 ${two(time.toLocal().hour)}:${two(time.toLocal().minute)}:${two(time.toLocal().second)}',
                  )
                else
                  const Text('本轮无可用转写'),
                if (coverage.latestMayBeIncomplete) const Text('提问时还有录音未就绪'),
                if (coverage.terminalGaps > 0)
                  Text('已知缺口 ${coverage.terminalGaps} 段'),
              ],
              if (message.contextManifest case final budget?) ...[
                const SizedBox(height: 8),
                Text(
                  '本轮请求：约 ${budget.estimatedInput} / ${budget.inputLimit} Token',
                ),
                for (final part in budget.parts.entries)
                  Text('${part.key.label} · 约 ${part.value} Token'),
                if (budget.historyOmitted > 0)
                  Text('未带入 ${budget.historyOmitted} 轮旧对话'),
                if (budget.imagesArchived + budget.documentsArchived > 0)
                  Text(
                    '历史附件 ${budget.imagesArchived + budget.documentsArchived} 份未发送原件',
                  ),
              ],
              if (used != null && used.measuredOnly.requests > 0) ...[
                const SizedBox(height: 8),
                Text('服务端用量：输入 ${used.input} · 输出 ${used.output} Token'),
                if (used.records.every(
                  (record) => record.measured && record.priceBreakdownKnown,
                ))
                  Text('输入缓存命中：${used.cachedInput} Token'),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    super.dispose();
  }

  Widget _questionText(BuildContext context, ChatMessage message) {
    final scheme = widget.scheme;
    final style = GlassAppearanceScope.of(context).applyReadingTypography(
      prism.AppTextStyle.body.of(context).copyWith(color: scheme.onSurface),
    );
    final text = message.content;
    final hit = widget.historyHit?.anchor;
    if (hit == null || hit.attachment != null || !hit.matches(message)) {
      return Text(text, style: style);
    }
    return Text.rich(
      key: const ValueKey('active-history-question-hit'),
      TextSpan(
        children: [
          TextSpan(text: text.substring(0, hit.start)),
          TextSpan(
            text: text.substring(hit.start, hit.end),
            style: TextStyle(
              backgroundColor: scheme.primary.withValues(alpha: .23),
            ),
          ),
          TextSpan(text: text.substring(hit.end)),
        ],
      ),
      style: style,
    );
  }

  Widget _replyFooter(
    BuildContext context,
    ChatMessage message,
    ChatMessage current,
  ) {
    final isLatest = identical(message, current);
    final config = message.effectiveGeneration ?? message.generation;
    final hasContent = message.content.isNotEmpty;
    final versions = current.previousReplies;
    final version = isLatest
        ? versions.length + 1
        : versions.indexWhere((item) => item.versionId == message.versionId) +
              1;
    final caption = prism.AppTextStyle.caption1.of(context, emphasized: true);
    final metaStyle = prism.ButtonStyle.from(
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      iconSize: 14,
      foregroundColor: widget.scheme.onSurfaceVariant,
      textStyle: caption,
    );
    final direct = <_ReplyAction>[
      if (hasContent)
        (
          label: _copied ? '已复制' : '复制回复',
          glyph: _copied ? Glyphs.check : Glyphs.copy,
          run: () => unawaited(_copy(message.content)),
          key: ValueKey(('copy-reply', message.id)),
        ),
      if (widget.onQuote case final quote? when isLatest)
        (
          label: '引用追问',
          glyph: _quoteGlyph,
          run: quote,
          key: ValueKey(('quote-reply', message.id)),
        ),
      if (widget.onSpeak case final speak? when isLatest && hasContent)
        (
          label: widget.speaking ? '停止朗读' : '朗读',
          glyph: widget.speaking ? ChatGlyphs.stop : _readGlyph,
          run: speak,
          key: ValueKey(('read-reply', message.id)),
        ),
      if (widget.onRetry case final retry? when isLatest)
        (
          label: '重新生成',
          glyph: _refreshGlyph,
          run: retry,
          key: ValueKey(('retry-reply', message.id)),
        ),
    ];
    final secondary = <prism.PopupMenuItem>[
      if (widget.onSaveKnowledge case final save? when isLatest)
        prism.PopupMenuItem(
          label: '收藏',
          glyph: _bookmarkGlyph,
          onPressed: save,
        ),
      if (widget.onCopyLocation case final locate? when isLatest && hasContent)
        prism.PopupMenuItem(
          label: '复制定位链接',
          glyph: _linkGlyph,
          onPressed: () => unawaited(locate()),
        ),
      if (widget.onRetryOriginal case final retry? when isLatest)
        prism.PopupMenuItem(
          label: '按原参数重试',
          glyph: ChatGlyphs.history,
          onPressed: retry,
        ),
    ];

    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (config != null ||
              versions.isNotEmpty ||
              (!isLatest && widget.onSelectVersion != null))
            Wrap(
              key: const ValueKey('reply-metadata'),
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (config != null)
                  prism.Tooltip(
                    message: '回复详情',
                    child: prism.TextButton.icon(
                      onPressed: () => unawaited(_showRequestDetails(message)),
                      style: metaStyle,
                      icon: const GlyphIcon(_detailsGlyph),
                      label: Text(config.isPro ? 'V4 Pro' : 'Flash'),
                    ),
                  ),
                if (versions.isNotEmpty)
                  prism.TextButton.icon(
                    onPressed: _inspectVersion,
                    style: metaStyle,
                    icon: const GlyphIcon(Glyphs.picker),
                    label: Text('版本 $version/${versions.length + 1}'),
                  ),
                if (!isLatest && widget.onSelectVersion != null)
                  prism.TextButton(
                    onPressed: () => widget.onSelectVersion!(message.versionId),
                    child: const Text('使用此版本'),
                  ),
              ],
            ),
          if (isLatest && widget.onContinue != null)
            prism.TextButton.icon(
              onPressed: widget.onContinue,
              icon: const GlyphIcon(Glyphs.chevronForward, size: 16),
              label: const Text('继续生成'),
            ),
          if (direct.isNotEmpty || secondary.isNotEmpty)
            LayoutBuilder(
              builder: (context, bounds) {
                final slots = bounds.hasBoundedWidth
                    ? (bounds.maxWidth / _actionTarget).floor()
                    : direct.length + 1;
                final needsMenu = secondary.isNotEmpty || direct.length > slots;
                final visible = needsMenu
                    ? (slots - 1).clamp(0, direct.length)
                    : direct.length;
                return Row(
                  key: const ValueKey('reply-action-row'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final action in direct.take(visible))
                      SizedBox.square(
                        dimension: _actionTarget,
                        child: ElasticControl(
                          child: prism.IconButton(
                            key: action.key,
                            onPressed: action.run,
                            tooltip: action.label,
                            icon: GlyphIcon(action.glyph, size: 19),
                          ),
                        ),
                      ),
                    if (needsMenu)
                      SizedBox.square(
                        dimension: _actionTarget,
                        child: GlassActionMenu(
                          tooltip: '更多回复操作',
                          glyph: _moreHorizontal,
                          quiet: true,
                          items: [
                            for (final action in direct.skip(visible))
                              prism.PopupMenuItem(
                                label: action.label,
                                glyph: action.glyph,
                                onPressed: action.run,
                              ),
                            ...secondary,
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.message;
    final message = _inspectedReply ?? current;
    final isLatest = identical(message, current);
    final scheme = widget.scheme;
    final glass = prism.LiquidGlassStyle.pill(scheme);
    final caption = prism.AppTextStyle.caption1
        .of(context)
        .copyWith(color: scheme.onSurfaceVariant);
    if (message.isUser) {
      final names = {
        ...message.attachments,
        ...message.attachmentImages.keys,
        ...message.sentAttachments.keys,
      };
      if (message.content.isEmpty && names.isEmpty) {
        return const SizedBox.shrink();
      }
      return Align(
        alignment: AlignmentDirectional.centerEnd,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(bottom: 12, start: 36),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (message.content.isNotEmpty)
                Semantics(
                  onLongPress: () => _userActions(message),
                  child: GestureDetector(
                    excludeFromSemantics: true,
                    onLongPress: () => _userActions(message),
                    child: prism.LiquidGlass(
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
                        child: _questionText(context, message),
                      ),
                    ),
                  ),
                ),
              if (names.isNotEmpty)
                AttachmentStrip(
                  alignEnd: true,
                  isHistory: true,
                  onReuse: widget.onReuseAttachment == null
                      ? null
                      : (i) => widget.onReuseAttachment!(names.elementAt(i)),
                  items: [
                    for (final name in names)
                      (
                        name: name,
                        draft: widget.resolveSentAttachment?.call(name),
                        saved: message.attachmentImages[name],
                      ),
                  ],
                ),
              if (widget.sourceRestricted) Text('部分来源已移除', style: caption),
              if (message.messageQuotes.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final (index, quote) in message.messageQuotes.indexed)
                      GlassChip(
                        label: widget.quoteAvailable?.call(quote) == true
                            ? '[Q${index + 1}] ${String.fromCharCodes(quote.text.runes.take(28))}'
                            : '[Q${index + 1}] 来源已移除',
                        glass: glass,
                        onTap: widget.onOpenQuote == null
                            ? null
                            : () => widget.onOpenQuote!(quote),
                      ),
                  ],
                ),
              if (message.classroomInput case final proof?
                  when message.classroomQuotes.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final quote in message.classroomQuotes)
                      if (proof.citations.contains(quote.snippetId))
                        GlassChip(
                          label: '引用 ${quote.snippetId}',
                          glass: glass,
                          onTap: widget.onClassroomCitation == null
                              ? null
                              : () => widget.onClassroomCitation!(
                                  quote.snippetId,
                                  proof,
                                  quote,
                                ),
                        ),
                  ],
                ),
              if (_copied) Text('已复制', style: caption),
              if (widget.onEdit != null)
                prism.IconButton(
                  tooltip: '编辑提问',
                  onPressed: widget.onEdit,
                  icon: GlyphIcon(
                    ChatGlyphs.edit,
                    size: 17,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
      );
    }
    final generating =
        message.status == MessageStatus.pending ||
        message.status == MessageStatus.streaming;
    _updateMetadata(message.blocks);
    final hasThought = _hasThought;
    final thought = _showThinking && hasThought
        ? (_joinedThought ??= _thoughts.join('\n\n'))
        : '';
    final classroom = message.requestEvidence?.classroom;
    final manifest = message.classroomManifest;
    final classroomMarkers = classroom == null
        ? null
        : (manifest != null &&
                  manifest.roomId == classroom.classroomId &&
                  classroom.citations.length == manifest.citations.length &&
                  manifest.citations.containsAll(classroom.citations)
              ? classroom.citations
              : const <String>{});
    final verifiedMarkers =
        classroomMarkers == null && message.messageQuotes.isEmpty
        ? null
        : {
            ...?classroomMarkers,
            for (final (index, quote) in message.messageQuotes.indexed)
              if (widget.quoteAvailable?.call(quote) == true) 'Q${index + 1}',
          };
    final sources = _sources;
    return Padding(
      padding: const EdgeInsets.only(bottom: 23),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            key: const ValueKey('assistant-badge'),
            children: [
              prism.LiquidGlass(
                style: glass,
                borderRadius: prism.AppRadius.sm,
                child: SizedBox.square(
                  dimension: 29,
                  child: Center(
                    child: GlyphIcon(
                      ChatGlyphs.sparkle,
                      size: 16,
                      color: scheme.primary,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'DeepSeek',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: prism.AppTextStyle.subheadline
                      .of(context, emphasized: true)
                      .copyWith(color: scheme.onSurface),
                ),
              ),
              if (generating) ...[
                const SizedBox(width: 10),
                if (!MediaQuery.disableAnimationsOf(context)) ...[
                  ExcludeSemantics(
                    child: prism.ActivityIndicator(
                      size: 12,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 5),
                ],
                Flexible(
                  flex: 2,
                  child: DefaultTextStyle.merge(
                    style: caption,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    child:
                        widget.liveStatus ??
                        Text(
                          hasThought && message.content.isEmpty
                              ? '正在思考'
                              : '正在生成',
                        ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          if (hasThought) ...[
            _ReasoningPane(
              text: thought,
              expanded: _showThinking,
              streaming: generating,
              scheme: scheme,
              onPressed: () {
                playGlassFeedback(context);
                setState(() => _showThinking = !_showThinking);
              },
            ),
            const SizedBox(height: 11),
          ],
          if (message.content.isNotEmpty)
            RichReply(
              key: ValueKey((message.id, message.versionId)),
              text: message.content,
              scheme: scheme,
              streaming: generating,
              onOpen: _open,
              webCitations: message.webCitations,
              readingStart: isLatest ? widget.readingStart : null,
              onReadingAnchor: isLatest ? widget.onReadingAnchor : null,
              searchStart:
                  widget.historyHit?.anchor.attachment == null &&
                      widget.historyHit?.anchor.matches(message) == true
                  ? widget.historyHit?.anchor.start
                  : null,
              classroomMarkers: verifiedMarkers,
              onClassroomMarker: (id) {
                if (id.startsWith('Q')) {
                  final index = int.tryParse(id.substring(1));
                  if (index != null &&
                      index >= 1 &&
                      index <= message.messageQuotes.length &&
                      verifiedMarkers?.contains(id) == true) {
                    widget.onOpenQuote?.call(message.messageQuotes[index - 1]);
                  }
                  return;
                }
                if (classroom == null ||
                    manifest == null ||
                    !classroom.citations.contains(id) ||
                    manifest.roomId != classroom.classroomId)
                  return;
                final excerpt = manifest.excerpts
                    .where((item) => item.range.snippetId == id)
                    .firstOrNull;
                if (excerpt != null)
                  widget.onClassroomCitation?.call(
                    id,
                    classroom,
                    excerpt.range,
                  );
              },
            ),
          if (_linkError case final error?)
            Semantics(liveRegion: true, child: Text(error, style: caption)),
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
            if (widget.sourceRestricted)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('来源已移除 · 仅本地查看', style: caption),
              ),
            if (message.status == MessageStatus.interrupted ||
                message.status == MessageStatus.failed)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  message.failure?.message ??
                      switch (message.stopReason) {
                        'max_tokens' => '已达输出上限',
                        'stopped' => '已停止',
                        'process_restarted' => '应用重启，回复已中断',
                        _ =>
                          message.status == MessageStatus.interrupted
                              ? '回复已中断'
                              : '生成失败',
                      },
                  style: caption,
                ),
              ),
            if (!widget.sourceRestricted &&
                !message.workspaceSourceRevoked &&
                message.status == MessageStatus.completed &&
                message.content.isNotEmpty &&
                widget.onLessonNote != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: GlassChip(
                  label: widget.savedVersions.contains(message.versionId)
                      ? '已记入本课笔记'
                      : '记到本课笔记',
                  onTap: () => widget.onLessonNote!(message),
                  glass: glass,
                ),
              ),
            if (!widget.sourceRestricted &&
                !message.workspaceSourceRevoked &&
                widget.onStudy != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: GlassChip(
                  label: (classroomMarkers?.isNotEmpty ?? false)
                      ? '本轮资料 ${classroomMarkers!.length} 段 · 查看原文'
                      : '查找相关资料',
                  onTap: () => widget.onStudy!(message),
                  glass: glass,
                ),
              ),
            _replyFooter(context, message, current),
          ],
        ],
      ),
    );
  }
}

class _ReasoningPane extends StatelessWidget {
  const _ReasoningPane({
    required this.text,
    required this.expanded,
    required this.streaming,
    required this.scheme,
    required this.onPressed,
  });

  final String text;
  final bool expanded, streaming;
  final prism.ColorScheme scheme;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final motion = reduced ? Duration.zero : const Duration(milliseconds: 185);
    final header = prism.AppTextStyle.footnote
        .of(context, emphasized: true)
        .copyWith(color: scheme.onSurface);
    final hairline = scheme.onSurface.withValues(alpha: .10);
    final style = prism.LiquidGlassStyle.lerp(
      prism.LiquidGlassStyle.regular(scheme),
      prism.LiquidGlassStyle.tinted(scheme, scheme.primary),
      .08,
    );
    final content = Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 12, 12),
      child: RichReply(
        key: const ValueKey('reasoning-markdown'),
        text: text,
        streaming: streaming,
        scheme: scheme,
        reasoning: true,
        onOpen: (_) {},
      ),
    );
    final detail = expanded
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ColoredBox(color: hairline, child: const SizedBox(height: .75)),
              content,
            ],
          )
        : const SizedBox(width: double.infinity);
    return prism.LiquidGlass(
      key: const ValueKey('reasoning-pane'),
      style: style,
      borderRadius: prism.AppRadius.lg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            expanded: expanded,
            child: ElasticControl(
              child: prism.PressSurface(
                key: const ValueKey('toggle-reasoning'),
                fill: const Color(0x00000000),
                shape: prism.AppShape.lg,
                onPressed: onPressed,
                padding: const EdgeInsets.fromLTRB(11, 8, 11, 8),
                tapTarget: const Size(44, 44),
                child: Row(
                  children: [
                    GlyphIcon(
                      ChatGlyphs.thinking,
                      size: 16,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '思考过程',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: header,
                      ),
                    ),
                    AnimatedRotation(
                      turns: expanded ? .5 : 0,
                      duration: motion,
                      curve: Curves.easeOutCubic,
                      child: GlyphIcon(
                        Glyphs.chevronDown,
                        size: 15,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          // New streaming tokens should not put every intermediate pane
          // height through its own size animation.
          if (streaming || reduced)
            detail
          else
            AnimatedSize(
              duration: motion,
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: detail,
            ),
        ],
      ),
    );
  }
}
