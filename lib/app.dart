import 'dart:async';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/material.dart';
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
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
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
    _messages.add(ChatMessage(role: 'user', content: text));
    await _generate();
  }

  Future<void> _retry() async {
    if (_busy || _restoring || _storageUnavailable || _messages.length < 2) return;
    if (_apiKey == null || _apiKey!.isEmpty) { await _configure(); return; }
    if (_messages.last.isUser || _messages.last.status == MessageStatus.completed
        || !_messages[_messages.length - 2].isUser) return;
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
      _activeSession = ChatSession();
      _sessions.insert(0, _activeSession);
      _error = null;
      _input.clear();
    });
    unawaited(_saveSafely());
  }

  Future<void> _showHistory() async {
    if (_busy || _restoring || _storageUnavailable) return;
    final selected = await showModalBottomSheet<ChatSession>(
      context: context,
      builder: (context) => SafeArea(child: ListView(
        shrinkWrap: true,
        children: [
          const ListTile(title: Text('对话历史')),
          for (final session in _sessions)
            ListTile(
              title: Text(session.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              selected: session.id == _activeSession.id,
              onTap: () => Navigator.pop(context, session),
            ),
        ],
      )),
    );
    if (!mounted || selected == null || _busy) return;
    setState(() { _activeSession = selected; _error = null; _input.clear(); });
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
    final theme = prism.Theme.of(context);
    final scheme = theme.colorScheme;
    final glass = prism.LiquidGlassStyle.regular(scheme);
    _measureComposer();
    return Scaffold(
      backgroundColor: scheme.surface,
      resizeToAvoidBottomInset: true,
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
          Positioned.fill(child: _messages.isEmpty
            ? Padding(padding: EdgeInsets.only(top: 78, bottom: _composerHeight + 12),
                child: _welcome(scheme, glass))
            : ListView.builder(
                controller: _scroll,
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                padding: EdgeInsets.fromLTRB(18, 84, 18, _composerHeight + 24),
                itemCount: _messages.length,
                itemBuilder: (_, i) {
                  final message = _messages[i];
                  final retry = i == _messages.length - 1 && !message.isUser && !_busy
                      && message.status != MessageStatus.completed ? _retry : null;
                  Widget bubble() => _MessageBubble(message: message, scheme: scheme, onRetry: retry);
                  return identical(message, _activeReply)
                      ? ValueListenableBuilder<int>(valueListenable: _revision, builder: (_, value, child) => bubble())
                      : bubble();
                },
              )),
          Positioned(top: 7, left: 12, right: 12, child: prism.LiquidGlass(
            style: glass, borderRadius: BorderRadius.circular(24),
            child: Padding(padding: const EdgeInsets.fromLTRB(12, 6, 5, 6),
              child: Row(children: [
                Container(width: 38, height: 38, decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(13), color: scheme.primary.withValues(alpha: .13)),
                  child: Icon(Icons.auto_awesome_rounded, color: scheme.primary)),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('GlassSeek', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: scheme.onSurface)),
                  Text(_apiKey == null ? '配置 API Key 开始使用' : 'DeepSeek · BYOK',
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
                ])),
                IconButton(tooltip: '对话历史', icon: const Icon(Icons.history_rounded), onPressed: _busy ? null : _showHistory),
                IconButton(tooltip: '新对话', icon: const Icon(Icons.add_rounded), onPressed: _busy ? null : _newChat),
                IconButton(tooltip: '设置', icon: const Icon(Icons.tune_rounded), onPressed: _busy ? null : _configure),
              ]),
            ),
          )),
          Positioned(bottom: 8, left: 0, right: 0, child: NotificationListener<SizeChangedLayoutNotification>(
            onNotification: (_) { _measureComposer(); return false; },
            child: SizeChangedLayoutNotifier(
              child: Column(key: _composerKey, mainAxisSize: MainAxisSize.min, children: [
                if (_error != null) Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                  child: Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
                ),
                _composer(glass, scheme),
              ]),
            ),
          )),
        ])),
      ]),
    );
  }

  Widget _welcome(prism.ColorScheme scheme, prism.LiquidGlassStyle glass) => Center(
    child: SingleChildScrollView(padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12), child: Column(
      mainAxisSize: MainAxisSize.min, children: [
        Container(width: 76, height: 76, decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(27), gradient: LinearGradient(
            colors: [scheme.primary.withValues(alpha: .22), scheme.secondary.withValues(alpha: .12)])),
          child: Icon(Icons.bubble_chart_rounded, size: 38, color: scheme.primary)),
        const SizedBox(height: 22),
        Text('让想法自然流动', style: TextStyle(fontSize: 25, fontWeight: FontWeight.w700, color: scheme.onSurface)),
        const SizedBox(height: 9),
        Text('一个轻盈、专注的 DeepSeek 对话空间。\n你的密钥只保存在本机。', textAlign: TextAlign.center,
          style: TextStyle(height: 1.6, color: scheme.onSurfaceVariant, fontSize: 13)),
        const SizedBox(height: 26),
        Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
          _PromptChip(label: '解释一个复杂概念', onTap: () => _input.text = '请用通俗易懂的方式解释一个复杂概念。', glass: glass),
          _PromptChip(label: '帮我分析代码', onTap: () => _input.text = '帮我分析下面的代码：', glass: glass),
          _PromptChip(label: '制定学习计划', onTap: () => _input.text = '帮我制定一个可执行的学习计划。', glass: glass),
        ]),
      ],
    )),
  );

  Widget _composer(prism.LiquidGlassStyle glass, prism.ColorScheme scheme) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14),
    child: prism.LiquidGlass(style: glass, borderRadius: BorderRadius.circular(27),
      shadows: const [BoxShadow(color: Color(0x18000000), blurRadius: 24, offset: Offset(0, 8))],
      child: Padding(padding: const EdgeInsets.fromLTRB(15, 10, 10, 9), child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: _input, enabled: !_restoring && !_storageUnavailable, minLines: 1, maxLines: 6, textCapitalization: TextCapitalization.sentences,
          onSubmitted: (_) => _send(), decoration: const InputDecoration(
            hintText: '向 DeepSeek 发送消息…', border: InputBorder.none, isDense: true,
            contentPadding: EdgeInsets.symmetric(vertical: 7))),
        Row(children: [
          _MiniToggle(icon: Icons.psychology_alt_rounded, label: '深度思考', selected: _thinking, onTap: () => setState(() => _thinking = !_thinking)),
          const SizedBox(width: 7),
          _MiniToggle(icon: Icons.travel_explore_rounded, label: '联网搜索', selected: _webSearch, onTap: () => setState(() => _webSearch = !_webSearch)),
          const Spacer(),
          GestureDetector(behavior: HitTestBehavior.opaque, onTap: _busy ? _stop : (_restoring || _storageUnavailable ? null : _send), child: AnimatedContainer(
            duration: const Duration(milliseconds: 180), width: 39, height: 39,
            decoration: BoxDecoration(color: _busy ? scheme.surfaceContainerHighest : scheme.primary, borderRadius: BorderRadius.circular(15)),
            child: Icon(_busy ? Icons.stop_rounded : Icons.arrow_upward_rounded,
              color: _busy ? scheme.onSurfaceVariant : scheme.onPrimary, size: 21),
          )),
        ]),
      ])),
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
      decoration: BoxDecoration(color: scheme.primary, borderRadius: BorderRadius.circular(21)),
      child: Text(message.content, style: TextStyle(color: scheme.onPrimary, height: 1.5, fontSize: 14)),
    ));
    return Padding(padding: const EdgeInsets.only(bottom: 20), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Container(width: 29, height: 29, margin: const EdgeInsets.only(right: 10, top: 3),
        decoration: BoxDecoration(color: scheme.primary.withValues(alpha: .13), borderRadius: BorderRadius.circular(10)),
        child: Icon(Icons.auto_awesome, size: 16, color: scheme.primary)),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('DeepSeek', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: scheme.onSurfaceVariant)),
        const SizedBox(height: 5),
        if (message.content.isEmpty && (message.status == MessageStatus.pending || message.status == MessageStatus.streaming)) const _TypingDots() else if (message.content.isNotEmpty) MarkdownBody(
          data: message.content, selectable: true,
          onTapLink: (_, href, title) { final uri = Uri.tryParse(href ?? ''); if (uri != null && (uri.scheme == 'https' || uri.scheme == 'http')) unawaited(launchUrl(uri, mode: LaunchMode.externalApplication)); },
          styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
            p: TextStyle(color: scheme.onSurface, height: 1.65, fontSize: 14),
            code: TextStyle(fontFamily: 'monospace', color: scheme.primary, backgroundColor: scheme.surfaceContainerHighest),
            codeblockDecoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
          ),
        ),
        if (message.status == MessageStatus.interrupted || message.status == MessageStatus.failed)
          Row(children: [
            Expanded(child: Text(message.status == MessageStatus.interrupted ? '回复已中断' : '生成失败',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant))),
            if (onRetry != null) TextButton(onPressed: onRetry, child: const Text('重新生成')),
          ]),
        for (final block in message.blocks)
          if (block['type'] == 'text' && block['citations'] is List)
            for (final citation in block['citations'] as List)
              if (citation is Map && citation['url'] is String)
                TextButton(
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
  final String label; final VoidCallback onTap; final prism.LiquidGlassStyle glass;
  @override Widget build(BuildContext context) => GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap,
    child: prism.LiquidGlass(style: glass, borderRadius: BorderRadius.circular(18),
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9), child: Text(label, style: const TextStyle(fontSize: 12)))));
}
class _MiniToggle extends StatelessWidget {
  const _MiniToggle({required this.icon, required this.label, required this.selected, required this.onTap});
  final IconData icon; final String label; final bool selected; final VoidCallback onTap;
  @override Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap, child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(color: selected ? scheme.primary.withValues(alpha: .12) : Colors.transparent, borderRadius: BorderRadius.circular(12)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(icon, size: 14, color: selected ? scheme.primary : scheme.onSurfaceVariant), const SizedBox(width: 5),
        Text(label, style: TextStyle(fontSize: 10, color: selected ? scheme.primary : scheme.onSurfaceVariant, fontWeight: selected ? FontWeight.w600 : FontWeight.normal))]),
    ));
  }
}
class _Orb extends StatelessWidget {
  const _Orb({required this.color, required this.size}); final Color color; final double size;
  @override Widget build(BuildContext context) => Container(width: size, height: size, decoration: BoxDecoration(shape: BoxShape.circle, color: color));
}
class _TypingDots extends StatelessWidget {
  const _TypingDots();
  @override Widget build(BuildContext context) => Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Row(children: [
    for (var i = 0; i < 3; i++) Container(width: 6, height: 6, margin: const EdgeInsets.only(right: 5),
      decoration: BoxDecoration(color: prism.Theme.of(context).colorScheme.primary.withValues(alpha: .45 + i * .15), shape: BoxShape.circle)),
  ]));
}
