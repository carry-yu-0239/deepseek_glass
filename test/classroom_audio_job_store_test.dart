import 'dart:convert';
import 'dart:io';

import 'package:deepseek_glass/models/classroom_audio_job.dart';
import 'package:deepseek_glass/storage/classroom_audio_job_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, support, originals;
  final zero = DateTime.utc(2026, 12, 7, 9);
  // 16,000 mono PCM16 samples plus the standard 44-byte WAV header.
  final wav = List<int>.filled(32044, 0)
    ..setAll(0, utf8.encode('RIFF-SYNTHETIC-WAV-DATA:'));
  ClassroomAudioJobStore open({int maxBytes = 8 * 1024 * 1024}) =>
      ClassroomAudioJobStore(
        supportDirectory: () async => support,
        maxBytes: maxBytes,
      );
  AudioJob job(String room, int seq, {String? chunk}) => AudioJob(
    classroomId: room,
    captureEpoch: 'capture-1',
    captureSeq: seq,
    chunkId: chunk ?? 'chunk-$seq',
    sampleStart: seq * 16000,
    sampleEnd: (seq + 1) * 16000,
    startedAt: zero.add(Duration(seconds: seq)),
    endedAt: zero.add(Duration(seconds: seq + 1)),
    expiresAt: zero.add(const Duration(minutes: 15)),
    byteLength: wav.length,
  );
  Future<File> source(String name) async =>
      File('${originals.path}/$name.wav').writeAsBytes(wav);

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('glassseek-audio-job-');
    support = Directory('${root.path}/support');
    originals = await Directory('${root.path}/native').create();
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'sealed chunk survives restart, native ACK, retries, and returned text',
    () async {
      final first = job('class-a', 1);
      final second = job('class-a', 0);
      final private = job('class-b', 1);
      final firstNative = await source('first');
      final store = open();
      await store.retain(first, firstNative);
      await firstNative
          .delete(); // Native may release its copy only after retain.
      await store.retain(
        first,
        firstNative,
      ); // Redelivered metadata is idempotent.
      await store.retain(second, await source('second'));
      await store.retain(private, await source('private'));
      await store.update(
        first.progress(
          attempts: 1,
          retryAt: zero.add(const Duration(seconds: 3)),
        ),
      );
      final recovered = open();
      final queue = await recovered.list('class-a');
      expect(queue.map((j) => j.chunkId), ['chunk-0', 'chunk-1']);
      expect(queue.last.attempts, 1);
      expect(queue.last.retryAt, zero.add(const Duration(seconds: 3)));
      expect(await recovered.readAudio(queue.last), wav);
      expect((await recovered.list('class-b')).single.classroomId, 'class-b');

      await recovered.update(
        queue.last.progress(
          attempts: 2,
          transcript: 'private transcript',
          providerRequestId: 'fixture-r1',
        ),
      );
      final finalRestart = open();
      final result = (await finalRestart.list('class-a')).last;
      expect(result.transcript, 'private transcript');
      expect(result.providerRequestId, 'fixture-r1');
      for (final file in support.listSync(recursive: true).whereType<File>()) {
        final encoded = latin1.decode(await file.readAsBytes());
        expect(encoded, isNot(contains('RIFF-SYNTHETIC-WAV-DATA')));
        expect(encoded, isNot(contains('private transcript')));
      }
      await finalRestart.release(result); // After durable transcript commit.
      expect((await finalRestart.list('class-a')).map((j) => j.chunkId), [
        'chunk-0',
      ]);
      expect(await finalRestart.readAudio(private), wav);
    },
  );

  test(
    'capacity rejects new chunks without deleting audio or any existing job',
    () async {
      final store = open(maxBytes: wav.length * 2 - 1);
      final first = job('class-a', 1);
      await store.retain(first, await source('first'));
      final next = await source('next');
      await expectLater(
        store.retain(job('class-b', 2), next),
        throwsA(isA<AudioQueueFull>()),
      );
      expect(await next.exists(), isTrue);
      expect(await store.readAudio(first), wav);
      expect(await store.list('class-b'), isEmpty);
    },
  );
  test('recovery only sweeps unfinished encrypted records', () async {
    final store = open();
    final pending = job('class-a', 1);
    await store.retain(pending, await source('keep'));
    final cache = support.listSync().single as Directory;
    final fakeId = List.filled(43, 'a').join();
    final fakeSuffix = List.filled(36, 'a').join();
    final orphan = await File(
      '${cache.path}/$fakeId.wav.enc',
    ).writeAsBytes([1, 2, 3]);
    final tmp = await File(
      '${cache.path}/$fakeId.job.$fakeSuffix.tmp',
    ).writeAsBytes([3, 2, 1]);
    final unrelated = await File('${cache.path}/unrelated').writeAsBytes([0]);
    await store.sweepInterruptedWrites();
    expect(await orphan.exists(), isFalse);
    expect(await tmp.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
    expect(await store.readAudio(pending), wav);
  });
}
