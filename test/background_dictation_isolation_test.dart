import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/services/android_speech.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/composer_send_control.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'two detached dictations can finish into their own saved drafts',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 850);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const channel = MethodChannel('glassseek/android');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final folder = Directory.systemTemp.createTempSync(
        'glassseek-dictation-fixture-',
      );
      addTearDown(() => folder.deleteSync(recursive: true));
      final files = [
        for (final i in [1, 2])
          File('${folder.path}/$i.wav')..writeAsBytesSync(List.filled(96, i)),
      ];
      final captures = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startRecording') captures.add('start');
        if (call.method == 'finishRecording') {
          captures.add('finish');
          return files[captures.where((s) => s == 'finish').length - 1].path;
        }
        return null;
      });
      final pending = <Completer<http.StreamedResponse>>[];
      final paths = <String>[];
      final speech = DeepSeekSpeech(
        client: MockClient.streaming((request, body) async {
          paths.add(request.url.path);
          await body.drain<void>();
          final result = Completer<http.StreamedResponse>();
          pending.add(result);
          return result.future;
        }),
      );
      await tester.runAsync(() async {
        final seed = LocalStore();
        await seed.saveApiKey('fixture');
        await seed.saveSessions([
          ChatSession(id: 'a'),
          ChatSession(id: 'b'),
        ], 'a');
      });
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, speech: speech),
      );
      final control = find.byKey(const ValueKey('send-stop'));
      final input = find.byKey(const ValueKey('composer-input'));
      ComposerSendControl send() => tester.widget<ComposerSendControl>(control);
      String text() => tester.widget<prism.TextField>(input).controller!.text;
      Future<void> waitFor(bool Function() done) async {
        for (var i = 0; i < 50 && !done(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
      }

      await waitFor(() => control.evaluate().isNotEmpty && send().enabled);
      Future<void> record() async {
        send().onVoice();
        await waitFor(() => send().recording);
        expect(send().recording, isTrue);
        send().onVoice();
      }

      void respond(int i, String value) {
        pending[i].complete(
          http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({'text': value}))),
            200,
          ),
        );
      }

      await record();
      await waitFor(() => pending.length == 1);
      expect(captures, ['start', 'finish']);
      expect(pending, hasLength(1));
      expect(send().stopLabel, '取消识别');
      // Unused placeholder chats are hidden from History. New chat should reuse
      // the seeded vacant chat without touching the detached recognition in a.
      expect(find.byKey(const ValueKey(('history-row', 'b'))), findsNothing);
      await tester.tap(find.byKey(const ValueKey('new-chat')));
      await waitFor(() => send().stopLabel != '取消识别');
      expect(send().stopLabel, isNot('取消识别'));
      await record();
      await waitFor(() => pending.length == 2);
      expect(captures, ['start', 'finish', 'start', 'finish']);
      expect(paths, ['/v1/tools/asr', '/v1/tools/asr']);

      respond(0, '甲的识别结果');
      await waitFor(() => !files[0].existsSync());
      expect(text(), isEmpty);
      expect(send().stopLabel, '取消识别');
      respond(1, '乙的识别结果');
      await waitFor(() => text() == '乙的识别结果' && send().stopLabel != '取消识别');
      expect(text(), '乙的识别结果');

      final history = LocalStore();
      final current = (await tester.runAsync(() => history.readSessions()))!;
      expect(current.activeId, 'b');
      expect(history.draftSnapshots['a']?.text, '甲的识别结果');
      expect(history.draftSnapshots['b']?.text, '乙的识别结果');
      expect(files.every((file) => !file.existsSync()), isTrue);
    },
  );
}
