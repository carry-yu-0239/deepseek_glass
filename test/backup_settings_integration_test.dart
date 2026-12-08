import 'dart:io';
import 'dart:typed_data';

import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/screens/backup_sheet.dart';
import 'package:deepseek_glass/services/backup/backup_repository.dart';
import 'package:deepseek_glass/services/backup/glassseek_archive.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/storage/storage_profile.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

const _password = 'synthetic file passphrase 测试';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  final original = PathProviderPlatform.instance;
  setUp(() async {
    folder = await Directory.systemTemp.createTemp(
      'glassseek-settings-restore-test-',
    );
    PathProviderPlatform.instance = _TestPaths(folder.path);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() async {
    PathProviderPlatform.instance = original;
    await folder.delete(recursive: true);
  });

  testWidgets(
    'phone restore previews the selected file and commits after confirmation',
    (tester) async {
      final history = LocalStore();
      final repository = BackupRepository(history);
      final picked = (await tester.runAsync(() async {
        await history.saveSessions([
          ChatSession(id: 'from-backup', name: 'Archived fixture'),
        ], 'from-backup');
        final bytes = BytesBuilder();
        await for (final chunk in repository.export(
          _password,
          BackupCancellation(),
        )) {
          bytes.add(chunk);
        }
        final content = bytes.takeBytes();
        final file = File('${folder.path}/fixture.glassseek');
        await file.writeAsBytes(content, flush: true);
        await history.saveSessions([
          ChatSession(
            id: 'current',
            name: 'Current fixture',
            messages: [
              ChatMessage(role: 'user', content: 'Current fixture text'),
            ],
          ),
        ], 'current');
        return PlatformFile(
          name: 'fixture.glassseek',
          path: file.path,
          size: content.length,
        );
      }))!;
      FilePicker.platform = _BackupPicker(picked);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      StorageProfile? result;
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: history,
          onProfileRestored: (profile) => result = profile,
        ),
      );
      await tester.pumpAndSettle();
      await _waitForWidget(
        tester,
        () => find.text('Current fixture text').evaluate().isNotEmpty,
      );
      final dock = find.byKey(const ValueKey('native-chat-dock'));
      await tester.tap(
        find.descendant(of: dock, matching: find.text('设置')).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-backup')));
      await tester.pumpAndSettle();
      final sheet = find.byType(BackupSheet);
      await tester.tap(find.descendant(of: sheet, matching: find.text('恢复备份')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(of: sheet, matching: find.byType(prism.TextField)),
        _password,
      );
      await tester.runAsync(() => tester.tap(find.text('选择并校验备份')));
      await _waitForWidget(
        tester,
        () => find.text('备份校验通过').evaluate().isNotEmpty,
      );
      expect(result, isNull);
      expect((await StorageProfile.readActive()).id, isEmpty);
      await tester.tap(find.text('替换所选数据'));
      await tester.pumpAndSettle();
      final apply = find.text('恢复所选数据');
      await tester.ensureVisible(apply);
      await tester.tap(apply);
      await tester.pumpAndSettle();
      expect(find.text('替换所选数据？'), findsOneWidget);
      await tester.runAsync(() => tester.tap(find.text('确认替换')));
      await _waitForWidget(tester, () => result != null);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final opened = LocalStore.persistent(result!);
        expect((await opened.readSessions()).sessions.single.id, 'from-backup');
        await opened.close();
      });
    },
  );
}

Future<void> _waitForWidget(WidgetTester tester, bool Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 45));
  while (!done() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue);
}

class _BackupPicker extends FilePicker {
  _BackupPicker(this.file);
  final PlatformFile file;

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
    expect(allowedExtensions, ['glassseek']);
    return FilePickerResult([file]);
  }
}
