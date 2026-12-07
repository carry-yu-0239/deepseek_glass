import 'dart:convert';
import 'dart:io';

import 'package:deepseek_glass/services/classroom_audio.dart';
import 'package:deepseek_glass/models/classroom_audio_job.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('glassseek/android');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'room audio supports recording, non-stopping flush, and ordered terminal chunks',
    () async {
      final methods = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        methods.add(call.method);
        if (call.method == 'classroomStart') return null;
        return {
          'chunks': [
            {
              'path': '/cache/room-part.wav',
              'startedAt': 2000,
              'endedAt': 2700,
            },
            {'path': '/cache/bad.wav', 'startedAt': 'invalid', 'endedAt': 3000},
          ],
          'ended': call.method == 'classroomStop',
        };
      });
      final audio = ClassroomAudio();
      await audio.start();
      final live = await audio.take(flush: true);
      expect(live.ended, isFalse);
      expect(live.chunks.single.endedAt.millisecondsSinceEpoch, 2700);
      final tail = await audio.take(stop: true);
      expect(tail.ended, isTrue);
      expect(methods, ['classroomStart', 'classroomFlush', 'classroomStop']);
    },
  );

  test(
    'ASR sends a bounded WAV and deletes cache on success and failure',
    () async {
      final dir = await Directory.systemTemp.createTemp('glassseek-room');
      addTearDown(() => dir.delete(recursive: true));
      var resultCode = 200;
      final audio = ClassroomAudio(
        client: MockClient((request) async {
          expect(
            request.url,
            Uri.parse('https://api.deepseek.com/v1/tools/asr'),
          );
          expect(request.headers['authorization'], 'Bearer fixture-key');
          expect(
            request.headers['content-type'],
            startsWith('multipart/form-data;'),
          );
          expect(
            request.body,
            contains('name="file"; filename="classroom.wav"'),
          );
          return http.Response.bytes(
            utf8.encode('{"text":"总线采用握手信号"}'),
            resultCode,
          );
        }),
      );
      final now = DateTime.now();
      for (final code in [200, 429]) {
        resultCode = code;
        final file = File('${dir.path}/$code.wav');
        await file.writeAsBytes(List.filled(100, 0));
        final operation = audio.transcribe(
          ClassroomAudioChunk(file.path, now, now),
          'fixture-key',
        );
        if (code == 200) {
          expect(await operation, '总线采用握手信号');
        } else {
          await expectLater(operation, throwsStateError);
        }
        expect(await file.exists(), isFalse);
      }
    },
  );
  test(
    'durable audio transport classifies retries, account errors and terminal input',
    () async {
      var code = 503;
      final audio = ClassroomAudio(
        client: MockClient(
          (request) async => http.Response.bytes(
            utf8.encode('{"text":"保留原文"}'),
            code,
            headers: {'x-request-id': 'fixture-request'},
          ),
        ),
      );
      final wav = Uint8List(100)..[80] = 89;
      for (final expected in {
        503: ClassroomAsrFailureKind.retryable,
        429: ClassroomAsrFailureKind.retryable,
        401: ClassroomAsrFailureKind.account,
        413: ClassroomAsrFailureKind.invalidAudio,
      }.entries) {
        code = expected.key;
        await expectLater(
          audio.recognize(wav, 'fixture'),
          throwsA(
            isA<ClassroomAsrFailure>()
                .having((error) => error.kind, 'kind', expected.value)
                .having((error) => error.httpStatus, 'status', code),
          ),
        );
        expect(wav[80], 89);
      }
      code = 200;
      final result = await audio.recognize(wav, 'fixture');
      expect(result.text, '保留原文');
      expect(result.providerRequestId, 'fixture-request');
    },
  );
  test(
    'durable handoff peeks without ACK and does not confuse audio with gaps',
    () async {
      final events = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        events.add(call);
        if (call.method == 'classroomTake' || call.method == 'classroomFence') {
          return {
            'captureEpoch': 'epoch-one',
            'sealedThrough': 32000,
            'capturedThrough': 33500,
            'chunks': [
              {
                'chunkId': 'one',
                'captureEpoch': 'epoch-one',
                'captureSeq': 0,
                'sampleStart': 0,
                'sampleEnd': 16000,
                'startedAt': 1000,
                'endedAt': 2000,
                'bytes': 32044,
                'expiresAt': 920000,
                'path': '/private/one.wav',
              },
              {
                'chunkId': 'two',
                'captureEpoch': 'epoch-one',
                'captureSeq': 1,
                'sampleStart': 16000,
                'sampleEnd': 32000,
                'startedAt': 2000,
                'endedAt': 3000,
                'bytes': 32044,
                'expiresAt': 920000,
                'gap': 'overflow',
              },
              {'chunkId': 'bad', 'path': '/private/bad.wav'},
            ],
          };
        }
        return null;
      });
      final audio = ClassroomAudio();
      await audio.start(classroomId: 'room-one', captureEpoch: 'epoch-one');
      final first = await audio.takeDurable('room-one');
      final again = await audio.takeDurable('room-one');
      expect(first.offers.map((o) => o.job.chunkId), ['one', 'two']);
      expect(again.offers.map((o) => o.job.chunkId), ['one', 'two']);
      expect(first.error, isTrue);
      expect(first.offers.last.job.gapReason, AudioGapReason.overflow);
      expect(first.offers.last.path, isNull);
      expect(first.fence?.sealedThrough, 32000);
      expect((await audio.captureFence('room-one'))?.capturedThrough, 33500);
      expect(events.map((call) => call.method), [
        'classroomStart',
        'classroomTake',
        'classroomTake',
        'classroomFence',
      ]);
      await audio.acknowledge('room-one', ['one', 'one']);
      expect(events.last.arguments, {
        'classroomId': 'room-one',
        'chunkIds': ['one'],
      });
    },
  );
}
