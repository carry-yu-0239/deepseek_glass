import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/storage/draft_asset_store.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/composer_send_control.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

Future<void> advance(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 45 && !done(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 16)),
    );
    await tester.pump(const Duration(milliseconds: 45));
  }
}

void main() {
  for (final cancel in [false, true]) {
    testWidgets(
      'a held upload and its ${cancel ? 'cancellation' : 'completion'} do not lock another chat',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1100, 850);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final root = Directory.systemTemp.createTempSync(
          'glassseek-background-upload-',
        );
        addTearDown(() => root.deleteSync(recursive: true));
        DraftAssetStore assets() => DraftAssetStore(
          supportDirectory: () async => root,
          temporaryDirectory: () async => Directory('${root.path}/temp'),
        );
        await tester.runAsync(() async {
          final file = File('${root.path}/fixture.txt')
            ..writeAsStringSync('只属于甲会话的附件');
          final attachment = await assets().importFile(
            'a',
            PlatformFile(
              name: 'fixture.txt',
              size: file.lengthSync(),
              path: file.path,
            ),
          );
          final seed = LocalStore()
            ..draftSnapshots = {
              'a': DraftSnapshot(text: '甲的问题', attachments: [attachment]),
              'b': DraftSnapshot(text: '乙的旧草稿'),
            };
          await seed.saveApiKey('fake');
          await seed.saveSessions([
            ChatSession(id: 'a'),
            ChatSession(id: 'b'),
          ], 'a');
          file.deleteSync();
        });
        final hold = _Wire();
        await tester.pumpWidget(
          buildGlassSeekApp(
            liquidGlass: null,
            draftAssetStore: assets(),
            clientFactory: () => _Client(hold),
          ),
        );
        final composer = find.byKey(const ValueKey('composer-input'));
        await advance(
          tester,
          () => find.text('fixture.txt').evaluate().isNotEmpty,
        );
        await tester.tap(find.byKey(const ValueKey('send-stop')));
        await advance(tester, () => hold.upload.isNotEmpty);
        expect(hold.upload, ['只属于甲会话的附件']);

        await tester.tap(find.byKey(const ValueKey(('history-row', 'b'))));
        await advance(
          tester,
          () =>
              tester.widget<prism.TextField>(composer).controller!.text ==
              '乙的旧草稿',
        );
        expect(
          tester.widget<prism.TextField>(composer).controller!.text,
          '乙的旧草稿',
        );
        await tester.pumpAndSettle();
        expect(tester.widget<prism.TextField>(composer).enabled, isTrue);
        Future<void> editOtherDraft(String value) async {
          await tester.showKeyboard(composer);
          await tester.pump();
          await tester.enterText(composer, value);
          await tester.pump();
          expect(
            tester.widget<prism.TextField>(composer).controller!.text,
            value,
          );
        }

        await editOtherDraft('乙的问题');
        await tester.tap(find.byKey(const ValueKey('send-stop')));
        await advance(
          tester,
          () => find.text('只有乙收到回复', findRichText: true).evaluate().isNotEmpty,
        );
        expect(hold.questions, ['乙的问题']);
        await editOtherDraft('乙的新草稿');

        if (cancel) {
          await tester.tap(find.byKey(const ValueKey(('history-row', 'a'))));
          await advance(
            tester,
            () =>
                tester
                    .widget<ComposerSendControl>(
                      find.byKey(const ValueKey('send-stop')),
                    )
                    .onStop !=
                null,
          );
          tester
              .widget<ComposerSendControl>(
                find.byKey(const ValueKey('send-stop')),
              )
              .onStop!();
          await advance(tester, () => hold.cancelled);
          expect(hold.cancelled, isTrue);
          await tester.tap(find.byKey(const ValueKey(('history-row', 'b'))));
          await tester.pumpAndSettle();
        } else {
          hold.finishUpload.complete();
          await advance(tester, () => hold.questions.length == 2);
        }
        expect(hold.questions, cancel ? ['乙的问题'] : ['乙的问题', '甲的问题']);
        expect(
          tester.widget<prism.TextField>(composer).controller!.text,
          '乙的新草稿',
        );
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 12)),
          );
          await tester.pump(const Duration(milliseconds: 40));
        }
        final durable = LocalStore();
        final state = (await tester.runAsync(() => durable.readSessions()))!;
        final a = state.sessions.singleWhere((s) => s.id == 'a');
        final b = state.sessions.singleWhere((s) => s.id == 'b');
        expect(
          a.messages.map((m) => m.content),
          cancel ? [] : ['甲的问题', '只有甲收到回复'],
        );
        expect(b.messages.map((m) => m.content), ['乙的问题', '只有乙收到回复']);
        expect(durable.draftSnapshots['a']?.text, cancel ? '甲的问题' : null);
        expect(durable.draftSnapshots['b']?.text, '乙的新草稿');
        expect(state.activeId, 'b');
      },
    );
  }
}

class _Wire {
  final upload = <String>[];
  final questions = <String>[];
  final finishUpload = Completer<void>();
  bool cancelled = false;
}

class _Client extends DeepSeekClient {
  _Client(this.wire);
  final _Wire wire;
  @override
  Future<Map<String, dynamic>> uploadFile({
    required String key,
    required String name,
    required Stream<List<int>> bytes,
    required int length,
    required bool image,
    Future<void>? abortTrigger,
  }) async {
    wire.upload.add(await utf8.decoder.bind(bytes).join());
    await Future.any<void>([
      wire.finishUpload.future,
      if (abortTrigger != null)
        abortTrigger.then((_) {
          wire.cancelled = true;
        }),
    ]);
    return {
      'type': 'document',
      'source': {'type': 'file', 'file_id': 'file-only-a'},
    };
  }

  @override
  Stream<String> streamReply({
    required String apiKey,
    required List<ChatMessage> history,
    required bool thinking,
    required bool webSearch,
    GenerationSettings settings = const GenerationSettings(),
    ChatMessage? prefix,
    Future<void>? abortTrigger,
    void Function(List<Map<String, dynamic>> blocks)? onComplete,
    void Function(List<Map<String, dynamic>> blocks)? onProgress,
    void Function(String? reason)? onStop,
  }) async* {
    wire.questions.add(history.last.content);
    yield history.last.content == '乙的问题' ? '只有乙收到回复' : '只有甲收到回复';
    onStop?.call('end_turn');
  }
}
