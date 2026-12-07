import 'dart:io';
import 'dart:typed_data';

import 'package:deepseek_glass/models/classroom_audio_job.dart';
import 'package:deepseek_glass/services/classroom_audio.dart';
import 'package:deepseek_glass/services/classroom_audio_queue.dart';
import 'package:deepseek_glass/storage/classroom_audio_job_store.dart';
import 'package:deepseek_glass/storage/classroom_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late ClassroomAudioJobStore jobs;
  late ClassroomStore record;
  final now = DateTime.utc(2026, 12, 7, 9);
  late DateTime time;
  AudioJob job(int seq, {String classroom = 'room'}) => AudioJob(
    classroomId: classroom,
    captureEpoch: 'capture-1',
    captureSeq: seq,
    chunkId: 'chunk-$seq',
    sampleStart: seq * 16000,
    sampleEnd: (seq + 1) * 16000,
    startedAt: now.add(Duration(seconds: seq)),
    endedAt: now.add(Duration(seconds: seq + 1)),
    expiresAt: now.add(const Duration(minutes: 15)),
    byteLength: 32044,
  );

  Future<void> retain(AudioJob item) async {
    final bytes = Uint8List(item.byteLength)..[44] = item.captureSeq + 1;
    final file = await File(
      '${root.path}/${item.classroomId}-${item.chunkId}.wav',
    ).writeAsBytes(bytes);
    await jobs.retain(item, file);
    await file.delete();
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('glassseek-audio-worker-');
    jobs = ClassroomAudioJobStore(supportDirectory: () async => root);
    record = ClassroomStore(supportDirectory: () async => root);
    time = now;
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'one transient error does not block following chunks; delayed commit is not re-billed',
    () async {
      for (var i = 0; i < 3; i++) {
        await retain(job(i));
      }
      final calls = <int, int>{};
      var failCommit = true;
      final queue = ClassroomAudioQueue(
        store: jobs,
        now: () => time,
        recognize: (wav, key, {cancel}) async {
          final seq = wav[44] - 1;
          calls.update(seq, (n) => n + 1, ifAbsent: () => 1);
          if (seq == 0 && calls[seq] == 1) {
            throw const ClassroomAsrFailure(
              ClassroomAsrFailureKind.retryable,
              '503',
            );
          }
          return ClassroomAsrResult('原文 $seq');
        },
        commit: (item) async {
          if (item.captureSeq == 1 && failCommit)
            throw StateError('storage unavailable');
          await record.commitAudioJob(item);
        },
      );
      final a = await queue.drain('room', 'test', authorized: (_) => true);
      expect(a.storageIssue, isTrue);
      expect(
        (await jobs.list('room')).first.retryAt,
        now.add(const Duration(seconds: 1)),
      );
      expect((await jobs.list('room'))[1].transcript, '原文 1');
      failCommit = false;
      await queue.drain('room', 'test', authorized: (_) => true);
      expect((await record.read('room')).segments.map((s) => s.text), [
        '原文 1',
        '原文 2',
      ]);
      expect(calls[1], 1);
      expect(await jobs.readAudio(job(0)), hasLength(job(0).byteLength));
      time = now.add(const Duration(seconds: 2));
      await queue.drain('room', 'test', authorized: (_) => true);
      expect((await record.read('room')).segments.map((s) => s.text), [
        '原文 0',
        '原文 1',
        '原文 2',
      ]);
      expect(await jobs.list('room'), isEmpty);
    },
  );

  test(
    'completed chunk id is idempotent across reopens and document edits',
    () async {
      final first = job(0).progress(attempts: 1, transcript: '原始课堂转录');
      final accepted = await record.commitAudioJob(first);
      final bytes = Uint8List.fromList([65]);
      final added = await record.importDocument(
        'room',
        PlatformFile(name: 'source.txt', size: 1, bytes: bytes),
      );
      await record.removeDocument('room', added.documents.single.id);
      final reopened = ClassroomStore(supportDirectory: () async => root);
      final duplicate = await reopened.commitAudioJob(first);
      expect(duplicate.segments, hasLength(1));
      expect(duplicate.segments.single.id, accepted.segments.single.id);
    },
  );
  test(
    'account pause cannot upload again; expiry records a gap before deleting audio',
    () async {
      final pending = job(0);
      final outside = job(0, classroom: 'other-room');
      await retain(pending);
      await retain(outside);
      var calls = 0;
      var allowGapCommit = false;
      final queue = ClassroomAudioQueue(
        store: jobs,
        now: () => time,
        recognize: (wav, key, {cancel}) async {
          calls++;
          throw const ClassroomAsrFailure(
            ClassroomAsrFailureKind.account,
            '401',
          );
        },
        commit: (item) async {
          if (!allowGapCommit) throw StateError('disk unavailable');
          await record.commitAudioJob(item);
        },
      );
      await queue.drain('room', 'test', authorized: (_) => false);
      expect(calls, 0);
      expect(
        (await queue.drain(
          'room',
          'test',
          authorized: (_) => true,
        )).accountBlocked,
        isTrue,
      );
      expect(
        (await queue.drain(
          'room',
          'test',
          authorized: (_) => true,
        )).accountBlocked,
        isTrue,
      );
      expect(calls, 1);
      expect((await jobs.list('room')).single.attempts, 1);
      time = now.add(const Duration(minutes: 16));
      expect(
        (await queue.drain(
          'room',
          'test',
          authorized: (_) => true,
        )).storageIssue,
        isTrue,
      );
      expect(
        (await jobs.list('room')).single.gapReason,
        AudioGapReason.expired,
      );
      expect(await jobs.readAudio(pending), hasLength(32044));
      allowGapCommit = true;
      await queue.drain('room', 'test', authorized: (_) => true);
      final receipt = (await record.read('room')).audioReceipts.single;
      expect(receipt.gapReason, AudioGapReason.expired);
      expect(receipt.sampleStart, 0);
      expect(receipt.sampleEnd, 16000);
      expect(await jobs.list('room'), isEmpty);
      expect(await jobs.readAudio(outside), hasLength(32044));
      expect(calls, 1);
    },
  );
}
