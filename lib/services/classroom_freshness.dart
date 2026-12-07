import 'dart:async';

import '../models/classroom.dart';
import '../models/classroom_audio_job.dart';
import '../models/classroom_coverage.dart';
import 'classroom_audio.dart';

ClassroomCoverage classroomCoverageAt({
  required ClassroomSnapshot frozen,
  required DateTime askedAt,
  required String? epoch,
  required ClassroomCaptureFence? fence,
  required Iterable<AudioJob> queue,
  required int? queuePending,
}) {
  final cutoff = fence?.captureEpoch == epoch && epoch != null ? fence : null;
  bool eligible(AudioJob job) =>
      !job.endedAt.isAfter(askedAt) &&
      (job.captureEpoch != epoch ||
          cutoff != null && job.sampleEnd <= cutoff.sealedThrough);
  final resolved = frozen.audioReceipts
      .map((receipt) => receipt.chunkId)
      .toSet();
  final waiting = queue.where(
    (job) => eligible(job) && !resolved.contains(job.chunkId),
  );
  final observed = waiting.toList(growable: false);
  final prior = frozen.audioReceipts.where(
    (receipt) => receipt.captureEpoch == epoch,
  );
  int? contiguous(Set<int> values) {
    var n = 0;
    while (values.contains(n)) {
      n++;
    }
    return n == 0 ? null : n - 1;
  }

  DateTime? latest;
  for (final segment in frozen.segments) {
    if (latest == null || segment.endedAt.isAfter(latest))
      latest = segment.endedAt;
  }
  final gaps = frozen.audioReceipts
      .where((receipt) => receipt.gapReason != null)
      .length;
  final incomplete =
      observed.isNotEmpty ||
      (epoch != null &&
          (cutoff == null ||
              cutoff.capturedThrough > cutoff.sealedThrough ||
              latest == null ||
              askedAt.difference(latest) >
                  const Duration(milliseconds: 250))) ||
      (epoch == null && (queuePending ?? 0) > 0);
  return ClassroomCoverage(
    askedAt: askedAt,
    latestSuccessfulAt: latest,
    capturedSample: cutoff?.capturedThrough,
    sealedSample: cutoff?.sealedThrough,
    acceptedThrough: epoch == null
        ? null
        : contiguous({
            ...prior.map((receipt) => receipt.captureSeq),
            ...observed
                .where((job) => job.captureEpoch == epoch)
                .map((job) => job.captureSeq),
          }),
    resolvedThrough: epoch == null
        ? null
        : contiguous(prior.map((receipt) => receipt.captureSeq).toSet()),
    pendingBeforeCutoff: observed.length,
    queuePending: queuePending,
    terminalGaps: gaps,
    latestMayBeIncomplete: incomplete,
  );
}

/// Waits for work already inside the fixed cutoff; the user may release it
/// sooner or extend the first wait, but cannot change the cutoff.
class ClassroomFreshnessWait {
  ClassroomFreshnessWait({
    this.standard = const Duration(milliseconds: 1800),
    this.hard = const Duration(seconds: 5),
  });

  final Duration standard, hard;
  final _release = Completer<void>();
  bool extended = false;
  bool done = false;

  void useExisting() {
    if (!_release.isCompleted) _release.complete();
  }

  Future<void> run(Future<void> ready) async {
    final doneSignal = Future.any<void>([
      ready,
      _release.future,
    ]).then((_) => true);
    final shortExpiry = Completer<bool>();
    final timer = Timer(standard, () => shortExpiry.complete(false));
    try {
      final finished = await Future.any<bool>([doneSignal, shortExpiry.future]);
      if (finished || !extended || hard <= standard) return;
      final expiry = Completer<bool>();
      final extendedTimer = Timer(
        hard - standard,
        () => expiry.complete(false),
      );
      try {
        await Future.any<bool>([doneSignal, expiry.future]);
      } finally {
        extendedTimer.cancel();
      }
    } finally {
      timer.cancel();
      done = true;
    }
  }
}
