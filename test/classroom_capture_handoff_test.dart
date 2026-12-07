import 'dart:io';
import 'dart:typed_data';

import 'package:deepseek_glass/models/classroom_audio_job.dart';
import 'package:deepseek_glass/services/classroom_audio.dart';
import 'package:deepseek_glass/services/classroom_capture_handoff.dart';
import 'package:deepseek_glass/storage/classroom_audio_job_store.dart';
import 'package:deepseek_glass/storage/classroom_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late ClassroomAudioJobStore jobs;
  late ClassroomStore record;
  final zero = DateTime.utc(2026, 12, 7, 5);
  AudioJob job(int seq) => AudioJob(
    classroomId: 'room',
    captureEpoch: 'epoch',
    captureSeq: seq,
    chunkId: 'chunk-$seq',
    sampleStart: seq * 16000,
    sampleEnd: (seq + 1) * 16000,
    startedAt: zero.add(Duration(seconds: seq)),
    endedAt: zero.add(Duration(seconds: seq + 1)),
    expiresAt: zero.add(const Duration(minutes: 15)),
    byteLength: 32044,
  );
  Future<File> nativeWav(AudioJob item) => File(
    '${root.path}/${item.chunkId}.wav',
  ).writeAsBytes(Uint8List(item.byteLength));

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('glassseek-handoff-');
    jobs = ClassroomAudioJobStore(
      supportDirectory: () async => root,
      maxBytes: 33000,
    );
    record = ClassroomStore(supportDirectory: () async => root);
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'native receives ACK only after bytes or exact overflow gap are durable',
    () async {
      final first = job(0), second = job(1);
      final wav = await nativeWav(first);
      final other = await nativeWav(second);
      final audio = _Bridge([
        DurableClassroomOffer(first, wav.path),
        DurableClassroomOffer(second, other.path),
      ]);
      var ackAttempts = 0;
      audio.onAck = (ids) async {
        expect(ids, [first.chunkId, second.chunkId]);
        expect(await jobs.readAudio(first), hasLength(first.byteLength));
        final gap = (await record.read('room')).audioReceipts.single;
        expect(gap.chunkId, second.chunkId);
        expect(gap.gapReason, AudioGapReason.overflow);
        expect(gap.sampleStart, second.sampleStart);
        expect(gap.sampleEnd, second.sampleEnd);
        ackAttempts++;
        if (ackAttempts == 1) throw StateError('simulated ACK failure');
        await wav.delete();
        await other.delete();
      };
      final handoff = ClassroomCaptureHandoff(
        audio: audio,
        jobs: jobs,
        readClassroom: record.read,
        commit: (job) async => record.commitAudioJob(job),
      );
      final firstResult = await handoff.collect('room', authorized: () => true);
      expect(firstResult.issue, isTrue);
      expect(await wav.exists(), isTrue);
      final restarted = ClassroomCaptureHandoff(
        audio: audio,
        jobs: jobs,
        readClassroom: record.read,
        commit: (job) async => record.commitAudioJob(job),
      );
      final retry = await restarted.collect('room', authorized: () => true);
      expect(retry.issue, isFalse);
      expect(retry.pending, 1);
      expect((await record.read('room')).audioReceipts, hasLength(1));
      expect(await wav.exists(), isFalse);
      expect(await jobs.readAudio(first), hasLength(32044));
    },
  );

  test(
    'cutoff excludes a crossing chunk and an unconfirmed earlier sample',
    () async {
      await record.commitAudioJob(
        job(0).progress(attempts: 1, transcript: '已封存'),
      );
      await record.commitAudioJob(
        job(1).progress(attempts: 1, transcript: '尚未封存'),
      );
      await record.commitAudioJob(
        job(2).progress(attempts: 1, transcript: '越过提问'),
      );
      final all = await record.read('room');
      final view = classroomSnapshotAt(
        all,
        zero.add(const Duration(milliseconds: 2500)),
        captureToken: 'epoch',
        fence: const ClassroomCaptureFence('epoch', 16000, 28800),
      );
      expect(view.segments.map((s) => s.text), ['已封存']);
      expect(view.audioReceipts.map((r) => r.chunkId), ['chunk-0']);
      final uncertain = classroomSnapshotAt(
        all,
        zero.add(const Duration(seconds: 3)),
        captureToken: 'epoch',
      );
      expect(uncertain.segments, isEmpty);
    },
  );
}

class _Bridge extends ClassroomAudio {
  _Bridge(this.offers);
  final List<DurableClassroomOffer> offers;
  late Future<void> Function(List<String>) onAck;

  @override
  Future<DurableClassroomBatch> takeDurable(
    String classroomId, {
    bool stop = false,
    bool flush = false,
    int authRevision = 0,
  }) async => DurableClassroomBatch(offers, ended: stop, error: false);

  @override
  Future<void> acknowledge(String classroomId, Iterable<String> chunks) =>
      onAck(chunks.toList());
}
