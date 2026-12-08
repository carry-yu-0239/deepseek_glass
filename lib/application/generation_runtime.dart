import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../api/deepseek_client.dart';
import '../models/chat_message.dart';
import '../models/generation_settings.dart';
import '../models/reply_failure.dart';
import '../models/usage.dart';
import '../services/android_bridge.dart';

/// Owns live reply execution, one run per session, and the shared checkpoint
/// clock. The application seals and authorizes requests; the history layer
/// owns persistence. Neither needs access to stream buffers or run timers.
final class GenerationRuntime {
  GenerationRuntime({required this.checkpointHistory});

  final Future<bool> Function() checkpointHistory;
  final _runs = <String, ActiveGeneration>{};
  Timer? _checkpointTimer;

  ActiveGeneration? runFor(String sessionId) => _runs[sessionId];
  bool contains(String sessionId) => _runs.containsKey(sessionId);
  int get activeCount => _runs.length;
  Set<String> get sessionIds => _runs.keys.toSet();

  void stop(String sessionId, {ActiveGeneration? expected}) {
    final run = _runs[sessionId];
    if (run != null && (expected == null || identical(run, expected))) {
      run._stop();
    }
  }

  void revoke(String sessionId) {
    final run = _runs[sessionId];
    if (run == null) return;
    run._scopeRevoked = true;
    run._stop();
  }

  void checkpoint(String sessionId) => _runs[sessionId]?._checkpointData();
  void syncDisplay(String sessionId) => _runs[sessionId]?._syncDisplay();

  /// The pending reply is inserted synchronously before the first save. The
  /// provider may be contacted only after that save and a live policy recheck.
  Future<void> execute({
    required ChatSession session,
    required DeepSeekClient client,
    required ChatMessage assistant,
    required List<ChatMessage> history,
    required ChatMessage? prefix,
    required ChatMessage? sealedPrefix,
    required GenerationSettings requestSettings,
    required String key,
    required String? sourcePrompt,
    required bool Function() alive,
    required bool Function() showStreaming,
    required bool Function() canDispatch,
    required Future<void> Function() savePending,
    required VoidCallback onStart,
    required VoidCallback markDirty,
    required VoidCallback onRegistered,
    required VoidCallback onTitleChanged,
    required void Function(DeepSeekUsage) recordUsage,
    required VoidCallback onRefresh,
    required VoidCallback onFinalized,
    required VoidCallback afterFinalSave,
  }) async {
    assert(!_runs.containsKey(session.id), 'Session already has a generation');
    final oldBlocks = prefix?.blocks ?? const <Map<String, dynamic>>[];
    final run = ActiveGeneration._(
      client,
      assistant,
      requestSettings.thinking,
      key,
      sourcePrompt,
    );
    final buffer = StringBuffer(assistant.content);
    final baseLength = buffer.length;
    DeepSeekBlockUpdate? latestBlocks, shownBlocks;
    bool finalBlocks = false;
    void snapshot({required bool full}) {
      assistant.content = buffer.toString();
      if (!finalBlocks &&
          latestBlocks != null &&
          (full || !identical(shownBlocks, latestBlocks))) {
        shownBlocks = latestBlocks;
        assistant.blocks = [
          ...oldBlocks,
          ...latestBlocks!.snapshot(includeText: full),
        ];
      }
    }

    run._syncDisplay = () => snapshot(full: false);
    run._checkpointData = () => snapshot(full: true);
    client.generateTitle =
        session.name == null && history.length == 1 && prefix == null;
    client.onTitle = (title) {
      if (session.name == null && title.trim().isNotEmpty) {
        session.name = title.trim();
        markDirty();
        onTitleChanged();
      }
    };
    client.onWebCitation = (value) {
      final citation = value.shifted(baseLength);
      if (citation.offset > buffer.length ||
          assistant.webCitations.length >= 32 ||
          assistant.webCitations.any(
            (item) =>
                item.offset == citation.offset && item.url == citation.url,
          ))
        return;
      assistant.webCitations = List.unmodifiable([
        ...assistant.webCitations,
        citation,
      ]);
      markDirty();
    };
    final previousUsage = prefix?.usage;
    client.onEffectiveSettings = (effective) {
      assistant.effectiveGeneration = effective;
      markDirty();
    };
    client.onUsage = (latest) {
      recordUsage(latest);
      assistant.usage = previousUsage?.plus(latest) ?? latest;
      markDirty();
    };
    onStart();
    _runs[session.id] = run;
    markDirty();
    onRegistered();
    unawaited(
      AndroidBridge.generationStarted(session.id, title: session.title),
    );

    void notify() {
      if (!alive() || run._abort.isCompleted) return;
      if (showStreaming()) onRefresh();
    }

    void refresh() {
      if (!alive() || run._abort.isCompleted || !showStreaming()) return;
      run._refresh ??= Timer(
        Duration(milliseconds: buffer.length > 24000 ? 170 : 60),
        () {
          run._refresh = null;
          if (!alive() || !showStreaming()) return;
          run._syncDisplay();
          notify();
        },
      );
    }

    client.onBlockUpdate = (update) {
      markDirty();
      latestBlocks = update;
      final type = update.blockType;
      if (run._firstTextAt == null) {
        if (type == 'server_tool_use') {
          run._phase = update.toolName == 'deepseek_read_url'
              ? '正在阅读链接'
              : '正在联网搜索';
        } else if (type == 'thinking') {
          run._phase = '正在思考';
        }
      }
      refresh();
    };

    var submitted = false;
    try {
      await savePending();
      submitted = true;
      if (!alive() || run._abort.isCompleted) throw StateError('已停止生成');
      if (!canDispatch()) {
        throw const DeepSeekFailure(
          '授权已变化',
          kind: ReplyFailureKind.scopeChanged,
        );
      }
      assistant.status = MessageStatus.streaming;
      _checkpointTimer ??= Timer.periodic(const Duration(seconds: 5), (_) {
        unawaited(checkpointHistory());
      });
      run._pulse = Timer.periodic(const Duration(seconds: 1), (_) {
        run._rate = run._measureRate();
        unawaited(
          AndroidBridge.generationProgress(
            session.id,
            characters: buffer.length - baseLength,
            stage: switch (run._phase) {
              '正在思考' => 'thinking',
              '正在联网搜索' || '正在阅读链接' => 'searching',
              _ => null,
            },
          ),
        );
        if (alive() && showStreaming()) run._statusRevision.value++;
      });
      final wireClock = Stopwatch()..start();
      await for (final part in client.streamReply(
        apiKey: key,
        history: history,
        thinking: requestSettings.thinking,
        webSearch: requestSettings.search,
        settings: requestSettings,
        prefix: sealedPrefix,
        abortTrigger: run._abort.future,
        onComplete: (blocks) {
          assistant.blocks = [...oldBlocks, ...blocks];
          finalBlocks = true;
        },
        onStop: (reason) => assistant.stopReason = reason,
      )) {
        if (!alive() || run._abort.isCompleted) break;
        if (part.isNotEmpty && run._firstTextAt == null) {
          run._firstTextAt = run._watch.elapsed;
          assistant.firstResponseMs = wireClock.elapsedMilliseconds;
        }
        run._phase = '正在生成';
        buffer.write(part);
        markDirty();
        run._characters = buffer.length - baseLength;
        refresh();
      }
      if (run._abort.isCompleted) assistant.stopReason = 'stopped';
      assistant.status =
          run._abort.isCompleted || assistant.stopReason == 'max_tokens'
          ? MessageStatus.interrupted
          : MessageStatus.completed;
    } catch (e) {
      if (assistant.stopReason == 'refusal') {
        buffer.clear();
        assistant.blocks = [];
        finalBlocks = true;
      }
      if (run._abort.isCompleted) assistant.stopReason = 'stopped';
      assistant.status = run._abort.isCompleted || buffer.isNotEmpty
          ? MessageStatus.interrupted
          : MessageStatus.failed;
      if (!run._abort.isCompleted) {
        final failure = _generationFailure(e, submitted: submitted);
        assistant.failure = failure;
        if (assistant.status == MessageStatus.interrupted &&
            const {
              ReplyFailureKind.timeout,
              ReplyFailureKind.connection,
            }.contains(failure.kind)) {
          assistant.stopReason = 'network_interrupted';
        }
      }
    } finally {
      run._disposeTimers();
      run._checkpointData();
      if (run._scopeRevoked) {
        assistant.stopReason = 'scope_revoked';
        assistant.failure = ReplyFailure(ReplyFailureKind.scopeChanged);
      }
      if (assistant.status == MessageStatus.completed &&
          assistant.content.isEmpty) {
        assistant.status = MessageStatus.failed;
        assistant.failure = ReplyFailure(ReplyFailureKind.response);
      }
      client.close();
      _runs.remove(session.id);
      run._statusRevision.dispose();
      if (_runs.isEmpty) {
        _checkpointTimer?.cancel();
        _checkpointTimer = null;
      }
      unawaited(
        AndroidBridge.generationFinished(
          session.id,
          succeeded: assistant.status == MessageStatus.completed,
          cancelled: run._abort.isCompleted,
        ),
      );
      markDirty();
      final save = checkpointHistory();
      onFinalized();
      await save;
      afterFinalSave();
    }
  }

  void dispose() {
    _checkpointTimer?.cancel();
    for (final run in _runs.values) {
      run._stop();
      run._client.close();
      run._disposeTimers();
    }
  }

  static ReplyFailure _generationFailure(
    Object error, {
    required bool submitted,
  }) {
    if (!submitted) return ReplyFailure(ReplyFailureKind.storage);
    if (error is TimeoutException)
      return ReplyFailure(ReplyFailureKind.timeout);
    if (error is FormatException)
      return ReplyFailure(ReplyFailureKind.response);
    if (error is DeepSeekFailure) {
      final status = error.statusCode;
      final kind =
          error.kind ??
          switch (status) {
            401 || 403 => ReplyFailureKind.authentication,
            402 => ReplyFailureKind.balance,
            408 || 504 => ReplyFailureKind.timeout,
            429 => ReplyFailureKind.rateLimited,
            int code when code >= 500 => ReplyFailureKind.service,
            _ => ReplyFailureKind.response,
          };
      return ReplyFailure(kind, httpStatus: status);
    }
    return ReplyFailure(ReplyFailureKind.unknown);
  }
}

final class ActiveGeneration {
  ActiveGeneration._(
    this._client,
    this.reply,
    bool thinking,
    this.credential,
    this.projectPrompt,
  ) : _phase = thinking ? '正在思考' : '正在生成';
  final String credential;
  final String? projectPrompt;
  bool _scopeRevoked = false;
  final DeepSeekClient _client;
  final ChatMessage reply;
  final _abort = Completer<void>();
  final _statusRevision = ValueNotifier<int>(0);

  bool get stopping => _abort.isCompleted;
  Duration get elapsed => _watch.elapsed;
  Duration? get firstTextAt => _firstTextAt;
  String get phase => _phase;
  int get rate => _rate;
  ValueListenable<int> get statusRevision => _statusRevision;

  void _stop() {
    if (!_abort.isCompleted) _abort.complete();
  }

  late VoidCallback _syncDisplay, _checkpointData;
  final _watch = Stopwatch()..start();
  Duration? _firstTextAt;
  String _phase;
  int _characters = 0;
  final _samples = Queue<({int time, int count})>();
  int _measureRate() {
    final now = _watch.elapsedMilliseconds;
    _samples.addLast((time: now, count: _characters));
    while (_samples.length > 1 && now - _samples.first.time > 3000) {
      _samples.removeFirst();
    }
    final oldest = _samples.first;
    final elapsed = now - oldest.time;
    return elapsed < 500
        ? 0
        : ((_characters - oldest.count) * 1000 / elapsed).round();
  }

  int _rate = 0;
  Timer? _refresh, _pulse;
  void _disposeTimers() {
    _refresh?.cancel();
    _pulse?.cancel();
    _watch.stop();
  }
}
