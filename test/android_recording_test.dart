import 'dart:async';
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
  const codec = StandardMethodCodec();

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test(
    'dispatches measured recording frames and ignores malformed data',
    () async {
      final speech = DeepSeekSpeech();
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      final received = <AndroidRecordingFrame>[];
      final subscription = speech.recordingFrames.listen(received.add);
      addTearDown(subscription.cancel);
      addTearDown(speech.dispose);
      Future<void> deliver(Object? data) => messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(MethodCall('recordingFrame', data)),
        null,
      );

      await deliver({'elapsedMs': 250, 'level': 0.25, 'ended': false});
      await deliver({'elapsedMs': -1, 'level': 3.4});
      await deliver({'elapsedMs': 250, 'level': double.nan});
      await deliver({'elapsedMs': 1250, 'level': 0, 'ended': true});
      await Future<void>.delayed(Duration.zero);

      expect(received, hasLength(2));
      expect(received.first.elapsed, const Duration(milliseconds: 250));
      expect(received.first.level, 0.25);
      expect(received.first.ended, false);
      expect(received.last.elapsed, const Duration(milliseconds: 1250));
      expect(received.last.level, 0);
      expect(received.last.ended, true);
    },
  );

  test(
    'cancelling while WAV finalization is pending never uploads it',
    () async {
      final dir = await Directory.systemTemp.createTemp('glassseek-asr-cancel');
      addTearDown(() => dir.delete(recursive: true));
      final wav = await File(
        '${dir.path}/capture.wav',
      ).writeAsBytes(List.filled(64, 1));
      final finishing = Completer<Object?>();
      final nativeFinishing = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'finishRecording') {
          nativeFinishing.complete();
          return finishing.future;
        }
        return null;
      });
      var requests = 0;
      final speech = DeepSeekSpeech(
        client: MockClient((_) async {
          requests++;
          return http.Response('{"text":"unexpected"}', 200);
        }),
      );
      addTearDown(speech.dispose);
      await speech.startRecording();
      final transcript = speech.stopRecordingAndTranscribe('key');
      await nativeFinishing.future;
      await speech.cancelRecording();
      finishing.complete(wav.path);
      expect(await transcript, isEmpty);
      expect(requests, 0);
      expect(await wav.exists(), false);
    },
  );

  test(
    'cancelling an active transcription discards even a successful response',
    () async {
      final dir = await Directory.systemTemp.createTemp('glassseek-asr-abort');
      addTearDown(() => dir.delete(recursive: true));
      final wav = await File(
        '${dir.path}/capture.wav',
      ).writeAsBytes(List.filled(64, 1));
      messenger.setMockMethodCallHandler(channel, (call) async {
        return call.method == 'finishRecording' ? wav.path : null;
      });
      final started = Completer<void>();
      final finish = Completer<http.StreamedResponse>();
      final speech = DeepSeekSpeech(
        client: MockClient.streaming((request, body) async {
          await body.drain<void>();
          started.complete();
          return finish.future;
        }),
      );
      addTearDown(speech.dispose);
      await speech.startRecording();
      final transcript = speech.stopRecordingAndTranscribe('key');
      await started.future;
      await speech.cancelRecording();
      finish.complete(
        http.StreamedResponse(
          Stream.value(utf8.encode('{"text":"不应出现"}')),
          200,
        ),
      );
      expect(await transcript, isEmpty);
      expect(await wav.exists(), false);
    },
  );
}
