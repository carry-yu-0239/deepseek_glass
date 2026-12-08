@TestOn('browser')
library;

import 'dart:typed_data';

import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/services/backup/backup_catalog.dart';
import 'package:deepseek_glass/services/backup/backup_repository.dart';
import 'package:deepseek_glass/services/backup/glassseek_archive.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/storage/storage_profile.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Web encrypted history stays local and a portable backup restores it',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final history = LocalStore.persistent(StorageProfile.original);
      history.draftSnapshots = {
        'browser': DraftSnapshot(text: 'private-browser-draft'),
      };
      await history.saveSessions([
        ChatSession(
          id: 'browser',
          messages: [
            ChatMessage(role: 'user', content: 'private-browser-body'),
          ],
        ),
      ], 'browser');
      expect(history.databaseVersion, 0);
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        expect(prefs.get(key).toString(), isNot(contains('private-browser-')));
      }
      const password = 'browser backup phrase 测试';
      final bytes = BytesBuilder();
      await for (final chunk in BackupRepository(
        history,
      ).export(password, BackupCancellation())) {
        bytes.add(chunk);
      }
      final file = bytes.takeBytes();
      Stream<List<int>> source() => Stream.value(file);
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final fresh = LocalStore.persistent(StorageProfile.original);
      final backup = BackupRepository(fresh);
      final preview = await backup.inspect(
        source,
        password,
        BackupCancellation(),
      );
      final restored = await backup.restore(source, password, preview, (
        sections: BackupSection.values.toSet(),
        mode: BackupMode.replace,
        conflict: BackupConflict.useBackup,
      ), BackupCancellation());
      final reopened = LocalStore.persistent(restored);
      expect(
        (await reopened.readSessions()).sessions.single.messages.single.content,
        'private-browser-body',
      );
      expect(reopened.draftSnapshots['browser']?.text, 'private-browser-draft');
      expect((await StorageProfile.readActive()).id, restored.id);
    },
  );
}
