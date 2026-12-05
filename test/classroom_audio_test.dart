import 'dart:convert';
import 'dart:io';

import 'package:deepseek_glass/services/classroom_audio.dart';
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
}
