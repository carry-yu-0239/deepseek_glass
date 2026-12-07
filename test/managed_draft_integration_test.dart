import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/sent_attachment.dart';
import 'package:deepseek_glass/screens/history_sheet.dart';
import 'package:deepseek_glass/ui/glass_controls.dart';
import 'package:deepseek_glass/storage/draft_asset_store.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform, Uint8List;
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
  testWidgets(
    'a picture offers a one-turn model switch without changing preferences',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final root = Directory.systemTemp.createTempSync(
        'glassseek-image-model-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      DraftAssetStore assets() => DraftAssetStore(
        supportDirectory: () async => root,
        temporaryDirectory: () async => Directory('${root.path}/temp'),
      );
      await tester.runAsync(() async {
        final file = File('${root.path}/sample.png')
          ..writeAsBytesSync(
            base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jG90AAAAASUVORK5CYII=',
            ),
          );
        final attachment = await assets().importFile(
          'image-chat',
          PlatformFile(
            name: 'sample.png',
            size: file.lengthSync(),
            path: file.path,
          ),
        );
        final store = LocalStore()
          ..draftSnapshots = {
            'image-chat': DraftSnapshot(attachments: [attachment]),
          };
        await store.saveApiKey('fixture');
        await store.saveGenerationSettings(
          const GenerationSettings(model: 'deepseek-v4-pro'),
        );
        await store.saveSessions([ChatSession(id: 'image-chat')], 'image-chat');
      });
      final models = <String>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          draftAssetStore: assets(),
          clientFactory: () => _Client([], models: models),
        ),
      );
      final switcher = find.byKey(const ValueKey('composer-image-model'));
      await _waitFor(tester, () => switcher.evaluate().isNotEmpty);
      expect(find.text('图片需用 Flash · 切换本轮'), findsOneWidget);
      await tester.tap(switcher);
      await tester.pumpAndSettle();
      expect(find.text('本轮 Flash'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await _waitFor(tester, () => models.isNotEmpty);
      expect(models, ['deepseek-flash']);
      final persisted = await tester.runAsync(
        () => LocalStore().readGenerationSettings(),
      );
      expect(persisted?.model, 'deepseek-v4-pro');
    },
  );

  testWidgets('deleting a conversation preserves assets shared by a branch', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final root = Directory.systemTemp.createTempSync('glassseek-shared-asset-');
    addTearDown(() => root.deleteSync(recursive: true));
    final assets = DraftAssetStore(
      supportDirectory: () async => root,
      temporaryDirectory: () async => Directory('${root.path}/temp'),
    );
    final store = _DeleteStore();
    late final DraftAttachment reference;
    await tester.runAsync(() async {
      final source = File('${root.path}/fixture.txt')
        ..writeAsStringSync('shared attachment');
      reference = await assets.importFile(
        'origin',
        PlatformFile(
          name: 'fixture.txt',
          size: source.lengthSync(),
          path: source.path,
        ),
      );
      source.deleteSync();
      final message = ChatMessage(
        role: 'user',
        content: '原对话',
        attachments: ['fixture.txt'],
        sentAttachments: {
          'fixture.txt': SentAttachmentReference.local(
            ownerId: 'origin',
            attachment: reference,
          ),
        },
      );
      await LocalStore().saveSessions([
        ChatSession(id: 'origin', messages: [message]),
        ChatSession(
          id: 'branch',
          name: '分支对话',
          parentId: 'origin',
          messages: [ChatMessage.fromJson(message.toJson())],
        ),
      ], 'origin');
    });
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        store: store,
        draftAssetStore: assets,
      ),
    );
    final originMenu = find.byKey(const ValueKey('chat-options-origin'));
    await _waitFor(tester, () => originMenu.evaluate().isNotEmpty);
    Future<void> removeOrigin() async {
      final menu = tester
          .widgetList<GlassActionMenu>(find.byType(GlassActionMenu))
          .singleWhere(
            (item) => item.buttonKey == const ValueKey('chat-options-origin'),
          );
      menu.items.singleWhere((item) => item.label == '删除').onPressed!();
      await tester.pumpAndSettle();
      final confirm = find.descendant(
        of: find.byType(ConfirmDelete),
        matching: find.text('删除'),
      );
      await tester.runAsync(() async {
        await tester.tap(confirm);
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
    }

    store.failNext = true;
    await removeOrigin();
    await _waitFor(
      tester,
      () => find.text('未能删除对话，原记录已保留').evaluate().isNotEmpty,
    );
    expect(find.text('未能删除对话，原记录已保留'), findsOneWidget);
    final before = await tester.runAsync(() => LocalStore().readSessions());
    expect(
      before!.sessions.map((s) => s.id),
      containsAll(['origin', 'branch']),
    );

    await removeOrigin();
    await _waitFor(tester, () => originMenu.evaluate().isEmpty);
    expect(originMenu, findsNothing);
    final persisted = await tester.runAsync(() => LocalStore().readSessions());
    expect(persisted!.sessions.single.id, 'branch');
    expect(persisted.activeId, 'branch');
    var swept = false;
    unawaited(
      assets
          .sweepUnowned(
            {},
            sent: persisted
                .sessions
                .single
                .messages
                .single
                .sentAttachments
                .values,
            grace: const Duration(seconds: -1),
          )
          .then((_) => swept = true),
    );
    await _waitFor(tester, () => swept);
    expect(swept, isTrue);
    final retained = await tester.runAsync(
      () => utf8.decoder.bind(assets.openRead('origin', reference)).join(),
    );
    expect(retained, 'shared attachment');
  });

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
    await tester.pumpWidget(const SizedBox.shrink());
    final reopeningStore = LocalStore();
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        draftAssetStore: assetStore(),
        store: reopeningStore,
      ),
    );
    await _waitFor(
      tester,
      () => find.text('same (2).txt').evaluate().isNotEmpty,
    );
    final sentSecond = find.byKey(
      const ValueKey(('attachment-open', 'same (2).txt')),
    );
    expect(sentSecond, findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(sentSecond);
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(find.text('second-file-unique'), findsOneWidget);
    expect(find.text('保存文件'), findsOneWidget);
    expect(find.text('分享文件'), findsOneWidget);
    final picker = _Picker(PlatformFile(name: 'unused.txt', size: 0));
    FilePicker.platform = picker;
    await tester.tap(find.text('保存文件'));
    await tester.pumpAndSettle();
    expect(picker.saves, [('same (2).txt', 'second-file-unique')]);
    await tester.tap(find.text('添加到输入栏'));
    await _waitFor(
      tester,
      () =>
          reopeningStore.draftSnapshots['chat']?.attachments.isNotEmpty ??
          false,
    );
    expect(find.byTooltip('移除附件'), findsOneWidget);
    final reused = LocalStore();
    await tester.runAsync(() => reused.readSessions());
    expect(reused.draftSnapshots['chat']?.attachments.single.name, 'same.txt');
    final draft = reused.draftSnapshots['chat']!.attachments.single;
    final contents = await tester.runAsync(
      () => utf8.decoder.bind(assetStore().openRead('chat', draft)).join(),
    );
    expect(contents, 'second-file-unique');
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
  final saves = <(String?, String)>[];

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    saves.add((fileName, utf8.decode(bytes!)));
    return fileName;
  }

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
  _Client(this.uploads, {this.models});
  final List<String> uploads;
  final List<String>? models;
  @override
  Future<Map<String, dynamic>> uploadFile({
    required String key,
    required String name,
    required Stream<List<int>> bytes,
    required int length,
    required bool image,
    Future<void>? abortTrigger,
  }) async {
    uploads.add(
      await (image ? const Utf8Decoder(allowMalformed: true) : utf8.decoder)
          .bind(bytes)
          .join(),
    );
    return {
      'type': image ? 'image' : 'document',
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
    models?.add(settings.model);
    yield '测试回复';
    onStop?.call('end_turn');
    onComplete?.call([
      {'type': 'text', 'text': '测试回复'},
    ]);
  }
}

class _DeleteStore extends LocalStore {
  bool failNext = false;

  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    if (failNext && sessions.every((session) => session.id != 'origin')) {
      failNext = false;
      throw StateError('fixture disk failure');
    }
    await super.saveSessions(sessions, activeId);
  }
}
