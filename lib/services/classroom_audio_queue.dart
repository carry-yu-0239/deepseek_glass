import 'dart:async';
import 'dart:io' show PathNotFoundException;
import 'dart:typed_data';

import '../models/classroom_audio_job.dart';
import '../storage/classroom_audio_job_store.dart';
import 'classroom_audio.dart';

typedef AudioRecognize =
    Future<ClassroomAsrResult> Function(
      Uint8List,
      String, {
      Future<void>? cancel,
    });

class AudioDrainResult {
  const AudioDrainResult({
    this.committed = 0,
    this.accountBlocked = false,
    this.storageIssue = false,
  });

  final int committed;
  final bool accountBlocked, storageIssue;
}

enum _AudioOutcome { committed, deferred, account, storage }

/// Processes sealed audio separately from the recorder. A result is persisted
/// before attempting the classroom commit, so retrying a disk failure never
/// repeats an already successful ASR request.
class ClassroomAudioQueue {
  ClassroomAudioQueue({
    required ClassroomAudioJobStore store,
    required AudioRecognize recognize,
    required Future<void> Function(AudioJob) commit,
    DateTime Function()? now,
    int parallelism = 2,
  }) : _store = store,
       _recognize = recognize,
       _commit = commit,
       _now = now ?? DateTime.now,
       _parallelism = parallelism.clamp(1, 3);

  final ClassroomAudioJobStore _store;
  final AudioRecognize _recognize;
  final Future<void> Function(AudioJob) _commit;
  final DateTime Function() _now;
  final int _parallelism;
  final _running = <String, Future<AudioDrainResult>>{};
  final _uploads = <String, Set<Completer<void>>>{};
  String? _blockedKey;
  bool _disposed = false;

  void allowAccountRetry() => _blockedKey = null;

  Future<AudioDrainResult> drain(
    String classroomId,
    String key, {
    required bool Function(AudioJob) authorized,
  }) {
    if (_disposed) return Future.value(const AudioDrainResult());
    return _running.putIfAbsent(classroomId, () async {
      try {
        return await _drain(classroomId, key, authorized);
      } finally {
        _running.remove(classroomId);
      }
    });
  }

  Future<AudioDrainResult> _drain(
    String owner,
    String key,
    bool Function(AudioJob) authorized,
  ) async {
    try {
      final now = _now();
      final jobs = await _store.list(owner);
      final eligible = jobs
          .where((job) {
            if (_disposed || !authorized(job)) return false;
            if (job.transcript != null ||
                job.gapReason != null ||
                !now.isBefore(job.expiresAt))
              return true;
            if (key.isEmpty || _blockedKey == key) return false;
            return job.retryAt == null || !now.isBefore(job.retryAt!);
          })
          .take(_parallelism);
      final results = await Future.wait([
        for (final job in eligible) _process(job, key, authorized),
      ]);
      return AudioDrainResult(
        committed: results.where((v) => v == _AudioOutcome.committed).length,
        accountBlocked:
            _blockedKey == key || results.contains(_AudioOutcome.account),
        storageIssue: results.contains(_AudioOutcome.storage),
      );
    } on Object {
      return const AudioDrainResult(storageIssue: true);
    }
  }

  Future<_AudioOutcome> _process(
    AudioJob job,
    String key,
    bool Function(AudioJob) authorized,
  ) async {
    bool allowed() => !_disposed && authorized(job);
    Future<_AudioOutcome> commit(AudioJob result) async {
      if (!allowed()) return _AudioOutcome.deferred;
      await _commit(result);
      await _store.release(result);
      return _AudioOutcome.committed;
    }

    Future<_AudioOutcome> gap(AudioJob item, AudioGapReason reason) async {
      if (!allowed()) return _AudioOutcome.deferred;
      final terminal = await _store.update(
        item.progress(
          attempts: item.attempts,
          providerRequestId: item.providerRequestId,
          gapReason: reason,
        ),
      );
      return commit(terminal);
    }

    try {
      if (!allowed()) return _AudioOutcome.deferred;
      if (job.transcript != null || job.gapReason != null)
        return await commit(job);
      if (!_now().isBefore(job.expiresAt))
        return await gap(job, AudioGapReason.expired);
      if (job.attempts >= 3 && job.retryAt != null)
        return await gap(job, AudioGapReason.network);
      if (key.isEmpty || _blockedKey == key) return _AudioOutcome.deferred;
      final Uint8List wav;
      try {
        wav = await _store.readAudio(job);
      } on PathNotFoundException {
        return await gap(job, AudioGapReason.missing);
      }
      if (!allowed() || _blockedKey == key) return _AudioOutcome.deferred;
      final attempt = await _store.update(
        job.progress(
          attempts: job.attempts + 1,
          // If the process dies while uploading, avoid an immediate duplicate.
          retryAt: _now().add(const Duration(seconds: 40)),
        ),
      );
      if (!allowed() || _blockedKey == key) return _AudioOutcome.deferred;
      final cancel = Completer<void>();
      (_uploads[job.classroomId] ??= {}).add(cancel);
      final ClassroomAsrResult recognized;
      try {
        recognized = await _recognize(wav, key, cancel: cancel.future);
      } on ClassroomAsrFailure catch (error) {
        if (!allowed()) return _AudioOutcome.deferred;
        switch (error.kind) {
          case ClassroomAsrFailureKind.account:
            _blockedKey = key;
            await _store.update(attempt.progress(attempts: attempt.attempts));
            return _AudioOutcome.account;
          case ClassroomAsrFailureKind.invalidAudio:
            return await gap(attempt, AudioGapReason.invalid);
          case ClassroomAsrFailureKind.cancelled:
            return _AudioOutcome.deferred;
          case ClassroomAsrFailureKind.retryable:
            if (attempt.attempts >= 3)
              return await gap(attempt, AudioGapReason.network);
            await _store.update(
              attempt.progress(
                attempts: attempt.attempts,
                retryAt: _now().add(
                  Duration(seconds: attempt.attempts == 1 ? 1 : 3),
                ),
              ),
            );
            return _AudioOutcome.deferred;
        }
      } finally {
        final siblings = _uploads[job.classroomId];
        siblings?.remove(cancel);
        if (siblings?.isEmpty == true) _uploads.remove(job.classroomId);
        if (!cancel.isCompleted) cancel.complete();
      }
      if (!allowed()) return _AudioOutcome.deferred;
      final saved = await _store.update(
        attempt.progress(
          attempts: attempt.attempts,
          transcript: recognized.text,
          providerRequestId: recognized.providerRequestId,
        ),
      );
      return await commit(saved);
    } on Object {
      return _AudioOutcome.storage;
    }
  }

  void cancelUploads(String classroomId) {
    for (final cancel in _uploads[classroomId] ?? const <Completer<void>>{}) {
      if (!cancel.isCompleted) cancel.complete();
    }
  }

  void dispose() {
    _disposed = true;
    for (final id in _uploads.keys.toList()) {
      cancelUploads(id);
    }
  }
}
