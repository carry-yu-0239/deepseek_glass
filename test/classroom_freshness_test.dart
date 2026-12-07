import 'dart:async';

import 'package:deepseek_glass/models/classroom.dart';
import 'package:deepseek_glass/models/classroom_audio_job.dart';
import 'package:deepseek_glass/models/classroom_coverage.dart';
import 'package:deepseek_glass/services/classroom_audio.dart';
import 'package:deepseek_glass/services/classroom_capture_handoff.dart';
import 'package:deepseek_glass/services/classroom_freshness.dart';
import 'package:flutter_test/flutter_test.dart';

final beginning = DateTime.utc(2026, 12, 7, 1);
DateTime second(int n) => beginning.add(Duration(seconds: n));

ClassroomAudioReceipt receipt(int i) => ClassroomAudioReceipt(
  chunkId: 'wav-$i',
  captureEpoch: 'test',
  captureSeq: i,
  sampleStart: i * 1000,
  sampleEnd: (i + 1) * 1000,
  startedAt: second(i),
  endedAt: second(i + 1),
  segmentIds: ['C${i + 1}'],
  rawText: '片段 $i',
);

AudioJob job(int i) => AudioJob(
  classroomId: 'room',
  captureEpoch: 'test',
  captureSeq: i,
  chunkId: 'wav-$i',
  sampleStart: i * 1000,
  sampleEnd: (i + 1) * 1000,
  startedAt: second(i),
  endedAt: second(i + 1),
  byteLength: 2044,
  expiresAt: second(3600),
);

void main() {
  test('later completion does not hide a gap or cross the click fence', () {
    final raw = ClassroomSnapshot(
      segments: [
        for (final i in [0, 2, 3])
          ClassroomSegment(
            id: 'C${i + 1}',
            text: '片段 $i',
            startedAt: second(i),
            endedAt: second(i + 1),
          ),
      ],
      audioReceipts: [receipt(0), receipt(2), receipt(3)],
    );
    const fence = ClassroomCaptureFence('test', 3000, 3500);
    final askedAt = second(3);
    final frozen = classroomSnapshotAt(
      raw,
      askedAt,
      captureToken: 'test',
      fence: fence,
    );
    final coverage = classroomCoverageAt(
      frozen: frozen,
      askedAt: askedAt,
      epoch: 'test',
      fence: fence,
      queue: [job(1), job(3)],
      queuePending: 2,
    );
    expect(frozen.segments.map((segment) => segment.id), ['C1', 'C3']);
    expect(coverage.latestSuccessfulAt, second(3));
    expect(coverage.pendingBeforeCutoff, 1);
    expect(coverage.queuePending, 2);
    expect(coverage.acceptedThrough, 2);
    expect(coverage.resolvedThrough, 0);
    expect(coverage.latestMayBeIncomplete, isTrue);
    final reopened = ClassroomCoverage.fromJson(coverage.toJson());
    expect(reopened.evidenceNote, contains('不要把旧片段当作老师刚说的话'));
    expect(reopened.toJson(), coverage.toJson());
  });

  testWidgets('use-existing releases before the extended hard limit', (
    tester,
  ) async {
    final hold = Completer<void>();
    final wait = ClassroomFreshnessWait();
    final result = wait.run(hold.future);
    await tester.pump(const Duration(milliseconds: 300));
    expect(wait.done, isFalse);
    wait.extended = true;
    await tester.pump(const Duration(seconds: 2));
    expect(wait.done, isFalse);
    wait.useExisting();
    await tester.pump();
    await result;
    expect(wait.done, isTrue);
    expect(hold.isCompleted, isFalse);
  });

  testWidgets(
    'an extended wait returns after five seconds even if ASR is pending',
    (tester) async {
      final neverReady = Completer<void>();
      final wait = ClassroomFreshnessWait()..extended = true;
      final result = wait.run(neverReady.future);
      await tester.pump(const Duration(milliseconds: 1800));
      await tester.pump(const Duration(milliseconds: 3199));
      expect(wait.done, isFalse);
      await tester.pump(const Duration(milliseconds: 1));
      await result;
      expect(wait.done, isTrue);
    },
  );
}
