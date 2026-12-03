import 'dart:async';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart' show TextCapitalization;
import 'package:flutter/material.dart' as material;
import 'package:prism_ui/icons/icons.dart';
import 'ui/prism_motion.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'api/deepseek_client.dart';
import 'models/chat_message.dart';
import 'screens/settings_sheet.dart';
import 'storage/local_store.dart';

class GlassSeekApp extends StatefulWidget {
  const GlassSeekApp({super.key});
  @override State<GlassSeekApp> createState() => _GlassSeekAppState();
}

class _GlassSeekAppState extends State<GlassSeekApp> {
  final _store = LocalStore();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _revision = ValueNotifier<int>(0);
  final _composerKey = GlobalKey();
  final _entering = <ChatMessage>{};
  late ChatSession _activeSession;
  final List<ChatSession> _sessions = [];
  List<ChatMessage> get _messages => _activeSession.messages;
  String? _apiKey;
  bool _busy = false;
  bool _restoring = true;
  bool _storageUnavailable = false;
  bool _thinking = true;
  bool _webSearch = false;
  String? _error;
  Completer<void>? _abort;
  DeepSeekClient? _activeClient;
  ChatMessage? _activeReply;
  Timer? _refresh;
  Timer? _checkpoint;
  bool _scrollQueued = false;
  double _composerHeight = 140;

  @override
  void initState() {
    super.initState();
    _activeSession = ChatSession();
    _sessions.add(_activeSession);
    unawaited(_restore());
  }

  Future<void> _restore() async {
    try {
      final key = await _store.readApiKey();
      final saved = await _store.readSessions();
      if (!mounted) return;
      setState(() {
        _apiKey = key;
        if (saved.sessions.isNotEmpty) {
          _sessions..clear()..addAll(saved.sessions);
          _activeSession = _sessions.firstWhere(
            (s) => s.id == saved.activeId, orElse: () => _sessions.first,
          );
        }
        _restoring = false;
      });
      _jumpToBottom(force: true);
    } catch (_) {
      if (mounted) setState(() {
        _restoring = false;
        _storageUnavailable = true;
        _error = '无法读取本地会话。为避免覆盖原有数据，已暂停写入，请检查设备安全存储。';
      });
    }
  }

  Future<void> _save() => _store.saveSessions(_sessions, _activeSession.id);

  Future<void> _saveSafely() async {
    if (_storageUnavailable) return;
    try {
      await _save();
    } catch (_) {
      if (mounted) setState(() => _error = '无法保存本地会话，请检查设备存储。');
    }
  }

  Future<void> _configure() async {
    if (_restoring || _busy) return;
    await prism.showFormSheet<void>(
      context: context,
      builder: (_) => SettingsSheet(
        initialKey: _apiKey ?? '',
        onSave: (key) async {
          await _store.saveApiKey(key);
          if (mounted) setState(() => _apiKey = key);
        },
        onClear: () async {
          await _store.clearApiKey();
          if (mounted) setState(() => _apiKey = null);
        },
      ),
    );
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy || _restoring || _storageUnavailable) return;
    if (_apiKey == null || _apiKey!.isEmpty) { await _configure(); return; }
    _input.clear();
    final message = ChatMessage(role: 'user', content: text);
    _entering
      ..clear()
      ..add(message);
    _messages.add(message);
    await _generate();
  }

  Future<void> _retry() async {
    if (_busy || _restoring || _storageUnavailable || _messages.length < 2) return;
    if (_apiKey == null || _apiKey!.isEmpty) { await _configure(); return; }
    if (_messages.last.isUser || _messages.last.status == MessageStatus.completed
        || !_messages[_messages.length - 2].isUser) return;
    _entering.clear();
    _messages.removeLast();
    await _generate();
  }

  Future<void> _generate() async {
    final key = _apiKey!;
    final thinking = _thinking;
    final webSearch = _webSearch;
    final history = List<ChatMessage>.of(_messages);
    final assistant = ChatMessage(role: 'assistant', content: '', status: MessageStatus.pending);
    final client = DeepSeekClient();
    final abort = Completer<void>();
    _activeClient = client;
    _abort = abort;
    _activeReply = assistant;
    setState(() {
      _error = null;
      _entering.add(assistant);
      _messages.add(assistant);
      _busy = true;
    });
    _jumpToBottom(force: true);
    final buffer = StringBuffer();
    try {
      await _save();
      if (!mounted || abort.isCompleted) throw StateError('已停止生成');
      assistant.status = MessageStatus.streaming;
      _checkpoint = Timer.periodic(const Duration(seconds: 5), (_) {
        unawaited(_saveSafely());
      });
      await for (final part in client.streamReply(
        apiKey: key, history: history, thinking: thinking, webSearch: webSearch,
        abortTrigger: abort.future,
        onComplete: (blocks) => assistant.blocks = blocks,
      )) {
        if (!mounted || abort.isCompleted) break;
        buffer.write(part);
        _refresh ??= Timer(const Duration(milliseconds: 40), () {
          _refresh = null;
          if (!mounted) return;
          final follow = _nearBottom;
          assistant.content = buffer.toString();
          _revision.value++;
          if (follow) _jumpToBottom(force: true);
        });
      }
      assistant.status = abort.isCompleted ? MessageStatus.interrupted : MessageStatus.completed;
    } catch (e) {
      assistant.status = abort.isCompleted || buffer.isNotEmpty
          ? MessageStatus.interrupted : MessageStatus.failed;
      if (mounted && !abort.isCompleted) {
        setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      _refresh?.cancel();
      _refresh = null;
      _checkpoint?.cancel();
      _checkpoint = null;
      assistant.content = buffer.toString();
      if (assistant.status == MessageStatus.completed && assistant.content.isEmpty) {
        assistant.status = MessageStatus.failed;
        if (mounted) _error = '服务端未返回正文，请重试。';
      }
      client.close();
      _activeClient = null;
      _activeReply = null;
      _abort = null;
      // Capture the finished snapshot before making another request possible.
      final save = _saveSafely();
      if (mounted) {
        final follow = _nearBottom;
        setState(() => _busy = false);
        if (follow) _jumpToBottom(force: true);
      }
      await save;
    }
  }

  void _stop() {
    final abort = _abort;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  bool get _nearBottom => !_scroll.hasClients || _scroll.position.extentAfter < 160;

  void _jumpToBottom({bool force = false}) {
    if (_scrollQueued || (!force && !_nearBottom)) return;
    _scrollQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollQueued = false;
      if (mounted && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _measureComposer() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final height = _composerKey.currentContext?.size?.height;
      if (height != null && (height - _composerHeight).abs() > 1) {
        final follow = _nearBottom;
        setState(() => _composerHeight = height);
        if (follow) _jumpToBottom(force: true);
      }
    });
  }

  void _newChat() {
    if (_busy || _restoring || _storageUnavailable || _messages.isEmpty) return;
    setState(() {
      _entering.clear();
      _activeSession = ChatSession();
      _sessions.insert(0, _activeSession);
      _error = null;
      _input.clear();
    });
    unawaited(_saveSafely());
  }

  Future<void> _showHistory() async {
    if (_busy || _restoring || _storageUnavailable) return;
    final selected = await prism.showSheet<ChatSession>(
      context: context,
      builder: (sheetContext) {
        final scheme = prism.Theme.of(sheetContext).colorScheme;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (prism.ScaffoldSurface.of(sheetContext).hasDragHandle)
              const prism.SheetDragHandle(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(children: [
                Expanded(child: Text('对话历史',
                  style: prism.AppTextStyle.title2.of(sheetContext))),
                prism.IconButton(
                  tooltip: '关闭',
                  icon: const GlyphIcon(Glyphs.close),
                  onPressed: () => Navigator.pop(sheetContext),
                ),
              ]),
            ),
            Flexible(
              child: prism.PrismListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                itemCount: _sessions.length,
                itemBuilder: (_, i) {
                  final session = _sessions[i];
                  final selected = session.id == _activeSession.id;
                  return prism.PressSurface(
                    fill: selected ? scheme.primary.withValues(alpha: .12) : prism.Colors.transparent,
                    shape: prism.AppShape.md,
                    selected: selected,
                    onPressed: () => Navigator.pop(sheetContext, session),
                    child: prism.ListRow(
                      title: Text(session.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: selected ? GlyphIcon(Glyphs.check, color: scheme.primary) : null,
                    ),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
    if (!mounted || selected == null || _busy) return;
    setState(() {
      _entering.clear();
      _activeSession = selected;
      _error = null;
      _input.clear();
    });
    _jumpToBottom(force: true);
    unawaited(_saveSafely());
  }

  @override
  void dispose() {
    _stop();
    _activeClient?.close();
    _refresh?.cancel();
    _checkpoint?.cancel();
    _revision.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final glass = prism.LiquidGlassStyle.regular(scheme);
    _measureComposer();
    return prism.PrismScaffold(
      backgroundColor: scheme.surface,
      resizeToAvoidBottomInset: true,
      bar: PreferredSize(
        preferredSize: const Size.fromHeight(68),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
            child: prism.LiquidGlass(
              style: glass,
              borderRadius: prism.AppRadius.xl,
              child: prism.AppBar(
                toolbarHeight: 58,
                titleSpacing: 12,
                title: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('GlassSeek', style: prism.AppTextStyle.headline.of(context, emphasized: true)),
                    Text(_apiKey == null ? '配置 API Key 开始使用' : 'DeepSeek · BYOK',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: prism.AppTextStyle.caption2.of(context).copyWith(color: scheme.onSurfaceVariant)),
                  ],
                ),
                actions: [
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: MediaQuery.disableAnimationsOf(context)
                      ? Row(mainAxisSize: MainAxisSize.min, children: _barActions())
                      : prism.TonalButtonGroup(children: _barActions()),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      body: Stack(children: [
        Positioned.fill(child: DecoratedBox(
          decoration: BoxDecoration(gradient: LinearGradient(
            begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [
              Color.alphaBlend(scheme.primary.withValues(alpha: .065), scheme.surface),
              scheme.surface,
              Color.alphaBlend(scheme.secondary.withValues(alpha: .10), scheme.surface),
            ],
          )),
        )),
        Positioned(top: -110, right: -80, child: _Orb(color: scheme.primary.withValues(alpha: .19), size: 280)),
        Positioned(bottom: 90, left: -120, child: _Orb(color: const Color(0xFF6D8DFF).withValues(alpha: .17), size: 250)),
        SafeArea(child: Stack(children: [
          Positioned.fill(
            child: PrismPresence(
              token: (_activeSession.id, _messages.isEmpty),
              child: _messages.isEmpty
                ? Padding(padding: EdgeInsets.only(top: 12, bottom: _composerHeight + 12),
                    child: _welcome(context, scheme, glass))
                : ListView.builder(
                    key: ValueKey(_activeSession.id),
                    controller: _scroll,
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: EdgeInsets.fromLTRB(18, 12, 18, _composerHeight + 24),
                    itemCount: _messages.length,
                    itemBuilder: (_, i) {
                      final message = _messages[i];
                      final retry = i == _messages.length - 1 && !message.isUser && !_busy
                          && message.status != MessageStatus.completed ? _retry : null;
                      Widget bubble() => _MessageBubble(message: message, scheme: scheme, onRetry: retry);
                      return PrismPresence(
                        key: ObjectKey(message),
                        token: message,
                        animateOnMount: _entering.remove(message),
                        child: identical(message, _activeReply)
                            ? ValueListenableBuilder<int>(valueListenable: _revision, builder: (_, value, child) => bubble())
                            : bubble(),
                      );
                    },
                  ),
            ),
          ),
          Positioned(bottom: 8, left: 0, right: 0, child: NotificationListener<SizeChangedLayoutNotification>(
            onNotification: (_) { _measureComposer(); return false; },
            child: SizeChangedLayoutNotifier(
              child: Column(key: _composerKey, mainAxisSize: MainAxisSize.min, children: [
                prism.AnimatedEntries(children: [
                  if (_error != null)
                    Padding(
                      key: const ValueKey('chat-error'),
                      padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                      child: Text(_error!, style: prism.AppTextStyle.footnote.of(context).copyWith(color: scheme.error)),
                    ),
                ]),
                _composer(context, glass, scheme),
              ]),
            ),
          )),
        ])),
      ]),
    );
  }

  List<Widget> _barActions() => [
    prism.IconButton(key: const ValueKey('history'), tooltip: '对话历史',
      icon: const GlyphIcon(ChatGlyphs.history), onPressed: _busy ? null : _showHistory),
    prism.IconButton(key: const ValueKey('new-chat'), tooltip: '新对话',
      icon: const GlyphIcon(ChatGlyphs.add), onPressed: _busy ? null : _newChat),
    prism.IconButton(key: const ValueKey('settings'), tooltip: '设置',
      icon: const GlyphIcon(ChatGlyphs.settings), onPressed: _busy ? null : _configure),
  ];

  Widget _welcome(BuildContext context, prism.ColorScheme scheme, prism.LiquidGlassStyle glass) => Center(
    child: SingleChildScrollView(padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12), child: Column(
      mainAxisSize: MainAxisSize.min, children: [
        Container(width: 76, height: 76, decoration: ShapeDecoration(
          shape: prism.AppShape.xxl, gradient: LinearGradient(
            colors: [scheme.primary.withValues(alpha: .22), scheme.secondary.withValues(alpha: .12)])),
          child: Center(child: GlyphIcon(ChatGlyphs.sparkle, size: 38, color: scheme.primary))),
        const SizedBox(height: 22),
        Text('让想法自然流动', style: prism.AppTextStyle.title1.of(context, emphasized: true).copyWith(color: scheme.onSurface)),
        const SizedBox(height: 9),
        Text('一个轻盈、专注的 DeepSeek 对话空间。\n你的密钥只保存在本机。', textAlign: TextAlign.center,
          style: prism.AppTextStyle.footnote.of(context).copyWith(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 26),
        Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
          _PromptChip(label: '解释一个复杂概念', onTap: () => _input.text = '请用通俗易懂的方式解释一个复杂概念。', glass: glass),
          _PromptChip(label: '帮我分析代码', onTap: () => _input.text = '帮我分析下面的代码：', glass: glass),
          _PromptChip(label: '制定学习计划', onTap: () => _input.text = '帮我制定一个可执行的学习计划。', glass: glass),
        ]),
      ],
    )),
  );

  Widget _composer(BuildContext context, prism.LiquidGlassStyle glass, prism.ColorScheme scheme) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14),
    child: prism.LiquidGlass(style: glass, borderRadius: prism.AppRadius.xxl,
      shadows: const [BoxShadow(color: Color(0x18000000), blurRadius: 24, offset: Offset(0, 8))],
      child: prism.SurfaceScope(
        level: prism.SurfaceLevel.floatingOf(scheme),
        child: Padding(padding: const EdgeInsets.fromLTRB(15, 10, 10, 9), child: Column(mainAxisSize: MainAxisSize.min, children: [
          prism.TextField(key: const ValueKey('composer-input'), controller: _input,
            enabled: !_restoring && !_storageUnavailable, minLines: 1, maxLines: 6,
            textCapitalization: TextCapitalization.sentences,
            onSubmitted: (_) => _send(), decoration: const prism.InputDecoration(
              hintText: '向 DeepSeek 发送消息…', border: prism.NoInputBorder(), isDense: true, filled: false,
              contentPadding: EdgeInsets.symmetric(vertical: 7))),
          Row(children: [
            Expanded(child: Wrap(spacing: 4, runSpacing: 4, children: [
              _MiniToggle(glyph: ChatGlyphs.thinking, label: '深度思考', selected: _thinking, onTap: () => setState(() => _thinking = !_thinking)),
              _MiniToggle(glyph: ChatGlyphs.globe, label: '联网搜索', selected: _webSearch, onTap: () => setState(() => _webSearch = !_webSearch)),
            ])),
            const SizedBox(width: 4),
            ElasticControl(
              enabled: _busy || (!_restoring && !_storageUnavailable),
              child: prism.IconButton.filled(
                key: const ValueKey('send-stop'),
                tooltip: _busy ? '停止生成' : '发送消息',
                onPressed: _busy ? _stop : (_restoring || _storageUnavailable ? null : _send),
                style: prism.ButtonStyle.from(
                  backgroundColor: _busy ? scheme.surfaceContainerHighest : scheme.primary,
                  foregroundColor: _busy ? scheme.onSurfaceVariant : scheme.onPrimary,
                  shape: prism.AppShape.full,
                ),
                icon: PrismPresence(
                  token: _busy,
                  child: GlyphIcon(_busy ? ChatGlyphs.stop : ChatGlyphs.send),
                ),
              ),
            ),
          ]),
        ])),
      ),
    ),
  );
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message, required this.scheme, this.onRetry});
  final ChatMessage message; final prism.ColorScheme scheme;
  final VoidCallback? onRetry;
  @override Widget build(BuildContext context) {
    if (message.isUser) return Align(alignment: Alignment.centerRight, child: Container(
      constraints: const BoxConstraints(maxWidth: 320), margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: ShapeDecoration(color: scheme.primary, shape: prism.AppShape.lg),
      child: Text(message.content, style: prism.AppTextStyle.body.of(context).copyWith(color: scheme.onPrimary)),
    ));
    return Padding(padding: const EdgeInsets.only(bottom: 20), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(width: 29, height: 29, margin: const EdgeInsets.only(right: 10, top: 3),
        decoration: ShapeDecoration(color: scheme.primary.withValues(alpha: .13), shape: prism.AppShape.sm),
        child: Center(child: GlyphIcon(ChatGlyphs.sparkle, size: 18, color: scheme.primary))),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('DeepSeek', style: prism.AppTextStyle.caption1.of(context, emphasized: true).copyWith(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 5),
        if (message.content.isEmpty && (message.status == MessageStatus.pending || message.status == MessageStatus.streaming)) const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: prism.ActivityIndicator(size: 22, semanticLabel: '正在生成')) else if (message.content.isNotEmpty) material.Material(type: material.MaterialType.transparency, child: MarkdownBody(
          data: message.content, selectable: true,
          onTapLink: (_, href, title) { final uri = Uri.tryParse(href ?? ''); if (uri != null && (uri.scheme == 'https' || uri.scheme == 'http')) unawaited(launchUrl(uri, mode: LaunchMode.externalApplication)); },
          styleSheet: MarkdownStyleSheet.fromTheme(material.Theme.of(context)).copyWith(
            p: prism.AppTextStyle.body.of(context).copyWith(color: scheme.onSurface),
            code: TextStyle(fontFamily: 'monospace', color: scheme.primary, backgroundColor: scheme.surfaceContainerHighest),
            codeblockDecoration: ShapeDecoration(color: scheme.surfaceContainerHighest, shape: prism.AppShape.md),
          ),
        )),
        if (message.status == MessageStatus.interrupted || message.status == MessageStatus.failed)
          Row(children: [
            Expanded(child: Text(message.status == MessageStatus.interrupted ? '回复已中断' : '生成失败',
              style: prism.AppTextStyle.caption1.of(context).copyWith(color: scheme.onSurfaceVariant))),
            if (onRetry != null) prism.TextButton(onPressed: onRetry, child: const Text('重新生成')),
          ]),
        for (final block in message.blocks)
          if (block['type'] == 'text' && block['citations'] is List)
            for (final citation in block['citations'] as List)
              if (citation is Map && citation['url'] is String)
                prism.TextButton(
                  onPressed: () {
                    final uri = Uri.tryParse(citation['url'] as String);
                    if (uri != null && (uri.scheme == 'https' || uri.scheme == 'http')) {
                      unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
                    }
                  },
                  child: Text(citation['title']?.toString() ?? citation['url'] as String,
                    maxLines: 2, overflow: TextOverflow.ellipsis),
                ),
      ])),
    ]));
  }
}

class _PromptChip extends StatelessWidget {
  const _PromptChip({required this.label, required this.onTap, required this.glass});
  final String label;
  final VoidCallback onTap;
  final prism.LiquidGlassStyle glass;

  @override
  Widget build(BuildContext context) => ElasticControl(
    child: prism.TextButton(
      onPressed: onTap,
      style: prism.ButtonStyle.from(
        backgroundColor: prism.Colors.transparent,
        shape: prism.AppShape.full,
        foregroundColor: prism.Theme.of(context).colorScheme.onSurface,
        backgroundBuilder: prism.LiquidGlass.buttonBackground((_) => glass),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        textStyle: prism.AppTextStyle.footnote.of(context),
      ),
      child: Text(label),
    ),
  );
}

class _MiniToggle extends StatelessWidget {
  const _MiniToggle({required this.glyph, required this.label, required this.selected, required this.onTap});
  final Glyph glyph;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return ElasticControl(
      child: prism.PressSurface(
        fill: selected ? scheme.primary.withValues(alpha: .12) : prism.Colors.transparent,
        foreground: selected ? scheme.primary : scheme.onSurfaceVariant,
        shape: prism.AppShape.md,
        selected: selected,
        tapTarget: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        textStyle: prism.AppTextStyle.footnote.of(context),
        onPressed: onTap,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          IconTheme.merge(
            data: const IconThemeData(size: 16),
            child: MediaQuery.disableAnimationsOf(context)
              ? GlyphIcon(glyph, fill: selected ? 1 : 0)
              : AnimatedGlyph(glyph: glyph, filled: selected),
          ),
          const SizedBox(width: 5),
          Text(label),
        ]),
      ),
    );
  }
}

class _Orb extends StatelessWidget {
  const _Orb({required this.color, required this.size});
  final Color color;
  final double size;
  @override Widget build(BuildContext context) => Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, color: color));
}
