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
  final _client = DeepSeekClient();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<ChatMessage> _messages = [];
  String? _apiKey;
  bool _busy = false;
  bool _thinking = true;
  bool _webSearch = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    try {
      final key = await _store.readApiKey();
      final history = await _store.readMessages();
      if (!mounted) return;
      setState(() { _apiKey = key; _messages.addAll(history); });
    } catch (_) {
      if (mounted) setState(() => _error = '无法读取本地数据，请重新配置 API Key。');
    }
  }

  Future<void> _save() => _store.saveMessages(_messages);

  Future<void> _configure() async {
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
    if (text.isEmpty || _busy) return;
    if (_apiKey == null || _apiKey!.isEmpty) { await _configure(); return; }
    _input.clear();
    setState(() {
      _error = null;
      _messages.add(ChatMessage(role: 'user', content: text));
      _messages.add(ChatMessage(role: 'assistant', content: ''));
      _busy = true;
    });
    await _save();
    final assistant = _messages.last;
    try {
      await for (final part in _client.streamReply(
        apiKey: _apiKey!, history: _messages.sublist(0, _messages.length - 1),
        thinking: _thinking, webSearch: _webSearch,
      )) {
        if (!mounted) return;
        setState(() => assistant.content += part);
        _jumpToBottom();
      }
      await _save();
    } catch (e) {
      if (mounted) setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        if (assistant.content.isEmpty) _messages.remove(assistant);
      });
    } finally {
      if (mounted) setState(() => _busy = false);
      await _save();
    }
  }

  void _jumpToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220), curve: Curves.easeOut,
      );
    });
  }

  void _newChat() async {
    if (_busy) return;
    setState(() { _messages.clear(); _error = null; });
    await _save();
  }

  @override
  void dispose() {
    _input.dispose(); _scroll.dispose(); _client.close(); super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = prism.Theme.of(context);
    final scheme = theme.colorScheme;
    final glass = prism.LiquidGlassStyle.regular(scheme);
    return Scaffold(
      backgroundColor: scheme.surface,
      resizeToAvoidBottomInset: true,
      body: Stack(children: [
        Positioned.fill(child: DecoratedBox(
          decoration: BoxDecoration(gradient: LinearGradient(
            begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [scheme.surface, scheme.surface, scheme.surface],
          )),
        )),
        Positioned(top: -110, right: -80, child: _Orb(color: scheme.primary.withValues(alpha: .15), size: 280)),
        Positioned(bottom: 90, left: -120, child: _Orb(color: const Color(0xFF6D8DFF).withValues(alpha: .12), size: 250)),
        SafeArea(child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 8),
            child: Row(children: [
              Container(width: 38, height: 38, decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(13), color: scheme.primary.withValues(alpha: .13)),
                child: Icon(Icons.auto_awesome_rounded, color: scheme.primary)),
              const SizedBox(width: 11),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('GlassSeek', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: scheme.onSurface)),
                Text(_apiKey == null ? '配置 API Key 开始使用' : 'DeepSeek · BYOK', style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant)),
              ])),
              _GlassIconButton(icon: Icons.add_rounded, onTap: _newChat, glass: glass),
              const SizedBox(width: 8),
              _GlassIconButton(icon: Icons.tune_rounded, onTap: _configure, glass: glass),
            ]),
          ),
          Expanded(child: _messages.isEmpty ? _welcome(scheme, glass) : ListView.builder(
            controller: _scroll, padding: const EdgeInsets.fromLTRB(18, 18, 18, 18),
            itemCount: _messages.length,
            itemBuilder: (_, i) => _MessageBubble(message: _messages[i], glass: glass, scheme: scheme),
          )),
          if (_error != null) Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
            child: Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12)),
          ),
          _composer(glass, scheme),
          const SizedBox(height: 8),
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
        TextField(controller: _input, minLines: 1, maxLines: 6, textCapitalization: TextCapitalization.sentences,
          onSubmitted: (_) => _send(), decoration: const InputDecoration(
            hintText: '向 DeepSeek 发送消息…', border: InputBorder.none, isDense: true,
            contentPadding: EdgeInsets.symmetric(vertical: 7))),
        Row(children: [
          _MiniToggle(icon: Icons.psychology_alt_rounded, label: '深度思考', selected: _thinking, onTap: () => setState(() => _thinking = !_thinking)),
          const SizedBox(width: 7),
          _MiniToggle(icon: Icons.travel_explore_rounded, label: '联网搜索', selected: _webSearch, onTap: () => setState(() => _webSearch = !_webSearch)),
          const Spacer(),
          GestureDetector(behavior: HitTestBehavior.opaque, onTap: _busy ? null : _send, child: AnimatedContainer(
            duration: const Duration(milliseconds: 180), width: 39, height: 39,
            decoration: BoxDecoration(color: _busy ? scheme.surfaceContainerHighest : scheme.primary, borderRadius: BorderRadius.circular(15)),
            child: Icon(_busy ? Icons.hourglass_top_rounded : Icons.arrow_upward_rounded,
              color: _busy ? scheme.onSurfaceVariant : scheme.onPrimary, size: 21),
          )),
        ]),
      ])),
    ),
  );
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message, required this.glass, required this.scheme});
  final ChatMessage message; final prism.LiquidGlassStyle glass; final prism.ColorScheme scheme;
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
        if (message.content.isEmpty) const _TypingDots() else MarkdownBody(
          data: message.content, selectable: true,
          styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
            p: TextStyle(color: scheme.onSurface, height: 1.65, fontSize: 14),
            code: TextStyle(fontFamily: 'monospace', color: scheme.primary, backgroundColor: scheme.surfaceContainerHighest),
            codeblockDecoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(12)),
          ),
        ),
      ])),
    ]));
  }
}

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({required this.icon, required this.onTap, required this.glass});
  final IconData icon; final VoidCallback onTap; final prism.LiquidGlassStyle glass;
  @override Widget build(BuildContext context) => GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap,
    child: prism.LiquidGlass(style: glass, borderRadius: BorderRadius.circular(15),
      child: SizedBox(width: 40, height: 40, child: Icon(icon, size: 19))));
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
