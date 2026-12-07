import 'dart:convert';
import 'dart:io';

import 'package:deepseek_glass/services/android_bridge.dart';
import 'package:deepseek_glass/services/android_speech.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('glassseek/android');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'clipboard paste checks media type and retires rejected cache files',
    () async {
      final calls = <MethodCall>[];
      var valid = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method != 'pasteClipboardImage') return null;
        return {
          'name': valid ? '截图.png' : '正文.pdf',
          'path': '/clipboard-cache/content',
          'size': 21,
        };
      });
      expect(calls, isEmpty);
      final image = await AndroidBridge.pasteClipboardImage();
      expect(image?.name, '截图.png');
      expect(calls.map((call) => call.method), ['pasteClipboardImage']);
      valid = false;
      expect(await AndroidBridge.pasteClipboardImage(), isNull);
      expect(calls.last.method, 'releaseClipboardImage');
      expect(calls.last.arguments, {'path': '/clipboard-cache/content'});
    },
  );

  test('cold intent drains and validates draft files', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'takeOpenSession') return 'chat-4';
      expect(call.method, 'takeIncoming');
      return [
        {
          'text': ' 要点 ',
          'fromSelection': true,
          'rejectedFiles': 1,
          'files': [
            {'name': 'notes.pdf', 'path': '/tmp/import.pdf', 'size': 42},
            {'name': 'bad.pdf', 'path': '/tmp/missing', 'size': 0},
          ],
        },
      ];
    });
    final item = (await AndroidBridge.takeIncoming()).single;
    expect(item.text, '要点');
    expect(item.fromSelection, true);
    expect(item.rejectedFiles, 1);
    expect(item.files.single.name, 'notes.pdf');
    expect(await AndroidBridge.takeOpenSession(), 'chat-4');
  });

  test(
    'generation reports characters and preserves notification lifecycle',
    () async {
      final seen = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        seen.add(call);
        return null;
      });
      await AndroidBridge.generationStarted('chat-1');
      await AndroidBridge.generationProgress(
        'chat-1',
        characters: 20,
        stage: 'thinking',
      );
      await AndroidBridge.generationProgress('chat-1', characters: 21);
      await AndroidBridge.generationFinished('chat-1', succeeded: false);
      expect(seen.map((call) => call.method), [
        'generationStarted',
        'generationProgress',
        'generationFinished',
      ]);
      expect(seen[1].arguments, {
        'id': 'chat-1',
        'characters': 20,
        'stage': 'thinking',
      });
      expect(seen[2].arguments, {
        'id': 'chat-1',
        'succeeded': false,
        'cancelled': false,
      });
    },
  );

  test(
    'official TTS PCM preserves sample boundaries before native output',
    () async {
      final events = <String>[];
      final bytes = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        events.add(call.method);
        if (call.method == 'writeAudioOutput') {
          final block = (call.arguments as Map)['bytes'] as Uint8List;
          expect(block.length.isEven, true);
          bytes.addAll(block);
        }
        return null;
      });
      final client = MockClient.streaming((request, stream) async {
        expect(request.url.toString(), 'https://api.deepseek.com/v1/tools/tts');
        expect(request.headers['Authorization'], 'Bearer key');
        expect(await stream.bytesToString(), contains('"format":"pcm"'));
        return http.StreamedResponse(
          Stream.fromIterable([
            [0, 1, 2],
            [3],
            [4, 5, 6, 7],
          ]),
          200,
        );
      });
      final speech = DeepSeekSpeech(client: client);
      await speech.speak('key', '朗读测试。');
      expect(bytes, [0, 1, 2, 3, 4, 5, 6, 7]);
      expect(events.first, 'openAudioOutput');
      expect(events, contains('finishAudioOutput'));
      expect(events.last, 'stopAudioOutput');
      await speech.dispose();
    },
  );

  test(
    'official ASR uploads only the recorded WAV and removes the cache file',
    () async {
      final dir = await Directory.systemTemp.createTemp('glassseek-asr-test');
      addTearDown(() => dir.delete(recursive: true));
      final recording = await File(
        '${dir.path}/recording.wav',
      ).writeAsBytes(List.generate(64, (i) => i));
      final events = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        events.add(call.method);
        if (call.method == 'finishRecording') return recording.path;
        return null;
      });
      final speech = DeepSeekSpeech(
        client: MockClient.streaming((request, body) async {
          expect(
            request.url.toString(),
            'https://api.deepseek.com/v1/tools/asr',
          );
          expect(request.headers['Authorization'], 'Bearer key');
          expect(
            request.headers['Content-Type'],
            startsWith('multipart/form-data; boundary='),
          );
          final serialized = await body.bytesToString();
          expect(serialized, contains('filename="recording.wav"'));
          expect(serialized, contains('content-type: audio/wav'));
          return http.StreamedResponse(
            Stream.value(utf8.encode('{"text":"识别成功"}')),
            200,
          );
        }),
      );
      // The mocked UTF-8 response below exercises the same decoder as production.
      await speech.startRecording();
      expect(await speech.stopRecordingAndTranscribe('key'), '识别成功');
      expect(await recording.exists(), false);
      expect(events, ['startRecording', 'finishRecording']);
      await speech.dispose();
    },
  );

  test('speech chunks preserve emoji and stop at nearby sentences', () {
    final first = '${List.filled(1200, '汉').join()}。';
    final second = List.filled(1700, '🫧').join();
    final chunks = DeepSeekSpeech.speechChunks('$first$second');
    expect(chunks, [first, second]);
    expect(chunks.join(), '$first$second');
  });
}
