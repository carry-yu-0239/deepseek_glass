import 'dart:async';

import 'package:uuid/uuid.dart';

import '../models/chat_message.dart';
import '../models/classroom.dart';
import '../models/classroom_audio_job.dart';
import '../services/classroom_audio.dart';
import '../services/classroom_audio_queue.dart';
import '../services/classroom_capture_handoff.dart';
import '../storage/classroom_audio_job_store.dart';

/// Owns the single native capture, per-chat manual upload authorization, and
/// pending-audio observations. Conversation membership, durable classroom
/// records, presentation and persistence policy remain with the caller.
class ClassroomRecording {
  ClassroomRecording({
    required ClassroomAudio audio,
    required ClassroomAudioJobStore jobs,
    required Future<ClassroomSnapshot> Function(String) readClassroom,
    required Future<void> Function(AudioJob) commit,
    required bool Function() isMounted,
    required bool Function(ChatSession) isCurrent,
    required bool Function(String) hasOwner,
    required bool Function(ChatSession) deletionPending,
    required String? Function() credential,
    required bool Function() inForeground,
    required bool Function() isPaused,
    required Future<void>? Function() stopSpeech,
    required void Function(ChatSession) didStart,
    required void Function(String) publish,
    required void Function() captureChanged,
    required void Function() didStop,
    required String? Function(String) errorOf,
    required void Function(String, String?) setError,
  }) : _audio = audio,
       _jobs = jobs,
       _handoff = ClassroomCaptureHandoff(
         audio: audio,
         jobs: jobs,
         readClassroom: readClassroom,
         commit: commit,
       ),
       _queue = ClassroomAudioQueue(
         store: jobs,
         recognize: audio.recognize,
         commit: commit,
       ),
       _isMounted = isMounted,
       _isCurrent = isCurrent,
       _hasOwner = hasOwner,
       _deletionPending = deletionPending,
       _credential = credential,
       _inForeground = inForeground,
       _isPaused = isPaused,
       _stopSpeech = stopSpeech,
       _didStart = didStart,
       _publish = publish,
       _captureChanged = captureChanged,
       _didStop = didStop,
       _errorOf = errorOf,
       _setError = setError;

  final ClassroomAudio _audio;
  final ClassroomAudioJobStore _jobs;
  final ClassroomCaptureHandoff _handoff;
  final ClassroomAudioQueue _queue;
  final bool Function() _isMounted, _inForeground, _isPaused;
  final bool Function(ChatSession) _isCurrent, _deletionPending;
  final bool Function(String) _hasOwner;
  final String? Function() _credential;
  final Future<void>? Function() _stopSpeech;
  final void Function(ChatSession) _didStart;
  final void Function(String) _publish;
  final void Function() _captureChanged, _didStop;
  final String? Function(String) _errorOf;
  final void Function(String, String?) _setError;

  final _fences = <String, ClassroomCaptureFence>{};
  final _pendingCounts = <String, int>{};
  final _queuedJobs = <String, List<AudioJob>>{};
  final _manualResume = <String, Object>{};
  ChatSession? _owner;
  String? _captureKey, _captureToken;
  ClassroomPhase _phase = ClassroomPhase.idle;
  int _epoch = 0;
  Future<void>? _stopping, _collecting;
  Timer? _timer;
  bool _disposed = false;

  ChatSession? get owner => _owner;
  String? get captureToken => _captureToken;
  ClassroomPhase get phase => _phase;
  bool get canStart => !_disposed && _owner == null && _stopping == null;
  int? pendingCount(String id) => _pendingCounts[id];
  ClassroomCaptureFence? fence(String id) => _fences[id];
  List<AudioJob> queuedJobs(String id) => _queuedJobs[id] ?? const [];
  bool get _alive => !_disposed && _isMounted();
  bool _owns(String id) => _alive && _hasOwner(id);

  Future<void> start(ChatSession session, String key) async {
    if (!_alive || !canStart) return;
    final epoch = ++_epoch;
    final captureToken = const Uuid().v4();
    _owner = session;
    _captureKey = key;
    _captureToken = captureToken;
    _fences.remove(session.id);
    _queue.allowAccountRetry();
    _phase = ClassroomPhase.starting;
    _setError(session.id, null);
    _captureChanged();
    try {
      // Do not introduce a scheduling yield if there is no active TTS.
      if (_stopSpeech() case final stop?) await stop;
      if (!_alive || epoch != _epoch) return;
      await _audio.start(classroomId: session.id, captureEpoch: captureToken);
      if (!_alive || epoch != _epoch) return;
      if (!_isCurrent(session) || _isPaused() || !session.classroomMode) {
        await pause();
        return;
      }
      _phase = ClassroomPhase.recording;
      _didStart(session);
      _timer = Timer.periodic(
        const Duration(milliseconds: 1200),
        (_) => unawaited(poll()),
      );
      _publish(session.id);
    } catch (_) {
      if (!_alive || epoch != _epoch) return;
      _owner = null;
      _captureKey = null;
      _captureToken = null;
      _setError(session.id, '无法启动转录，请检查麦克风权限');
    } finally {
      if (_alive) _captureChanged();
    }
  }

  Future<void> refreshPending(String id) async {
    try {
      final jobs = await _jobs.list(id);
      if (!_owns(id)) return;
      _queuedJobs[id] = List.unmodifiable(jobs);
      _pendingCounts[id] = jobs.length;
      _publish(id);
    } catch (_) {
      // Recording remains independent of a failed queue view read.
    }
  }

  Future<void> _driveQueue(
    ChatSession session,
    String key, {
    Object? manual,
  }) async {
    bool authorized(AudioJob job) =>
        _owns(job.classroomId) &&
        job.classroomId == session.id &&
        !_deletionPending(session) &&
        _isCurrent(session) &&
        session.classroomMode &&
        _inForeground() &&
        _credential() == key &&
        (manual == null
            ? _owner == session && _phase == ClassroomPhase.recording
            : identical(_manualResume[session.id], manual));
    final result = await _queue.drain(session.id, key, authorized: authorized);
    if (!_owns(session.id)) return;
    if (result.accountBlocked) {
      _setError(session.id, '转录账户暂不可用，录音已保留');
    } else if (result.storageIssue) {
      _setError(session.id, '部分转录待保存，录音已保留');
    } else if (result.committed > 0 &&
        const {
          '转录账户暂不可用，录音已保留',
          '部分转录待保存，录音已保留',
        }.contains(_errorOf(session.id))) {
      _setError(session.id, null);
    }
    await refreshPending(session.id);
  }

  Future<void> poll({bool flush = false}) async {
    final session = _owner;
    if (!_alive ||
        session == null ||
        _phase != ClassroomPhase.recording ||
        _collecting != null) {
      return;
    }
    var ended = false;
    final collecting = () async {
      try {
        final result = await _handoff.collect(
          session.id,
          flush: flush,
          authorized: () => _owns(session.id),
        );
        ended = result.ended;
        if (!_owns(session.id)) return;
        if (result.fence case final fence?) {
          if (fence.captureEpoch == _captureToken) {
            _fences[session.id] = fence;
          }
        }
        if (result.pending case final count?)
          _pendingCounts[session.id] = count;
        if (result.issue) _setError(session.id, '部分录音仍待领取');
        _publish(session.id);
      } catch (_) {
        if (_alive) _setError(session.id, '录音暂未入队，将再次尝试');
      }
    }();
    _collecting = collecting;
    await collecting;
    if (!identical(_collecting, collecting)) return;
    _collecting = null;
    // Native take can complete after disposal; do not launch another stop or ASR.
    if (!_alive || _owner != session || _phase != ClassroomPhase.recording) {
      return;
    }
    if (ended) {
      await pause();
      return;
    }
    final key = _captureKey;
    if (key != null && _inForeground()) {
      unawaited(_driveQueue(session, key));
    }
  }

  /// Called only after the user explicitly requests retained-audio processing
  /// and the host verifies that recording and current scope allow it.
  Future<void> resumePending(ChatSession session, String key) async {
    if (!_alive) return;
    final token = Object();
    _manualResume[session.id] = token;
    _queue.allowAccountRetry();
    _setError(session.id, null);
    try {
      final result = await _handoff.collect(
        session.id,
        authorized: () =>
            _owns(session.id) && identical(_manualResume[session.id], token),
      );
      if (result.issue && _alive) _setError(session.id, '部分录音仍待领取');
      if (!identical(_manualResume[session.id], token)) return;
      await refreshPending(session.id);
      do {
        final before = _pendingCounts[session.id] ?? 0;
        await _driveQueue(session, key, manual: token);
        final remaining = _pendingCounts[session.id] ?? 0;
        if (remaining == 0 || remaining >= before) break;
      } while (identical(_manualResume[session.id], token));
    } finally {
      if (identical(_manualResume[session.id], token)) {
        _manualResume.remove(session.id);
      }
    }
  }

  void background() {
    for (final id in _manualResume.keys.toList()) {
      _queue.cancelUploads(id);
    }
    _manualResume.clear();
    if (_phase == ClassroomPhase.recording ||
        _phase == ClassroomPhase.starting) {
      unawaited(pause());
    }
  }

  void switchFrom(String id) {
    if (_manualResume.remove(id) != null) _queue.cancelUploads(id);
    if (_owner != null) unawaited(pause());
  }

  void cancelPending(String id) {
    _manualResume.remove(id);
    _queue.cancelUploads(id);
  }

  void forget(String id) {
    cancelPending(id);
    _fences.remove(id);
    _pendingCounts.remove(id);
    _queuedJobs.remove(id);
  }

  Future<void> pause() {
    final session = _owner;
    if (!_alive || session == null) return Future<void>.value();
    return _stopping ??= _finish(session).whenComplete(() => _stopping = null);
  }

  Future<void> _finish(ChatSession session) async {
    ++_epoch;
    _timer?.cancel();
    _timer = null;
    _phase = ClassroomPhase.stopping;
    _publish(session.id);
    _queue.cancelUploads(session.id);
    try {
      final tail = await _handoff.collect(
        session.id,
        stop: true,
        authorized: () => _owns(session.id),
      );
      if (tail.pending case final count?) _pendingCounts[session.id] = count;
      if (tail.issue && _alive) _setError(session.id, '部分录音仍待领取');
    } catch (_) {
      if (_alive) _setError(session.id, '录音暂未入队，可在课堂内补转');
    } finally {
      _captureKey = null;
      _captureToken = null;
      _owner = null;
      _phase = ClassroomPhase.paused;
      if (_alive) _didStop();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    final session = _owner;
    if (session != null) {
      // Leave offered chunks native-owned for the next authorized resume.
      // Normal pause uses the durable handoff and may acknowledge those chunks.
      unawaited(
        _audio
            .takeDurable(session.id, stop: true)
            .catchError(
              (Object _) =>
                  const DurableClassroomBatch([], ended: true, error: true),
            ),
      );
    }
    _queue.dispose();
    _audio.dispose(stopNative: false);
  }
}
