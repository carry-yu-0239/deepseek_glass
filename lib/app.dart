import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart' show TextCapitalization;
import 'package:prism_ui/icons/icons.dart';
import 'ui/prism_motion.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'api/deepseek_client.dart';
import 'models/chat_message.dart';
import 'models/generation_settings.dart';
import 'screens/settings_sheet.dart';
import 'screens/history_sheet.dart';
import 'ui/glass_chip.dart';
import 'ui/message_bubble.dart';
import 'storage/local_store.dart';

class GlassSeekApp extends StatefulWidget {
  const GlassSeekApp({super.key, this.clientFactory, this.store});
  final DeepSeekClient Function()? clientFactory;
  final LocalStore? store;
  @override
  State<GlassSeekApp> createState() => _GlassSeekAppState();
}

class _GlassSeekAppState extends State<GlassSeekApp> {
  late final _store = widget.store ?? LocalStore();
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
  GenerationSettings _settings = const GenerationSettings();
  final _files = <PlatformFile>[];
  final _focus = FocusNode();
  bool _picking = false;
  bool _uploading = false;
  bool get _hasKey => _apiKey?.isNotEmpty ?? false;
  bool get _ready =>
      !_busy && !_uploading && !_restoring && !_storageUnavailable;
  static const _images = {'jpg', 'jpeg', 'png', 'gif', 'webp'};
  static const _rich = {'pdf', 'doc', 'docx', 'ppt', 'pptx'};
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
      final preferences = await _store.readGenerationSettings();
      final saved = await _store.readSessions();
      if (!mounted) return;
      setState(() {
        _apiKey = key;
        _settings = preferences;
        if (saved.sessions.isNotEmpty) {
          _sessions
            ..clear()
            ..addAll(saved.sessions);
          _activeSession = _sessions.firstWhere(
            (s) => s.id == saved.activeId,
            orElse: () => _sessions.first,
          );
        }
        _restoring = false;
      });
      _jumpToBottom(force: true);
    } catch (_) {
      if (mounted)
        setState(() {
          _restoring = false;
          _storageUnavailable = true;
          _error = '无法读取本地会话';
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
    if (_restoring || _busy || _uploading) return;
    await prism.showFormSheet<void>(
      context: context,
      builder: (_) => SettingsSheet(
        initialKey: _apiKey ?? '',
        initial: _settings,
        onSave: (key, settings) async {
          if (key != (_apiKey ?? '')) {
            if (key.isEmpty) {
              await _store.clearApiKey();
            } else {
              await _store.saveApiKey(key);
            }
          }
          await _store.saveGenerationSettings(settings);
          if (mounted)
            setState(() {
              _apiKey = key;
              _settings = settings;
            });
        },
      ),
    );
  }

  DeepSeekClient _client() => widget.clientFactory?.call() ?? DeepSeekClient();

  Future<void> _pickFiles() async {
    if (!_ready || _picking || _files.length >= 5) return;
    _picking = true;
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.custom,
        withData: kIsWeb,
        allowedExtensions: [
          ..._images,
          ..._rich,
          'txt',
          'md',
          'csv',
          'json',
          'html',
          'py',
          'dart',
          'js',
        ],
      );
      if (!mounted || !_ready || result == null) return;
      final chosen = result.files
          .where(
            (file) =>
                (kIsWeb ? file.bytes != null : file.path != null) &&
                file.size > 0 &&
                file.size <=
                    (_images.contains(file.extension?.toLowerCase()) ||
                                _rich.contains(file.extension?.toLowerCase())
                            ? 64
                            : 32) *
                        1024 *
                        1024 &&
                !_files.any(
                  (item) => kIsWeb
                      ? item.name == file.name && item.size == file.size
                      : item.path == file.path,
                ),
          )
          .toList();
      final accepted = chosen.take(5 - _files.length).toList();
      setState(() {
        _files.addAll(accepted);
        _error = accepted.length < result.files.length
            ? '部分附件未添加：请检查大小、数量或重复文件'
            : null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = '无法打开附件');
    } finally {
      _picking = false;
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if ((text.isEmpty && _files.isEmpty) || !_ready) return;
    if (!_hasKey) {
      await _configure();
      return;
    }
    final files = List<PlatformFile>.of(_files);
    final blocks = <Map<String, dynamic>>[];
    if (files.isNotEmpty) {
      if (_settings.isPro &&
          files.any(
            (file) => _images.contains(file.extension?.toLowerCase()),
          )) {
        setState(() => _error = '图片需要使用 DeepSeek Flash');
        return;
      }
      final client = _client();
      final abort = Completer<void>();
      _activeClient = client;
      _abort = abort;
      setState(() {
        _uploading = true;
        _error = null;
      });
      try {
        for (final file in files) {
          if (abort.isCompleted || !mounted) return;
          blocks.add(
            await client.uploadFile(
              key: _apiKey!,
              name: file.name,
              bytes: file.xFile.openRead(),
              length: file.size,
              image: _images.contains(file.extension?.toLowerCase()),
              abortTrigger: abort.future,
            ),
          );
        }
      } catch (_) {
        if (mounted && !abort.isCompleted)
          setState(() => _error = '附件上传失败，请重试');
        return;
      } finally {
        client.close();
        _activeClient = null;
        _abort = null;
        if (mounted) setState(() => _uploading = false);
      }
      if (!mounted || abort.isCompleted) return;
      if (text.isNotEmpty) blocks.add({'type': 'text', 'text': text});
    }
    _input.clear();
    _files.clear();
    final message = ChatMessage(
      role: 'user',
      content: text,
      blocks: blocks,
      attachments: files.map((file) => file.name).toList(),
    );
    _entering
      ..clear()
      ..add(message);
    _messages.add(message);
    await _generate();
  }

  Future<void> _retry() async {
    if (!_ready || _messages.length < 2 || _messages.last.isUser) return;
    if (!_hasKey) {
      await _configure();
      return;
    }
    _entering.clear();
    if (_messages.last.status == MessageStatus.completed) {
      _branchAt(_messages.length - 1);
    } else {
      _messages.removeLast();
    }
    await _generate();
  }

  Future<void> _continue() async {
    if (!_ready || _messages.length < 2 || !_messages.last.canContinue) return;
    if (!_hasKey) {
      await _configure();
      return;
    }
    final reply = _messages.removeLast();
    await _generate(prefix: reply);
  }

  Future<void> _generate({ChatMessage? prefix}) async {
    final key = _apiKey!;
    final settings = _settings;
    final previous = prefix?.generation ?? settings;
    final requestSettings = GenerationSettings.fromJson({
      ...previous.toJson(),
      'maxTokens': settings.maxTokens,
    });
    final history = List<ChatMessage>.of(_messages);
    final assistant = ChatMessage(
      role: 'assistant',
      content: prefix?.content ?? '',
      status: MessageStatus.pending,
      generation: requestSettings,
      blocks: prefix?.blocks,
    );
    final oldBlocks = prefix?.blocks ?? const <Map<String, dynamic>>[];
    final client = _client();
    final abort = Completer<void>();
    _activeClient = client;
    _abort = abort;
    _activeReply = assistant;
    setState(() {
      _error = null;
      if (prefix == null) _entering.add(assistant);
      _messages.add(assistant);
      _busy = true;
    });
    _jumpToBottom(force: true);
    final buffer = StringBuffer(assistant.content);
    void refresh() {
      if (!mounted || abort.isCompleted) return;
      _refresh ??= Timer(
        Duration(milliseconds: buffer.length > 24000 ? 180 : 60),
        () {
          _refresh = null;
          if (!mounted) return;
          final follow = _nearBottom;
          assistant.content = buffer.toString();
          _revision.value++;
          if (follow) _jumpToBottom(force: true);
        },
      );
    }

    try {
      await _save();
      if (!mounted || abort.isCompleted) throw StateError('已停止生成');
      assistant.status = MessageStatus.streaming;
      _checkpoint = Timer.periodic(const Duration(seconds: 5), (_) {
        unawaited(_saveSafely());
      });
      await for (final part in client.streamReply(
        apiKey: key,
        history: history,
        thinking: requestSettings.thinking,
        webSearch: requestSettings.search,
        settings: requestSettings,
        prefix: prefix,
        abortTrigger: abort.future,
        onProgress: (blocks) {
          assistant.blocks = [...oldBlocks, ...blocks];
          refresh();
        },
        onComplete: (blocks) => assistant.blocks = [...oldBlocks, ...blocks],
        onStop: (reason) => assistant.stopReason = reason,
      )) {
        if (!mounted || abort.isCompleted) break;
        buffer.write(part);
        refresh();
      }
      if (abort.isCompleted) assistant.stopReason = 'stopped';
      assistant.status =
          abort.isCompleted || assistant.stopReason == 'max_tokens'
          ? MessageStatus.interrupted
          : MessageStatus.completed;
    } catch (e) {
      if (assistant.stopReason == 'refusal') {
        buffer.clear();
        assistant.blocks = [];
      }
      if (abort.isCompleted) assistant.stopReason = 'stopped';
      assistant.status = abort.isCompleted || buffer.isNotEmpty
          ? MessageStatus.interrupted
          : MessageStatus.failed;
      if (mounted && !abort.isCompleted) {
        final detail = e is FormatException
            ? e.message
            : e.toString().replaceFirst('Exception: ', '');
        setState(() => _error = detail.length > 135 ? '请求失败，请重试' : detail);
      }
    } finally {
      _refresh?.cancel();
      _refresh = null;
      _checkpoint?.cancel();
      _checkpoint = null;
      assistant.content = buffer.toString();
      if (assistant.status == MessageStatus.completed &&
          assistant.content.isEmpty) {
        assistant.status = MessageStatus.failed;
        if (mounted) _error = '未返回正文，请重试';
      }
      client.close();
      _activeClient = null;
      _activeReply = null;
      _abort = null;
      final save = _saveSafely();
      if (mounted) {
        final follow = _nearBottom;
        setState(() => _busy = false);
        if (follow) _jumpToBottom(force: true);
      }
      await save;
    }
  }

  void _setTools({bool? thinking, bool? search}) {
    final next = _settings.withTools(thinking: thinking, search: search);
    setState(() => _settings = next);
    unawaited(
      _store.saveGenerationSettings(next).catchError((Object _) {
        if (mounted) setState(() => _error = '无法保存设置');
      }),
    );
  }

  void _branchAt(int index) {
    _activeSession = ChatSession(
      messages: _messages
          .take(index)
          .map((message) => ChatMessage.fromJson(message.toJson()))
          .toList(),
    );
    _sessions.insert(0, _activeSession);
  }

  Future<String?> _askText(
    String title,
    String initial, {
    int lines = 1,
  }) async {
    return prism.showFloatingDialog<String>(
      context: context,
      child: TextDialog(title: title, initial: initial, lines: lines),
    );
  }

  Future<void> _edit(int index) async {
    if (!_ready || !_hasKey) return;
    final original = _messages[index];
    final edited = await _askText('编辑提问', original.content, lines: 5);
    if (!mounted || !_ready || edited == null || edited == original.content)
      return;
    final next = ChatMessage(
      role: 'user',
      content: edited,
      attachments: original.attachments,
      blocks: original.blocks.isEmpty
          ? null
          : [
              ...original.blocks.where((block) => block['type'] != 'text'),
              {'type': 'text', 'text': edited},
            ],
    );
    _branchAt(index);
    _messages.add(next);
    await _generate();
  }

  void _stop() {
    final abort = _abort;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  bool get _nearBottom =>
      !_scroll.hasClients || _scroll.position.extentAfter < 160;

  void _jumpToBottom({bool force = false}) {
    if (_scrollQueued || (!force && !_nearBottom)) return;
    _scrollQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollQueued = false;
      if (mounted && _scroll.hasClients)
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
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
    if (!_ready || _messages.isEmpty) return;
    setState(() {
      _entering.clear();
      _activeSession = ChatSession();
      _sessions.insert(0, _activeSession);
      _error = null;
      _input.clear();
      _files.clear();
    });
    unawaited(_saveSafely());
  }

  Future<void> _showHistory() async {
    if (!_ready) return;
    final selected = await prism.showSheet<ChatSession>(
      context: context,
      builder: (_) => HistorySheet(
        sessions: _sessions,
        active: _activeSession,
        rename: (session) async {
          final name = await _askText('重命名', session.title);
          if (!mounted || name == null) return;
          setState(() => session.name = name);
          await _saveSafely();
        },
        remove: (session) async {
          final yes = await prism.showFloatingDialog<bool>(
            context: context,
            child: const ConfirmDelete(),
          );
          if (yes != true || !mounted) return;
          setState(() {
            _sessions.remove(session);
            if (_sessions.isEmpty) _sessions.add(ChatSession());
            if (identical(_activeSession, session)) {
              _activeSession = _sessions.first;
              _input.clear();
              _files.clear();
              _error = null;
            }
          });
          await _saveSafely();
        },
      ),
    );
    if (!mounted ||
        selected == null ||
        !_ready ||
        identical(selected, _activeSession))
      return;
    setState(() {
      _entering.clear();
      _activeSession = selected;
      _error = null;
      _input.clear();
      _files.clear();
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
    _focus.dispose();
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
                title: Text(
                  'GlassSeek',
                  style: prism.AppTextStyle.headline.of(
                    context,
                    emphasized: true,
                  ),
                ),
                actions: [
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: MediaQuery.disableAnimationsOf(context)
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: _barActions(),
                          )
                        : prism.TonalButtonGroup(children: _barActions()),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color.alphaBlend(
                      scheme.primary.withValues(alpha: .065),
                      scheme.surface,
                    ),
                    scheme.surface,
                    Color.alphaBlend(
                      scheme.secondary.withValues(alpha: .10),
                      scheme.surface,
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            top: -110,
            right: -80,
            child: _Orb(
              color: scheme.primary.withValues(alpha: .19),
              size: 280,
            ),
          ),
          Positioned(
            bottom: 90,
            left: -120,
            child: _Orb(
              color: const Color(0xFF6D8DFF).withValues(alpha: .17),
              size: 250,
            ),
          ),
          SafeArea(
            child: Stack(
              children: [
                Positioned.fill(
                  child: PrismPresence(
                    token: (_activeSession.id, _messages.isEmpty),
                    child: _messages.isEmpty
                        ? Padding(
                            padding: EdgeInsets.only(
                              top: 12,
                              bottom: _composerHeight + 12,
                            ),
                            child: _welcome(context, scheme, glass),
                          )
                        : ListView.builder(
                            key: ValueKey(_activeSession.id),
                            controller: _scroll,
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: EdgeInsets.fromLTRB(
                              18,
                              12,
                              18,
                              _composerHeight + 24,
                            ),
                            itemCount: _messages.length,
                            itemBuilder: (_, i) {
                              final message = _messages[i];
                              final lastReply =
                                  i == _messages.length - 1 &&
                                  !message.isUser &&
                                  _ready;
                              Widget bubble() => MessageBubble(
                                message: message,
                                scheme: scheme,
                                onRetry: lastReply ? _retry : null,
                                onContinue: lastReply && message.canContinue
                                    ? _continue
                                    : null,
                                onEdit: message.isUser && _ready
                                    ? () => _edit(i)
                                    : null,
                              );

                              return PrismPresence(
                                key: ObjectKey(message),
                                token: message,
                                animateOnMount: _entering.remove(message),
                                child: identical(message, _activeReply)
                                    ? ValueListenableBuilder<int>(
                                        valueListenable: _revision,
                                        builder: (_, value, child) => bubble(),
                                      )
                                    : bubble(),
                              );
                            },
                          ),
                  ),
                ),
                Positioned(
                  bottom: 8,
                  left: 0,
                  right: 0,
                  child: NotificationListener<SizeChangedLayoutNotification>(
                    onNotification: (_) {
                      _measureComposer();
                      return false;
                    },
                    child: SizeChangedLayoutNotifier(
                      child: Column(
                        key: _composerKey,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          prism.AnimatedEntries(
                            children: [
                              if (_error != null)
                                Padding(
                                  key: const ValueKey('chat-error'),
                                  padding: const EdgeInsets.fromLTRB(
                                    18,
                                    0,
                                    18,
                                    8,
                                  ),
                                  child: Text(
                                    _error!,
                                    style: prism.AppTextStyle.footnote
                                        .of(context)
                                        .copyWith(color: scheme.error),
                                  ),
                                ),
                            ],
                          ),
                          _composer(context, glass, scheme),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _barActions() => [
    prism.IconButton(
      key: const ValueKey('history'),
      tooltip: '对话历史',
      icon: const GlyphIcon(ChatGlyphs.history),
      onPressed: _ready ? _showHistory : null,
    ),
    prism.IconButton(
      key: const ValueKey('new-chat'),
      tooltip: '新对话',
      icon: const GlyphIcon(ChatGlyphs.add),
      onPressed: _ready ? _newChat : null,
    ),
    prism.IconButton(
      key: const ValueKey('settings'),
      tooltip: '设置',
      icon: const GlyphIcon(ChatGlyphs.settings),
      onPressed: _busy || _uploading ? null : _configure,
    ),
  ];

  Widget _welcome(
    BuildContext context,
    prism.ColorScheme scheme,
    prism.LiquidGlassStyle glass,
  ) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: ShapeDecoration(
              shape: prism.AppShape.xxl,
              gradient: LinearGradient(
                colors: [
                  scheme.primary.withValues(alpha: .22),
                  scheme.secondary.withValues(alpha: .12),
                ],
              ),
            ),
            child: Center(
              child: GlyphIcon(
                ChatGlyphs.sparkle,
                size: 38,
                color: scheme.primary,
              ),
            ),
          ),
          const SizedBox(height: 22),
          Text(
            '新对话',
            style: prism.AppTextStyle.title1.of(context, emphasized: true),
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              GlassChip(
                label: '解释一个复杂概念',
                onTap: () => _input.text = '请用通俗易懂的方式解释一个复杂概念。',
                glass: glass,
              ),
              GlassChip(
                label: '帮我分析代码',
                onTap: () => _input.text = '帮我分析下面的代码：',
                glass: glass,
              ),
              GlassChip(
                label: '制定学习计划',
                onTap: () => _input.text = '帮我制定一个可执行的学习计划。',
                glass: glass,
              ),
            ],
          ),
        ],
      ),
    ),
  );

  Widget _composer(
    BuildContext context,
    prism.LiquidGlassStyle glass,
    prism.ColorScheme scheme,
  ) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14),
    child: prism.LiquidGlass(
      style: glass,
      borderRadius: prism.AppRadius.xxl,
      shadows: const [
        BoxShadow(
          color: Color(0x18000000),
          blurRadius: 24,
          offset: Offset(0, 8),
        ),
      ],
      child: prism.SurfaceScope(
        level: prism.SurfaceLevel.floatingOf(scheme),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 9),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_files.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 4,
                    children: [
                      for (final file in _files)
                        prism.TextButton(
                          onPressed: _uploading
                              ? null
                              : () => setState(() => _files.remove(file)),
                          child: Text(
                            '${file.name} ×',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                  ),
                ),

              prism.TextField(
                key: const ValueKey('composer-input'),
                controller: _input,
                focusNode: _focus,
                enabled: !_restoring && !_storageUnavailable && !_uploading,
                minLines: 1,
                maxLines: 6,
                textCapitalization: TextCapitalization.sentences,
                onSubmitted: (_) => _send(),
                decoration: const prism.InputDecoration(
                  hintText: '向 DeepSeek 发送消息…',
                  border: prism.NoInputBorder(),
                  isDense: true,
                  filled: false,
                  contentPadding: EdgeInsets.symmetric(vertical: 7),
                ),
              ),
              Row(
                children: [
                  prism.IconButton(
                    tooltip: '添加附件',
                    onPressed: _ready ? _pickFiles : null,
                    icon: const GlyphIcon(ChatGlyphs.attachment),
                  ),
                  Expanded(
                    child: Wrap(
                      spacing: 3,
                      runSpacing: 4,
                      children: [
                        _MiniToggle(
                          glyph: ChatGlyphs.thinking,
                          label: '深度思考',
                          selected: _settings.thinking,
                          onTap: () => _setTools(thinking: !_settings.thinking),
                        ),
                        _MiniToggle(
                          glyph: ChatGlyphs.globe,
                          label: '联网搜索',
                          selected: _settings.search,
                          onTap: () => _setTools(search: !_settings.search),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  ElasticControl(
                    enabled: _busy || _uploading || _ready,
                    child: prism.IconButton.filled(
                      key: const ValueKey('send-stop'),
                      tooltip: _uploading ? '取消上传' : (_busy ? '停止生成' : '发送消息'),
                      onPressed: _busy || _uploading
                          ? _stop
                          : (_ready ? _send : null),
                      style: prism.ButtonStyle.from(
                        backgroundColor: _busy
                            ? scheme.surfaceContainerHighest
                            : scheme.primary,
                        foregroundColor: _busy
                            ? scheme.onSurfaceVariant
                            : scheme.onPrimary,
                        shape: prism.AppShape.full,
                      ),
                      icon: PrismPresence(
                        token: _busy || _uploading,
                        child: GlyphIcon(
                          _busy || _uploading
                              ? ChatGlyphs.stop
                              : ChatGlyphs.send,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _MiniToggle extends StatelessWidget {
  const _MiniToggle({
    required this.glyph,
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final Glyph glyph;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return ElasticControl(
      child: prism.PressSurface(
        fill: selected
            ? scheme.primary.withValues(alpha: .12)
            : prism.Colors.transparent,
        foreground: selected ? scheme.primary : scheme.onSurfaceVariant,
        shape: prism.AppShape.md,
        selected: selected,
        tapTarget: const Size(44, 44),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        textStyle: prism.AppTextStyle.footnote.of(context),
        onPressed: onTap,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconTheme.merge(
              data: const IconThemeData(size: 16),
              child: MediaQuery.disableAnimationsOf(context)
                  ? GlyphIcon(glyph, fill: selected ? 1 : 0)
                  : AnimatedGlyph(glyph: glyph, filled: selected),
            ),
            const SizedBox(width: 5),
            Text(label),
          ],
        ),
      ),
    );
  }
}

class _Orb extends StatelessWidget {
  const _Orb({required this.color, required this.size});
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(shape: BoxShape.circle, color: color),
  );
}
