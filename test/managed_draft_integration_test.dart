import 'dart:io';
import 'dart:convert';

import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/storage/draft_asset_store.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _waitFor(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (done()) return;
  }
}

void main() {
  testWidgets('composer restores same-name files after picker sources vanish', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final root = Directory.systemTemp.createTempSync('glassseek-restart-');
    addTearDown(() => root.deleteSync(recursive: true));
    DraftAssetStore assetStore() => DraftAssetStore(
      supportDirectory: () async => root,
      temporaryDirectory: () async => Directory('${root.path}/temp'),
    );
    final one = File('${root.path}/first.txt')
      ..writeAsStringSync('first-file-unique');
    final two = File('${root.path}/second.txt')
      ..writeAsStringSync('second-file-unique');
    await tester.runAsync(() async {
      final assets = assetStore();
      final files = await Future.wait([
        for (final file in [one, two])
          assets.importFile(
            'chat',
            PlatformFile(
              name: 'same.txt',
              size: file.lengthSync(),
              path: file.path,
            ),
          ),
      ]);
      final store = LocalStore()
        ..draftSnapshots = {'chat': DraftSnapshot(attachments: files)};
      await store.saveApiKey('fake-test-key');
      await store.saveSessions([ChatSession(id: 'chat')], 'chat');
      one.deleteSync();
      two.deleteSync();
    });
    final uploads = <String>[];
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        draftAssetStore: assetStore(),
        clientFactory: () => _Client(uploads),
      ),
    );
    await tester.runAsync(
      () async => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
    await tester.pumpAndSettle();
    expect(find.text('same.txt'), findsNWidgets(2));
    final first = find
        .byKey(const ValueKey(('attachment-open', 'same.txt')))
        .first;
    await tester.runAsync(() async {
      await tester.tap(first);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(find.text('first-file-unique'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭附件'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await _waitFor(tester, () => find.text('测试回复').evaluate().isNotEmpty);
    expect(uploads, ['first-file-unique', 'second-file-unique']);
    expect(find.text('测试回复'), findsOneWidget);
    final stored = LocalStore();
    await tester.runAsync(() => stored.readSessions());
    expect(stored.draftSnapshots, isEmpty);
  });
  testWidgets(
    'picker attachment commits without typing and can be removed after reopen',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final root = Directory.systemTemp.createTempSync('glassseek-picker-');
      addTearDown(() => root.deleteSync(recursive: true));
      final origin = File('${root.path}/picker.txt')
        ..writeAsStringSync('persisted from picker');
      final picker = _Picker(
        PlatformFile(
          name: 'picker.txt',
          size: origin.lengthSync(),
          path: origin.path,
        ),
      );
      FilePicker.platform = picker;
      DraftAssetStore assets() => DraftAssetStore(
        supportDirectory: () async => root,
        temporaryDirectory: () async => Directory('${root.path}/temp'),
      );
      Widget app(LocalStore store) => buildGlassSeekApp(
        liquidGlass: null,
        draftAssetStore: assets(),
        store: store,
      );
      final initial = LocalStore();
      await tester.pumpWidget(app(initial));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.byTooltip('添加附件'));
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      await _waitFor(tester, () => initial.draftSnapshots.isNotEmpty);
      expect(picker.calls, 1);
      expect(find.text('picker.txt'), findsOneWidget);
      final recovered = LocalStore();
      await tester.runAsync(() => recovered.readSessions());
      final draft = recovered.draftSnapshots.values.single;
      expect(draft.text, '');
      expect(draft.attachments.single.name, 'picker.txt');
      origin.deleteSync();

      await tester.pumpWidget(const SizedBox.shrink());
      final reopened = LocalStore();
      await tester.pumpWidget(app(reopened));
      await _waitFor(
        tester,
        () => find.text('picker.txt').evaluate().isNotEmpty,
      );
      expect(find.text('picker.txt'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.byTooltip('移除附件'));
        await Future<void>.delayed(const Duration(milliseconds: 120));
      });
      final assetRoot = Directory('${root.path}/glassseek-drafts-v1');
      await _waitFor(
        tester,
        () =>
            reopened.draftSnapshots.isEmpty &&
            assetRoot.listSync(recursive: true).whereType<File>().isEmpty,
      );
      expect(find.text('picker.txt'), findsNothing);
      final after = LocalStore();
      await tester.runAsync(() => after.readSessions());
      expect(after.draftSnapshots, isEmpty);
      final payloads = Directory(
        '${root.path}/glassseek-drafts-v1',
      ).listSync(recursive: true).whereType<File>();
      expect(payloads, isEmpty);
    },
  );
}

class _Picker extends FilePicker {
  _Picker(this.file);
  final PlatformFile file;
  int calls = 0;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    calls++;
    return FilePickerResult([file]);
  }
}

class _Client extends DeepSeekClient {
  _Client(this.uploads);
  final List<String> uploads;
  @override
  Future<Map<String, dynamic>> uploadFile({
    required String key,
    required String name,
    required Stream<List<int>> bytes,
    required int length,
    required bool image,
    Future<void>? abortTrigger,
  }) async {
    uploads.add(await utf8.decoder.bind(bytes).join());
    return {
      'type': 'document',
      'source': {'type': 'file', 'file_id': 'fixture-${uploads.length}'},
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
    yield '测试回复';
    onStop?.call('end_turn');
    onComplete?.call([
      {'type': 'text', 'text': '测试回复'},
    ]);
  }
}
