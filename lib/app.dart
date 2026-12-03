import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart' show TextCapitalization;
import 'package:prism_ui/icons/icons.dart';
import 'ui/prism_motion.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'api/deepseek_client.dart';
import 'api/request_history.dart';
import 'models/chat_message.dart';
import 'models/generation_settings.dart';
import 'models/usage.dart';
import 'screens/settings_sheet.dart';
import 'screens/history_sheet.dart';
import 'ui/glass_chip.dart';
import 'ui/glass_controls.dart';
import 'ui/composer_send_control.dart';
import 'ui/message_bubble.dart';
import 'storage/local_store.dart';
import 'services/android_bridge.dart';
import 'services/android_speech.dart';
import 'ui/attachment_preview.dart';
import 'screens/usage_sheet.dart';
import 'screens/prompt_templates.dart';
import 'screens/appearance_sheet.dart';
import 'ui/appearance_backdrop.dart';
import 'ui/appearance_scope.dart';
import 'ui/appearance_workspace.dart';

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
  final _runs = <String, _GenerationRun>{};
  final _drafts = <String, ({String text, List<PlatformFile> files})>{};
  _GenerationRun? get _activeRun => _runs[_activeSession.id];
  bool get _busy => _activeRun != null;
  bool get _canNavigate => !_uploading && !_restoring && !_storageUnavailable;
  bool _restoring = true;
  bool _storageUnavailable = false;
  GenerationSettings _settings = const GenerationSettings();
  final _files = <PlatformFile>[];
  final _focus = FocusNode();
  bool _picking = false;
  bool _uploading = false;
  bool get _hasKey => _apiKey?.isNotEmpty ?? false;
  bool get _ready =>
      !_busy &&
      !_uploading &&
      !_recording &&
      !_startingRecording &&
      !_restoring &&
      !_storageUnavailable;
  static const _images = {'jpg', 'jpeg', 'png', 'gif', 'webp'};
  static const _rich = {'pdf', 'doc', 'docx', 'ppt', 'pptx'};
  String? _error;
  final _speech = DeepSeekSpeech();
  StreamSubscription<AndroidIncomingShare>? _shares;
  StreamSubscription<String>? _openSession;
  ChatSession? _recordingSession;
  bool _startingRecording = false;
  String? _requestedSession;
  final _queuedShares = <AndroidIncomingShare>[];
  bool _recording = false;
  String? _recordingKey;
  bool _transcribing = false;
  ChatMessage? _speaking;
  int _speechEpoch = 0;
  double? _uploadProgress;

  Completer<void>? _abort;
  DeepSeekClient? _activeClient;

  bool _scrollQueued = false;
  int _phoneTab = 1;
  int _settingsRevision = 0;
  Timer? _voiceHoldTimer;
  int? _voicePointer;
  Offset? _voiceOrigin;
  bool get _hasComposerInput =>
      _input.text.trim().isNotEmpty || _files.isNotEmpty;
  double _composerHeight = 140;

  @override
  void initState() {
    super.initState();
    _activeSession = ChatSession();
    _sessions.add(_activeSession);
    _shares = AndroidBridge.incoming.listen(_receiveShare);
    _openSession = AndroidBridge.openSession.listen(_openFromNotification);
    unawaited(
      _restore().then((_) async {
        if (!mounted) return;
        final target =
            _requestedSession ?? await AndroidBridge.takeOpenSession();
        if (target != null) _openFromNotification(target);
        final pending = await AndroidBridge.takeIncoming();
        if (!mounted) return;
        final queued = [..._queuedShares, ...pending];
        _queuedShares.clear();
        for (final share in queued) {
          _receiveShare(share);
        }
      }),
    );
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
    if (_restoring || _uploading) return;
    await prism.showFormSheet<void>(
      context: context,
      builder: (_) => _settingsPanel(),
    );
  }

  SettingsSheet _settingsPanel({bool inline = false}) => SettingsSheet(
    key: inline ? ValueKey(('settings-inline', _settingsRevision)) : null,
    initialKey: _apiKey ?? '',
    initial: _settings,
    inline: inline,
    hasDocument: (!inline || _phoneTab == 2) && _hasDocumentContext,
    onAppearance: () => showGlassAppearance(context),
    onUsage: _showUsage,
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
          if (!inline) _settingsRevision++;
        });
    },
  );

  bool get _hasDocumentContext =>
      _files.any((file) => !AttachmentImages.isImage(file)) ||
      requestHistory([
        ..._messages,
        ChatMessage(role: 'user', content: ''),
      ]).any((message) {
        final blocks = message['content'];
        return blocks is List &&
            blocks.whereType<Map>().any((block) => block['type'] == 'document');
      });

  DeepSeekClient _client() => widget.clientFactory?.call() ?? DeepSeekClient();

  Future<void> _pickFiles() async {
    if (!_ready || _picking || _files.length >= 5) return;
    final openingSession = _activeSession;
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
      if (!mounted ||
          !_ready ||
          result == null ||
          !identical(openingSession, _activeSession))
        return;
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

  bool _isValidAttachment(PlatformFile file) =>
      (kIsWeb ? file.bytes != null : file.path != null) &&
      {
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
      }.contains(file.extension?.toLowerCase()) &&
      file.size > 0 &&
      file.size <=
          (_images.contains(file.extension?.toLowerCase()) ||
                      _rich.contains(file.extension?.toLowerCase())
                  ? 64
                  : 32) *
              1024 *
              1024;

  GenerationSettings _resolveMode(ComposerSendMode mode) {
    final thinking =
        mode == ComposerSendMode.standard ||
        mode == ComposerSendMode.reasoningOnly;
    final online =
        mode == ComposerSendMode.standard || mode == ComposerSendMode.webOnly;
    return _settings.withTools(
      thinking: thinking,
      search: online,
      readLinks: online && _settings.readLinks,
    );
  }

  Future<void> _send([
    ComposerSendMode mode = ComposerSendMode.standard,
  ]) async {
    final text = _input.text.trim();
    if ((text.isEmpty && _files.isEmpty) || !_ready || _transcribing) return;
    if (!_hasKey) {
      await _configure();
      return;
    }
    final selectedSettings = _resolveMode(mode);
    final files = List<PlatformFile>.of(_files);
    final blocks = <Map<String, dynamic>>[];
    final pictures = <String, String>{};
    if (files.isNotEmpty) {
      if (selectedSettings.isPro &&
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
      var sent = 0;
      final total = files.fold<int>(0, (amount, file) => amount + file.size);
      final updates = Stopwatch()..start();
      Stream<List<int>> progress(PlatformFile file) async* {
        await for (final bytes in file.xFile.openRead()) {
          sent += bytes.length;
          if (mounted && (updates.elapsedMilliseconds >= 85 || sent >= total)) {
            setState(
              () => _uploadProgress = (sent / total).clamp(0, 1).toDouble(),
            );
            updates.reset();
          }
          yield bytes;
        }
      }

      setState(() {
        _uploading = true;
        _uploadProgress = 0;
        _error = null;
      });
      try {
        for (final file in files) {
          if (abort.isCompleted || !mounted) return;
          blocks.add(
            await client.uploadFile(
              key: _apiKey!,
              name: file.name,
              bytes: progress(file),
              length: file.size,
              image: _images.contains(file.extension?.toLowerCase()),
              abortTrigger: abort.future,
            ),
          );
        }
        if (mounted && !abort.isCompleted) {
          for (final file in files.where(AttachmentImages.isImage)) {
            final local = await AttachmentImages.save(file);
            if (local != null) {
              var label = file.name;
              var sequence = 2;
              while (pictures.containsKey(label)) {
                label = '${file.name} ($sequence)';
                sequence++;
              }
              pictures[label] = local;
            }
          }
        }
      } catch (_) {
        if (mounted && !abort.isCompleted)
          setState(() => _error = '附件上传失败，请重试');
        return;
      } finally {
        client.close();
        _activeClient = null;
        _abort = null;
        if (mounted)
          setState(() {
            _uploading = false;
            _uploadProgress = null;
          });
        if (_queuedShares.isNotEmpty) {
          scheduleMicrotask(() {
            if (!_canNavigate || !mounted) return;
            final pending = List.of(_queuedShares);
            _queuedShares.clear();
            for (final share in pending) {
              _receiveShare(share);
            }
          });
        }
      }
      if (!mounted || abort.isCompleted) {
        for (final name in pictures.values) {
          unawaited(AttachmentImages.delete(name));
        }
        return;
      }
      if (text.isNotEmpty) blocks.add({'type': 'text', 'text': text});
    }
    playGlassFeedback(context, primary: true);
    _input.clear();
    _files.clear();
    _drafts.remove(_activeSession.id);
    final message = ChatMessage(
      role: 'user',
      content: text,
      blocks: blocks,
      attachments: files.map((file) => file.name).toList(),
      attachmentImages: pictures,
    );
    _entering
      ..clear()
      ..add(message);
    _messages.add(message);
    await _generate(options: selectedSettings);
  }

  Future<void> _retry() async {
    if (!_ready || _messages.length < 2 || _messages.last.isUser) return;
    if (!_hasKey) {
      await _configure();
      return;
    }
    final settings =
        _messages.last.generation ?? _resolveMode(ComposerSendMode.standard);
    _entering.clear();
    if (_messages.last.status == MessageStatus.completed) {
      _branchAt(_messages.length - 1);
    } else {
      _messages.removeLast();
    }
    await _generate(options: settings);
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

  Future<void> _generate({
    ChatMessage? prefix,
    GenerationSettings? options,
  }) async {
    final session = _activeSession;
    if (_runs.containsKey(session.id)) return;
    final key = _apiKey!;
    final settings = _settings;
    final previous =
        prefix?.generation ??
        options ??
        _resolveMode(ComposerSendMode.standard);
    final requestSettings = GenerationSettings.fromJson({
      ...previous.toJson(),
      'maxTokens': settings.maxTokens,
    });
    final history = List<ChatMessage>.of(session.messages);
    final assistant = ChatMessage(
      role: 'assistant',
      content: prefix?.content ?? '',
      status: MessageStatus.pending,
      generation: requestSettings,
      blocks: prefix?.blocks,
      usage: prefix?.usage,
    );
    final oldBlocks = prefix?.blocks ?? const <Map<String, dynamic>>[];
    final client = _client();
    final run = _GenerationRun(client, assistant, requestSettings.thinking);
    final buffer = StringBuffer(assistant.content);
    final baseLength = buffer.length;
    client.generateTitle =
        session.name == null && history.length == 1 && prefix == null;
    client.onTitle = (title) {
      if (session.name == null && title.trim().isNotEmpty) {
        session.name = title.trim();
        if (mounted) setState(() {});
      }
    };
    final previousUsage = prefix?.usage;
    client.onUsage = (latest) {
      _store.usageLedger = _store.usageLedger.plus(latest);
      assistant.usage = previousUsage?.plus(latest) ?? latest;
    };
    setState(() {
      _error = null;
      if (prefix == null) _entering.add(assistant);
      session.messages.add(assistant);
      _runs[session.id] = run;
    });
    bool isCurrent() => identical(_activeSession, session);
    _jumpToBottom(force: true);
    unawaited(
      AndroidBridge.generationStarted(session.id, title: session.title),
    );

    void notify() {
      if (!mounted || run.abort.isCompleted) return;
      if (isCurrent()) {
        final follow = _nearBottom;
        _revision.value++;
        if (follow) _jumpToBottom(force: true);
      }
    }

    void refresh() {
      if (!mounted || run.abort.isCompleted) return;
      run.refresh ??= Timer(
        Duration(milliseconds: buffer.length > 24000 ? 170 : 60),
        () {
          run.refresh = null;
          if (!mounted) return;
          assistant.content = buffer.toString();
          notify();
        },
      );
    }

    try {
      await _save();
      if (!mounted || run.abort.isCompleted) throw StateError('已停止生成');
      assistant.status = MessageStatus.streaming;
      run.checkpoint = Timer.periodic(const Duration(seconds: 5), (_) {
        unawaited(_saveSafely());
      });
      run.pulse = Timer.periodic(const Duration(seconds: 1), (_) {
        unawaited(
          AndroidBridge.generationProgress(
            session.id,
            characters: buffer.length - baseLength,
            stage: switch (run.phase) {
              '正在思考' => 'thinking',
              '正在联网搜索' || '正在阅读链接' => 'searching',
              _ => null,
            },
          ),
        );
        notify();
      });
      await for (final part in client.streamReply(
        apiKey: key,
        history: history,
        thinking: requestSettings.thinking,
        webSearch: requestSettings.search,
        settings: requestSettings,
        prefix: prefix,
        abortTrigger: run.abort.future,
        onProgress: (blocks) {
          assistant.blocks = [...oldBlocks, ...blocks];
          final last = blocks.lastOrNull;
          final type = last?['type'];
          if (type == 'server_tool_use' && run.firstTextAt == null) {
            run.phase = last?['name'] == 'deepseek_read_url'
                ? '正在阅读链接'
                : '正在联网搜索';
          } else if (type == 'thinking' && run.firstTextAt == null) {
            run.phase = '正在思考';
          }
          refresh();
        },
        onComplete: (blocks) => assistant.blocks = [...oldBlocks, ...blocks],
        onStop: (reason) => assistant.stopReason = reason,
      )) {
        if (!mounted || run.abort.isCompleted) break;
        run.firstTextAt ??= run.watch.elapsed;
        run.phase = '正在生成';
        buffer.write(part);
        run.characters = buffer.length - baseLength;
        refresh();
      }
      if (run.abort.isCompleted) assistant.stopReason = 'stopped';
      assistant.status =
          run.abort.isCompleted || assistant.stopReason == 'max_tokens'
          ? MessageStatus.interrupted
          : MessageStatus.completed;
    } catch (e) {
      if (assistant.stopReason == 'refusal') {
        buffer.clear();
        assistant.blocks = [];
      }
      if (run.abort.isCompleted) assistant.stopReason = 'stopped';
      assistant.status = run.abort.isCompleted || buffer.isNotEmpty
          ? MessageStatus.interrupted
          : MessageStatus.failed;
      if (mounted && isCurrent() && !run.abort.isCompleted) {
        final detail = e is FormatException
            ? e.message
            : e.toString().replaceFirst('Exception: ', '');
        setState(() => _error = detail.length > 135 ? '请求失败，请重试' : detail);
      }
    } finally {
      run.disposeTimers();
      assistant.content = buffer.toString();
      if (assistant.status == MessageStatus.completed &&
          assistant.content.isEmpty) {
        assistant.status = MessageStatus.failed;
        if (mounted && isCurrent()) _error = '未返回正文，请重试';
      }
      client.close();
      _runs.remove(session.id);
      unawaited(
        AndroidBridge.generationFinished(
          session.id,
          succeeded: assistant.status == MessageStatus.completed,
          cancelled: run.abort.isCompleted,
        ),
      );
      final save = _saveSafely();
      if (mounted) {
        final follow = isCurrent() && _nearBottom;
        setState(() {});
        if (follow) _jumpToBottom(force: true);
      }
      await save;
    }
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
    final sourceSession = _activeSession;
    final priorReply = index + 1 < _messages.length
        ? _messages[index + 1]
        : null;
    final options =
        priorReply?.generation ?? _resolveMode(ComposerSendMode.standard);
    final edited = await _askText('编辑提问', original.content, lines: 5);
    if (!mounted ||
        !_ready ||
        !identical(_activeSession, sourceSession) ||
        edited == null ||
        edited == original.content)
      return;
    final next = ChatMessage(
      role: 'user',
      content: edited,
      attachments: original.attachments,
      attachmentImages: original.attachmentImages,
      blocks: original.blocks.isEmpty
          ? null
          : [
              ...original.blocks.where((block) => block['type'] != 'text'),
              {'type': 'text', 'text': edited},
            ],
    );
    _branchAt(index);
    _messages.add(next);
    await _generate(options: options);
  }

  void _stop() {
    final abort = _uploading ? _abort : _activeRun?.abort;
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

  void _rememberDraft() {
    if (_input.text.isEmpty && _files.isEmpty) {
      _drafts.remove(_activeSession.id);
    } else {
      _drafts[_activeSession.id] = (text: _input.text, files: List.of(_files));
    }
  }

  void _activate(
    ChatSession session, {
    bool save = true,
    bool remember = true,
  }) {
    if (identical(session, _activeSession)) return;
    if (remember) _rememberDraft();
    final draft = _drafts[session.id];
    setState(() {
      _activeSession = session;
      _error = null;
      _input.text = draft?.text ?? '';
      _files
        ..clear()
        ..addAll(draft?.files ?? []);
    });
    _jumpToBottom(force: true);
    if (save) unawaited(_saveSafely());
  }

  void _showConversation() {
    if (_phoneTab != 1) setState(() => _phoneTab = 1);
  }

  void _selectPhoneTab(int index) {
    if (_phoneTab == index ||
        _restoring ||
        _uploading ||
        ((index != 1) && (_recording || _startingRecording)) ||
        (index == 0 && _storageUnavailable))
      return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _phoneTab = index);
  }

  void _newChat() {
    _showConversation();
    if (!_canNavigate ||
        (_messages.isEmpty && _input.text.isEmpty && _files.isEmpty))
      return;
    playGlassFeedback(context);
    final session = ChatSession();
    _sessions.insert(0, session);
    _activate(session);
  }

  Future<void> _renameSession(ChatSession session) async {
    final name = await _askText('重命名', session.title);
    if (!mounted || name == null) return;
    setState(() => session.name = name);
    await _saveSafely();
  }

  Future<void> _removeSession(ChatSession session) async {
    if (_runs.containsKey(session.id)) {
      setState(() => _error = '请先停止这条对话的生成');
      return;
    }
    final yes = await prism.showFloatingDialog<bool>(
      context: context,
      child: const ConfirmDelete(),
    );
    if (yes != true || !mounted || _runs.containsKey(session.id)) return;
    _sessions.remove(session);
    _drafts.remove(session.id);
    if (_sessions.isEmpty) _sessions.add(ChatSession());
    if (identical(_activeSession, session)) {
      _activate(
        _sessions.firstWhere(
          (item) => !item.archived,
          orElse: () => _sessions.first,
        ),
        save: false,
        remember: false,
      );
    } else {
      setState(() {});
    }
    await _saveSafely();
    final retained = _sessions
        .expand((item) => item.messages)
        .expand((message) => message.attachmentImages.values)
        .toSet();
    for (final name
        in session.messages
            .expand((message) => message.attachmentImages.values)
            .toSet()) {
      if (!retained.contains(name)) unawaited(AttachmentImages.delete(name));
    }
  }

  Future<void> _historyChanged(ChatSession session) async {
    if (!mounted) return;
    if (session.archived && identical(session, _activeSession)) {
      final candidates = _sessions.where((item) => !item.archived);
      if (candidates.isEmpty) _sessions.insert(0, ChatSession());
      _activate(_sessions.firstWhere((item) => !item.archived), save: false);
    } else {
      setState(() {});
    }
    await _saveSafely();
  }

  HistorySheet _history({bool inline = false}) => HistorySheet(
    sessions: _sessions,
    active: _activeSession,
    rename: _renameSession,
    remove: _removeSession,
    onChanged: _historyChanged,
    inline: inline,
    onSelect: inline
        ? (session) {
            if (_canNavigate) {
              _activate(session);
              _showConversation();
            }
          }
        : null,
    generatingSessionIds: _runs.keys.toSet(),
  );

  Future<void> _showHistory() async {
    if (!_canNavigate) return;
    final selected = await prism.showSheet<ChatSession>(
      context: context,
      builder: (_) => _history(),
    );
    if (!mounted || selected == null || !_canNavigate) return;
    _activate(selected);
    _showConversation();
  }

  Future<void> _showTemplates() async {
    if (!_canNavigate) return;
    final value = await prism.showFormSheet<String>(
      context: context,
      builder: (_) => const PromptTemplatesSheet(),
    );
    if (value != null && mounted) {
      _input.text = value;
      _input.selection = TextSelection.collapsed(offset: value.length);
      _focus.requestFocus();
    }
  }

  void _showUsage() {
    unawaited(
      showUsageSheet(
        context,
        apiKey: _apiKey ?? '',
        records: [
          _store.usageLedger,
          ..._sessions
              .expand((session) => session.messages)
              .map((message) => message.usage)
              .whereType<DeepSeekUsage>(),
        ],
      ),
    );
  }

  void _openFromNotification(String id) {
    if (!mounted) return;
    if (!_canNavigate) {
      _requestedSession = id;
      return;
    }
    _requestedSession = null;
    final session = _sessions
        .where((candidate) => candidate.id == id)
        .firstOrNull;
    if (session != null) {
      _activate(session);
      _showConversation();
    }
  }

  void _receiveShare(AndroidIncomingShare share) {
    if (!mounted) return;
    if (!_canNavigate) {
      _queuedShares.add(share);
      return;
    }
    if (_messages.isNotEmpty || _input.text.isNotEmpty || _files.isNotEmpty) {
      final fresh = ChatSession();
      _sessions.insert(0, fresh);
      _activate(fresh);
    }
    setState(() {
      final text = share.text.trim();
      _input.text = share.fromSelection && text.isNotEmpty
          ? '请解释这段文字：\n\n$text'
          : text;
      _input.selection = TextSelection.collapsed(offset: _input.text.length);
      final valid = share.files.where(_isValidAttachment).take(5).toList();
      _files.addAll(valid);
      if (valid.length < share.files.length || share.rejectedFiles > 0)
        _error = '部分附件未添加';
    });
    _showConversation();
    if (share.fromSelection && _input.text.isNotEmpty) {
      final session = _activeSession;
      final initial = _input.text;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(session, _activeSession)) {
          unawaited(_quickQuestion(session, initial));
        }
      });
    } else {
      _focus.requestFocus();
    }
  }

  Future<void> _quickQuestion(ChatSession session, String initial) async {
    final query = await _askText('快捷提问', initial, lines: 5);
    if (!mounted || !identical(session, _activeSession) || query == null)
      return;
    _input.text = query;
    _input.selection = TextSelection.collapsed(offset: query.length);
    _focus.requestFocus();
  }

  void _startFieldVoiceHold(PointerDownEvent event) {
    if (event.buttons & kPrimaryButton == 0 ||
        _voicePointer != null ||
        !_speech.available ||
        _hasComposerInput ||
        !_ready ||
        _transcribing)
      return;
    _voicePointer = event.pointer;
    _voiceOrigin = event.position;
    _voiceHoldTimer = Timer(const Duration(milliseconds: 500), () {
      if (!mounted || _hasComposerInput || !_ready || _transcribing) return;
      _focus.unfocus();
      unawaited(_toggleRecording());
    });
  }

  void _moveFieldVoiceHold(PointerMoveEvent event) {
    if (event.pointer == _voicePointer &&
        _voiceOrigin != null &&
        (event.position - _voiceOrigin!).distanceSquared > 100) {
      _resetFieldVoiceHold(event);
    }
  }

  void _resetFieldVoiceHold(PointerEvent event) {
    if (event.pointer != _voicePointer) return;
    _voiceHoldTimer?.cancel();
    _voicePointer = null;
    _voiceOrigin = null;
  }

  Future<void> _toggleRecording() async {
    if (_transcribing || _startingRecording || (!_ready && !_recording)) return;
    if (!_recording) {
      final key = _apiKey;
      if (key == null || key.isEmpty) {
        await _configure();
        return;
      }
      final session = _activeSession;
      setState(() => _startingRecording = true);
      try {
        await _speech.startRecording();
        if (mounted)
          setState(() {
            _recording = true;
            _recordingSession = session;
            _recordingKey = key;
            _error = null;
          });
      } catch (_) {
        if (mounted) setState(() => _error = '无法使用麦克风');
      } finally {
        if (mounted) setState(() => _startingRecording = false);
      }
      return;
    }
    final session = _recordingSession ?? _activeSession;
    final key = _recordingKey;
    _recordingKey = null;
    _recordingSession = null;
    setState(() {
      _recording = false;
      _transcribing = true;
    });
    try {
      if (key == null) {
        await _speech.cancelRecording();
        return;
      }
      final text = (await _speech.stopRecordingAndTranscribe(key)).trim();
      if (!mounted || text.isEmpty) return;
      if (identical(_activeSession, session)) {
        _input.text = _input.text.isEmpty ? text : '${_input.text} $text';
        _input.selection = TextSelection.collapsed(offset: _input.text.length);
        _focus.requestFocus();
      } else {
        final draft = _drafts[session.id];
        _drafts[session.id] = (
          text: [
            draft?.text,
            text,
          ].whereType<String>().where((line) => line.isNotEmpty).join(' '),
          files: draft?.files ?? [],
        );
      }
    } catch (_) {
      if (mounted) setState(() => _error = '语音识别失败，请重试');
    } finally {
      if (mounted) setState(() => _transcribing = false);
    }
  }

  Future<void> _readAloud(ChatMessage message) async {
    if (!_hasKey) {
      await _configure();
      return;
    }
    final epoch = ++_speechEpoch;
    final stop = identical(_speaking, message);
    setState(() => _speaking = stop ? null : message);
    try {
      await _speech.stopSpeaking();
      if (!mounted || stop || epoch != _speechEpoch) return;
      await _speech.speak(_apiKey!, message.content);
    } catch (_) {
      if (mounted && epoch == _speechEpoch) setState(() => _error = '朗读失败，请重试');
    } finally {
      if (mounted && epoch == _speechEpoch) setState(() => _speaking = null);
    }
  }

  @override
  void dispose() {
    _voiceHoldTimer?.cancel();
    _shares?.cancel();
    _openSession?.cancel();
    if (_recording || _startingRecording) {
      unawaited(_speech.cancelRecording().catchError((Object _) {}));
    }
    _stop();
    _activeClient?.close();
    for (final run in _runs.values) {
      if (!run.abort.isCompleted) run.abort.complete();
      run.client.close();
      run.disposeTimers();
    }
    unawaited(_speech.dispose().catchError((Object _) {}));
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
    final phone =
        MediaQuery.sizeOf(context).width -
            MediaQuery.paddingOf(context).horizontal <
        glassTabletBreakpoint;
    final showDock = phone && MediaQuery.viewInsetsOf(context).bottom == 0;
    final inset = showDock ? prism.NavigationDock.heightOf(context) + 14 : 0.0;
    return PopScope<void>(
      canPop: !phone || _phoneTab == 1,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && phone && _phoneTab != 1) _selectPhoneTab(1);
      },
      child: prism.PrismScaffold(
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
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GlassToolGroup(children: _barActions()),
                          const SizedBox(width: 4),
                          GlassActionMenu(
                            buttonKey: const ValueKey('chat-more'),
                            tooltip: '更多',
                            enabled: _canNavigate,
                            items: [
                              prism.PopupMenuItem(
                                label: '提示词模板',
                                glyph: ChatGlyphs.sparkle,
                                onPressed: _showTemplates,
                              ),
                              prism.PopupMenuItem(
                                label: '外观',
                                glyph: ChatGlyphs.settings,
                                onPressed: () => showGlassAppearance(context),
                              ),
                              prism.PopupMenuItem(
                                label: '余额与用量',
                                glyph: ChatGlyphs.history,
                                onPressed: _showUsage,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        body: Stack(
          children: [
            const Positioned.fill(child: GlassAppearanceBackdrop()),
            SafeArea(
              child: Stack(
                children: [
                  Positioned.fill(
                    bottom: inset,
                    child: IndexedStack(
                      index: phone
                          ? switch (_phoneTab) {
                              0 => 1,
                              1 => 0,
                              _ => 2,
                            }
                          : 0,
                      sizing: StackFit.expand,
                      children: [
                        TickerMode(
                          enabled: !phone || _phoneTab == 1,
                          child: GlassWorkspaceLayout(
                            history: _history(inline: true),
                            conversation: Stack(
                              children: [
                                Positioned.fill(
                                  child: PrismPresence(
                                    token: (
                                      _activeSession.id,
                                      _messages.isEmpty,
                                    ),
                                    child: _messages.isEmpty
                                        ? Padding(
                                            padding: EdgeInsets.only(
                                              top: 12,
                                              bottom: _composerHeight + 12,
                                            ),
                                            child: _welcome(
                                              context,
                                              scheme,
                                              glass,
                                            ),
                                          )
                                        : ListView.builder(
                                            key: ValueKey(_activeSession.id),
                                            controller: _scroll,
                                            keyboardDismissBehavior:
                                                ScrollViewKeyboardDismissBehavior
                                                    .onDrag,
                                            padding: EdgeInsets.fromLTRB(
                                              18,
                                              12,
                                              18,
                                              _composerHeight + 24,
                                            ),
                                            itemCount: _messages.length,
                                            itemBuilder: (_, i) {
                                              final message = _messages[i];
                                              final run = _activeRun;
                                              final lastReply =
                                                  i == _messages.length - 1 &&
                                                  !message.isUser &&
                                                  _ready;
                                              Widget bubble() {
                                                final active =
                                                    run != null &&
                                                    identical(
                                                      run.reply,
                                                      message,
                                                    );
                                                return Column(
                                                  crossAxisAlignment:
                                                      CrossAxisAlignment
                                                          .stretch,
                                                  children: [
                                                    if (active)
                                                      _liveStatus(context, run),
                                                    MessageBubble(
                                                      message: message,
                                                      scheme: scheme,
                                                      onRetry: lastReply
                                                          ? _retry
                                                          : null,
                                                      onContinue:
                                                          lastReply &&
                                                              message
                                                                  .canContinue
                                                          ? _continue
                                                          : null,
                                                      onEdit:
                                                          message.isUser &&
                                                              _ready
                                                          ? () => _edit(i)
                                                          : null,
                                                      onSpeak:
                                                          _speech.available &&
                                                              !message.isUser &&
                                                              message
                                                                  .content
                                                                  .isNotEmpty &&
                                                              !active
                                                          ? () => _readAloud(
                                                              message,
                                                            )
                                                          : null,
                                                      speaking: identical(
                                                        _speaking,
                                                        message,
                                                      ),
                                                    ),
                                                    if (message
                                                        .attachmentImages
                                                        .isNotEmpty)
                                                      Padding(
                                                        padding:
                                                            const EdgeInsets.only(
                                                              left: 38,
                                                              bottom: 10,
                                                            ),
                                                        child: AttachmentStrip(
                                                          items: [
                                                            for (final entry
                                                                in message
                                                                    .attachmentImages
                                                                    .entries)
                                                              (
                                                                name: entry.key,
                                                                draft: null,
                                                                saved:
                                                                    entry.value,
                                                              ),
                                                          ],
                                                        ),
                                                      ),
                                                  ],
                                                );
                                              }

                                              return PrismPresence(
                                                key: ObjectKey(message),
                                                token: message,
                                                animateOnMount: _entering
                                                    .remove(message),
                                                child:
                                                    identical(
                                                      message,
                                                      run?.reply,
                                                    )
                                                    ? ValueListenableBuilder<
                                                        int
                                                      >(
                                                        valueListenable:
                                                            _revision,
                                                        builder: (_, _, _) =>
                                                            bubble(),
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
                                  child:
                                      NotificationListener<
                                        SizeChangedLayoutNotification
                                      >(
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
                                                      key: const ValueKey(
                                                        'chat-error',
                                                      ),
                                                      padding:
                                                          const EdgeInsets.fromLTRB(
                                                            18,
                                                            0,
                                                            18,
                                                            8,
                                                          ),
                                                      child: Text(
                                                        _error!,
                                                        style: prism
                                                            .AppTextStyle
                                                            .footnote
                                                            .of(context)
                                                            .copyWith(
                                                              color:
                                                                  scheme.error,
                                                            ),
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
                        ),
                        if (phone)
                          TickerMode(
                            enabled: _phoneTab == 0,
                            child: _history(inline: true),
                          ),
                        if (phone)
                          TickerMode(
                            enabled: _phoneTab == 2,
                            child: _restoring
                                ? const Center(
                                    child: prism.ActivityIndicator(
                                      semanticLabel: '正在读取设置',
                                    ),
                                  )
                                : _settingsPanel(inline: true),
                          ),
                      ],
                    ),
                  ),
                  if (phone)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: GlassPhoneDock(
                        visible: showDock,
                        index: _phoneTab,
                        onSelected: _selectPhoneTab,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _liveStatus(BuildContext context, _GenerationRun run) {
    final elapsed = run.watch.elapsed.inSeconds;
    final fromText = run.firstTextAt;
    final rate = fromText == null
        ? 0
        : (run.characters /
                  ((run.watch.elapsed - fromText).inMilliseconds.clamp(
                        1,
                        600000,
                      ) /
                      1000))
              .round();
    final detail = fromText == null
        ? '${elapsed} 秒'
        : (run.watch.elapsed - fromText).inMilliseconds >= 800 && rate > 0
        ? '$rate 字符/秒'
        : '${elapsed} 秒';
    final scheme = prism.Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 40, bottom: 8),
        child: prism.LiquidGlass(
          style: prism.LiquidGlassStyle.pill(scheme),
          borderRadius: prism.AppRadius.full,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              '${run.phase} · $detail',
              style: prism.AppTextStyle.caption1.of(context),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _barActions() => [
    prism.IconButton(
      key: const ValueKey('history'),
      tooltip: '对话历史',
      icon: const GlyphIcon(ChatGlyphs.history),
      onPressed: _canNavigate ? _showHistory : null,
    ),
    prism.IconButton(
      key: const ValueKey('new-chat'),
      tooltip: '新对话',
      icon: const GlyphIcon(ChatGlyphs.add),
      onPressed: _canNavigate ? _newChat : null,
    ),
    prism.IconButton(
      key: const ValueKey('settings'),
      tooltip: '设置',
      icon: const GlyphIcon(ChatGlyphs.settings),
      onPressed: _uploading ? null : _configure,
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
                AttachmentStrip(
                  items: [
                    for (final file in _files)
                      (name: file.name, draft: file, saved: null),
                  ],
                  onRemove: _uploading
                      ? null
                      : (i) => setState(() => _files.removeAt(i)),
                  progress: _uploadProgress,
                ),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _input,
                builder: (context, value, _) {
                  final hasInput =
                      value.text.trim().isNotEmpty || _files.isNotEmpty;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Listener(
                        behavior: HitTestBehavior.translucent,
                        onPointerDown: _startFieldVoiceHold,
                        onPointerMove: _moveFieldVoiceHold,
                        onPointerUp: _resetFieldVoiceHold,
                        onPointerCancel: _resetFieldVoiceHold,
                        child: prism.TextField(
                          key: const ValueKey('composer-input'),
                          controller: _input,
                          focusNode: _focus,
                          enabled:
                              !_restoring &&
                              !_storageUnavailable &&
                              !_uploading,
                          enableInteractiveSelection:
                              hasInput || !_speech.available,
                          minLines: 1,
                          maxLines: 6,
                          textCapitalization: TextCapitalization.sentences,
                          onSubmitted: (_) {
                            if (hasInput) unawaited(_send());
                          },
                          decoration: prism.InputDecoration(
                            hintText: _recording
                                ? '正在录音…'
                                : (_transcribing
                                      ? '正在识别…'
                                      : '向 DeepSeek 发送消息…'),
                            border: const prism.NoInputBorder(),
                            isDense: true,
                            filled: false,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 7,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          GlassToolGroup(
                            fused: true,
                            size: prism.TonalButtonSize.section,
                            children: [
                              prism.IconButton(
                                tooltip: '添加附件',
                                onPressed: _ready ? _pickFiles : null,
                                icon: const GlyphIcon(ChatGlyphs.attachment),
                              ),
                              prism.IconButton(
                                tooltip: '提示词模板',
                                onPressed: _showTemplates,
                                icon: const GlyphIcon(ChatGlyphs.sparkle),
                              ),
                            ],
                          ),
                          const Spacer(),
                          ComposerSendControl(
                            key: const ValueKey('send-stop'),
                            hasContent: hasInput,
                            enabled:
                                _busy ||
                                _uploading ||
                                _recording ||
                                (!_transcribing &&
                                    _ready &&
                                    (hasInput || _speech.available)),
                            recording: _recording,
                            onStop: _busy || _uploading ? _stop : null,
                            stopLabel: _uploading ? '取消上传' : '停止生成',
                            onSend: (mode) => unawaited(_send(mode)),
                            onVoice: () {
                              if (!_recording && _hasComposerInput) {
                                unawaited(_send());
                              } else {
                                unawaited(_toggleRecording());
                              }
                            },
                          ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _GenerationRun {
  _GenerationRun(this.client, this.reply, bool thinking)
    : phase = thinking ? '正在思考' : '正在生成';
  final DeepSeekClient client;
  final ChatMessage reply;
  final abort = Completer<void>();
  final watch = Stopwatch()..start();
  Duration? firstTextAt;
  String phase;
  int characters = 0;
  Timer? refresh, checkpoint, pulse;
  void disposeTimers() {
    refresh?.cancel();
    checkpoint?.cancel();
    pulse?.cancel();
    watch.stop();
  }
}
