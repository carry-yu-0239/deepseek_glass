import 'dart:async';
import 'dart:io';

import '../models/classroom.dart';
import '../models/classroom_audio_job.dart';
import '../storage/classroom_audio_job_store.dart';
import 'classroom_audio.dart';

class ClassroomHandoffResult {
  const ClassroomHandoffResult({
    required this.ended,
    required this.issue,
    required this.pending,
    this.fence,
  });
  final bool ended, issue;
  final int? pending;
  final ClassroomCaptureFence? fence;
}

/// The collector never makes a network request. The recorder keeps ownership
/// until either the queued WAV or the exact missing range is durable in Dart.
class ClassroomCaptureHandoff {
  ClassroomCaptureHandoff({
    required ClassroomAudio audio,
    required ClassroomAudioJobStore jobs,
    required Future<ClassroomSnapshot> Function(String) readClassroom,
    required Future<void> Function(AudioJob) commit,
  }) : _audio = audio,
       _jobs = jobs,
       _readClassroom = readClassroom,
       _commit = commit;

  final ClassroomAudio _audio;
  final ClassroomAudioJobStore _jobs;
  final Future<ClassroomSnapshot> Function(String) _readClassroom;
  final Future<void> Function(AudioJob) _commit;
  final _tails = <String, Future<void>>{};

  Future<ClassroomHandoffResult> collect(
    String owner, {
    bool stop = false,
    bool flush = false,
    required bool Function() authorized,
  }) {
    final earlier = _tails[owner] ?? Future<void>.value();
    final operation = earlier.then(
      (_) => _collect(owner, stop: stop, flush: flush, authorized: authorized),
    );
    final tail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _tails[owner] = tail;
    Future<void> unawaitedCleanup() async {
      await tail;
      if (identical(_tails[owner], tail)) _tails.remove(owner);
    }

    unawaited(unawaitedCleanup());
    return operation;
  }

  Future<ClassroomHandoffResult> _collect(
    String owner, {
    required bool stop,
    required bool flush,
    required bool Function() authorized,
  }) async {
    final batch = await _audio.takeDurable(owner, stop: stop, flush: flush);
    var issue = batch.error;
    if (!authorized()) {
      return ClassroomHandoffResult(
        ended: batch.ended,
        issue: issue,
        pending: 0,
      );
    }
    if (batch.offers.isEmpty) {
      return ClassroomHandoffResult(
        ended: batch.ended,
        issue: issue,
        pending: null,
        fence: batch.fence,
      );
    }
    final pending = {
      for (final job in await _jobs.list(owner)) job.chunkId: job,
    };
    final receipts = batch.offers.isEmpty
        ? <String, ClassroomAudioReceipt>{}
        : {
            for (final receipt in (await _readClassroom(owner)).audioReceipts)
              receipt.chunkId: receipt,
          };
    final acknowledge = <String>{};
    for (final offer in batch.offers) {
      if (!authorized()) break;
      final job = offer.job;
      try {
        if (job.classroomId != owner)
          throw const FormatException('Unexpected capture owner');
        final committed = receipts[job.chunkId];
        final saved = pending[job.chunkId];
        if (committed != null) {
          if (committed.captureEpoch != job.captureEpoch ||
              committed.captureSeq != job.captureSeq ||
              committed.sampleStart != job.sampleStart ||
              committed.sampleEnd != job.sampleEnd ||
              !committed.startedAt.isAtSameMomentAs(job.startedAt) ||
              !committed.endedAt.isAtSameMomentAs(job.endedAt)) {
            throw const FormatException('Capture ID reused');
          }
        } else if (saved != null) {
          if (!saved.sameCapture(job))
            throw const FormatException('Capture ID reused');
        } else if (job.gapReason != null) {
          await _commit(job);
        } else {
          try {
            pending[job.chunkId] = await _jobs.retain(job, File(offer.path!));
          } on AudioQueueFull {
            await _commit(
              job.progress(attempts: 0, gapReason: AudioGapReason.overflow),
            );
          }
        }
        acknowledge.add(job.chunkId);
      } on Object {
        // Leave this offer native-owned. Other valid offers can still progress.
        issue = true;
      }
    }
    if (authorized() && acknowledge.isNotEmpty) {
      try {
        await _audio.acknowledge(owner, acknowledge);
      } on Object {
        issue = true; // Redelivery is safe; never replace it with a second job.
      }
    }
    return ClassroomHandoffResult(
      ended: batch.ended,
      issue: issue,
      pending: pending.length,
      fence: batch.fence,
    );
  }
}

ClassroomSnapshot classroomSnapshotAt(
  ClassroomSnapshot state,
  DateTime questionAt, {
  String? captureToken,
  ClassroomCaptureFence? fence,
}) {
  final excluded = <String>{};
  final accepted = <ClassroomAudioReceipt>[];
  for (final receipt in state.audioReceipts) {
    final beforeQuestion = !receipt.endedAt.isAfter(questionAt);
    final currentEpoch =
        captureToken != null && receipt.captureEpoch == captureToken;
    final sealedBeforeQuestion =
        !currentEpoch ||
        fence?.captureEpoch == captureToken &&
            receipt.sampleEnd <= fence!.sealedThrough;
    if (!beforeQuestion || !sealedBeforeQuestion) {
      excluded.addAll(receipt.segmentIds);
    } else {
      accepted.add(receipt);
    }
  }
  return ClassroomSnapshot(
    segments: List.unmodifiable(
      state.segments.where(
        (segment) =>
            !segment.endedAt.isAfter(questionAt) &&
            !excluded.contains(segment.id),
      ),
    ),
    documents: state.documents,
    audioReceipts: List.unmodifiable(accepted),
    nextSegment: state.nextSegment,
    nextDocument: state.nextDocument,
  );
}
