@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:deepseek_glass/models/appearance_settings.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/classroom_audio_job.dart';
import 'package:deepseek_glass/models/knowledge_entry.dart';
import 'package:deepseek_glass/models/message_quote.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/sent_attachment.dart';
import 'package:deepseek_glass/models/usage.dart';
import 'package:deepseek_glass/screens/prompt_templates.dart';
import 'package:deepseek_glass/services/backup/backup_catalog.dart';
import 'package:deepseek_glass/services/backup/backup_repository.dart';
import 'package:deepseek_glass/services/backup/glassseek_archive.dart';
import 'package:deepseek_glass/storage/classroom_store.dart';
import 'package:deepseek_glass/storage/classroom_audio_job_store.dart';
import 'package:deepseek_glass/storage/draft_asset_store.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/storage/storage_profile.dart';
import 'package:deepseek_glass/storage/workspace_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);
  String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

const _password = 'synthetic file passphrase 跨设备';
const _secret = 'synthetic-local-credential-never-exported';

Future<Uint8List> _bytes(Stream<List<int>> stream) async {
  final output = BytesBuilder();
  await for (final chunk in stream) {
    output.add(chunk);
  }
  return output.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late _TestPaths paths;
  final originalPaths = PathProviderPlatform.instance;
  setUp(() async {
    folder = await Directory.systemTemp.createTemp('glassseek-restore-test-');
    paths = _TestPaths(folder.path);
    PathProviderPlatform.instance = paths;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() async {
    PathProviderPlatform.instance = originalPaths;
    await folder.delete(recursive: true);
  });

  test(
    'independent install recovers chats, versions, project, classroom and files',
    () async {
      final local = LocalStore.persistent(StorageProfile.original);
      final workspace = WorkspaceStore();
      final classrooms = ClassroomStore();
      final assets = DraftAssetStore();
      final fileBytes = Uint8List.fromList(
        List.generate(300000, (i) => i % 251),
      );
      final note = PlatformFile(
        name: 'notes.txt',
        bytes: fileBytes,
        size: fileBytes.length,
      );
      final project = await workspace.saveProject(name: 'Synthetic project');
      final document = await workspace.importFile(note, projectId: project.id);
      final draftFile = await assets.importFile('parent', note);
      final date = DateTime.utc(2026, 12, 8);
      await classrooms.appendTranscript(
        'parent',
        'Synthetic transcript',
        startedAt: date,
      );
      final reference = Uint8List.fromList(
        utf8.encode('Synthetic classroom source'),
      );
      await classrooms.importDocument(
        'parent',
        PlatformFile(
          name: 'classroom.txt',
          size: reference.length,
          bytes: reference,
        ),
      );
      final previous = ReplyVersion.freeze(
        ChatMessage(
          id: 'reply',
          versionId: 'old',
          role: 'assistant',
          content: 'Synthetic earlier answer',
        ),
      );
      final parent = ChatSession(
        id: 'parent',
        projectId: project.id,
        hasClassroomRecord: true,
        messages: [
          ChatMessage(
            role: 'user',
            content: 'Synthetic question',
            sentAttachments: {
              'notes.txt': SentAttachmentReference.local(
                ownerId: 'parent',
                attachment: draftFile,
              ),
            },
          ),
          ChatMessage(
            id: 'reply',
            versionId: 'new',
            role: 'assistant',
            content: 'Synthetic current answer',
            previousReplies: [previous],
          ),
        ],
      );
      final quote = MessageQuote.capture(
        const MessageOrigin('reply', 'new', ownerId: 'parent'),
        'Synthetic current answer',
        0,
        'Synthetic'.length,
      );
      final knowledge = KnowledgeEntry(
        id: '00000000-0000-4000-8000-000000000012',
        sourceChatId: parent.id,
        blockId: 'reply',
        quote: quote,
        title: 'Synthetic saved quote',
        savedAt: date,
      );
      await local.saveKnowledge(knowledge);
      final audio = List<int>.filled(32044, 0)..setAll(0, [82, 73, 70, 70]);
      final job = AudioJob(
        classroomId: parent.id,
        captureEpoch: 'synthetic-epoch',
        captureSeq: 1,
        chunkId: 'synthetic-audio',
        sampleStart: 0,
        sampleEnd: 16000,
        byteLength: audio.length,
        startedAt: date,
        endedAt: date.add(const Duration(seconds: 1)),
        expiresAt: date.add(const Duration(minutes: 15)),
      );
      await ClassroomAudioJobStore().retainStream(job, Stream.value(audio));
      final branch = ChatSession(
        id: 'branch',
        parentId: parent.id,
        projectId: project.id,
      );
      await local.saveApiKey(_secret);
      await local.saveGenerationSettings(
        const GenerationSettings(system: 'Synthetic instruction'),
      );
      await local.saveDailyUsageBudget(5);
      await AppearanceStore().write(
        const AppearanceSettings(theme: AppearanceTheme.dark),
      );
      await const PromptTemplateBook().save([
        const PromptTemplate('sample', 'Synthetic prompt', 'Prompt'),
      ]);
      local
        ..usageLedger = DeepSeekUsage.fromJson({
          'requests': [
            {
              'id': 'meter',
              'model': 'deepseek-flash',
              'startedAt': date.toIso8601String(),
              'reportedAt': date.toIso8601String(),
              'output': 4,
            },
          ],
        })
        ..draftSnapshots = {
          'parent': DraftSnapshot(
            text: 'Synthetic draft',
            attachments: [draftFile],
          ),
        }
        ..readingOffsets = {'parent': 41};
      await local.saveSessions([parent, branch], branch.id);
      const secure = FlutterSecureStorage();
      const deviceKeyName = 'glassseek_history_aes_key_v2';
      final sourceKey = await secure.read(key: deviceKeyName);
      expect(sourceKey, isNotEmpty);
      final archive = await _bytes(
        BackupRepository(local).export(_password, BackupCancellation()),
      );
      expect(latin1.decode(archive), isNot(contains('Synthetic question')));
      final decoded = await BackupArchive.decode(
        source: () => Stream.value(archive),
        password: _password,
        cancellation: BackupCancellation(),
      );
      addTearDown(decoded.unlock.dispose);
      expect(jsonEncode(decoded.manifest), isNot(contains(_secret)));
      expect(
        jsonEncode(decoded.manifest),
        isNot(contains('glassseek_history_aes_key')),
      );
      await local.close();

      // A different app sandbox with independent preferences and secure storage.
      paths.path = (await folder.createTemp('independent-')).path;
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final empty = LocalStore.persistent(StorageProfile.original);
      final repository = BackupRepository(empty);
      Stream<List<int>> source() => Stream.value(archive);
      await empty.saveSessions([
        ChatSession(id: 'target-sentinel'),
      ], 'target-sentinel');
      await expectLater(
        repository.inspect(
          source,
          'incorrect transfer password',
          BackupCancellation(),
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
      expect(
        (await empty.readSessions()).sessions.single.id,
        'target-sentinel',
      );
      final preview = await repository.inspect(
        source,
        _password,
        BackupCancellation(),
      );
      addTearDown(preview.unlock.dispose);
      expect(preview.catalog.sessions.length, 2);
      expect(preview.catalog.assetSizes.length, 3);
      final plan = (
        sections: BackupSection.values.toSet(),
        mode: BackupMode.replace,
        conflict: BackupConflict.useBackup,
      );
      final damaged = Uint8List.fromList(archive)..[archive.length - 10] ^= 1;
      await expectLater(
        repository.restore(
          () => Stream.value(damaged),
          preview,
          plan,
          BackupCancellation(),
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
      expect((await StorageProfile.readActive()).id, isEmpty);
      expect(
        (await empty.readSessions()).sessions.single.id,
        'target-sentinel',
      );
      final target = await repository.restore(
        source,
        preview,
        plan,
        BackupCancellation(),
      );
      final importedKey = await secure.read(key: target.key(deviceKeyName));
      expect(importedKey, isNotEmpty);
      expect(importedKey, isNot(sourceKey));
      expect((await StorageProfile.readActive()).id, target.id);
      await empty.close();

      final reopened = LocalStore.persistent(await StorageProfile.readActive());
      final restored = await reopened.readSessions();
      expect(restored.activeId, branch.id);
      expect(restored.sessions.last.parentId, parent.id);
      expect(
        restored.sessions.first.messages.last.previousReplies.single
            .restore()
            .content,
        'Synthetic earlier answer',
      );
      expect(restored.sessions.first.projectId, project.id);
      expect(reopened.draftSnapshots['parent']?.text, 'Synthetic draft');
      expect(reopened.readingOffsets['parent'], 41);
      expect(reopened.usageLedger.output, 4);
      expect(await reopened.readApiKey(), isNull);
      expect(
        (await reopened.readGenerationSettings()).system,
        'Synthetic instruction',
      );
      expect(await reopened.readDailyUsageBudget(), 5);
      expect(
        (await AppearanceStore(profile: target).read()).theme,
        AppearanceTheme.dark,
      );
      expect(
        (await PromptTemplateBook(profile: target).read()).single.id,
        'sample',
      );
      final restoredClassroom = await ClassroomStore(
        profile: target,
      ).read(parent.id);
      expect(restoredClassroom.segments.single.text, 'Synthetic transcript');
      expect(
        restoredClassroom.documents.single.chunks.join(' '),
        contains('Synthetic classroom source'),
      );
      final restoredWorkspace = WorkspaceStore(profile: target);
      expect((await restoredWorkspace.read()).files.single.id, document.id);
      expect(
        await _bytes(restoredWorkspace.openBackupFile(document)),
        fileBytes,
      );
      expect(
        await _bytes(
          DraftAssetStore(profile: target).openRead(parent.id, draftFile),
        ),
        fileBytes,
      );
      expect(
        (await reopened.readKnowledge()).single.quote.toJson(),
        quote.toJson(),
      );
      final restoredQueue = ClassroomAudioJobStore(profile: target);
      expect((await restoredQueue.list(parent.id)).single.chunkId, job.chunkId);
      expect(await restoredQueue.readAudio(job), audio);
      await reopened.close();
    },
  );

  test(
    'wrong password, truncation, corruption, unknown version and cancellation',
    () async {
      final archive = await _bytes(
        BackupArchive.encode(
          manifest: {
            'assets': {'sample': 3},
          },
          password: _password,
          assets: {
            'sample': () => Stream.value([1, 2, 3]),
          },
          cancellation: BackupCancellation(),
        ),
      );
      await expectLater(
        BackupArchive.decode(
          source: () => Stream.value(archive),
          password: 'a different passphrase',
          cancellation: BackupCancellation(),
        ),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
      final verified = await BackupArchive.decode(
        source: () => Stream.value(archive),
        password: _password,
        cancellation: BackupCancellation(),
      );
      addTearDown(verified.unlock.dispose);
      Future<void> decode(List<int> bytes) async {
        await BackupArchive.decode(
          source: () => Stream.value(bytes),
          unlock: verified.unlock,
          cancellation: BackupCancellation(),
        );
      }

      final edited = Uint8List.fromList(archive)..[archive.length - 30] ^= 1;
      await expectLater(
        decode(edited),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
      await expectLater(
        decode(archive.sublist(0, archive.length - 1)),
        throwsFormatException,
      );
      final future = Uint8List.fromList(archive)..[9] = 100;
      await expectLater(decode(future), throwsFormatException);
      final differentHeader = Uint8List.fromList(archive)..[10] ^= 1;
      await expectLater(decode(differentHeader), throwsFormatException);

      await expectLater(
        BackupArchive.decode(
          source: () => Stream.value(archive),
          password: _password,
          cancellation: BackupCancellation()..cancel(),
        ),
        throwsA(isA<BackupCancelled>()),
      );
    },
  );

  test(
    'selection, conflicts, idempotency and failure before publication',
    () async {
      final local = LocalStore.persistent(StorageProfile.original);
      await local.saveGenerationSettings(
        const GenerationSettings(system: 'Backup setting'),
      );
      await local.saveSessions([
        ChatSession(id: 'same', name: 'Backup name'),
        ChatSession(id: 'added'),
      ], 'same');
      final backup = await _bytes(
        BackupRepository(local).export(_password, BackupCancellation()),
      );
      await local.saveGenerationSettings(
        const GenerationSettings(system: 'Local setting'),
      );
      await local.saveSessions([
        ChatSession(id: 'same', name: 'Local name'),
        ChatSession(id: 'local'),
      ], 'local');
      Stream<List<int>> source() => Stream.value(backup);
      final repository = BackupRepository(
        local,
        beforePublish: () async {
          throw StateError('injected publication failure');
        },
      );
      final preview = await repository.inspect(
        source,
        _password,
        BackupCancellation(),
      );
      expect(preview.conflicts, 1);
      const keep = (
        sections: {BackupSection.history},
        mode: BackupMode.merge,
        conflict: BackupConflict.keepLocal,
      );
      final localCatalog = await repository.capture(BackupCancellation());
      final useBackup = localCatalog.apply(preview.catalog, (
        sections: keep.sections,
        mode: keep.mode,
        conflict: BackupConflict.useBackup,
      ));
      expect(
        useBackup.catalog.sessions
            .singleWhere((session) => session.id == 'same')
            .name,
        'Backup name',
      );
      await expectLater(
        repository.restore(source, preview, keep, BackupCancellation()),
        throwsStateError,
      );
      expect((await StorageProfile.readActive()).id, isEmpty);
      expect((await local.readSessions()).sessions.map((item) => item.id), [
        'same',
        'local',
      ]);
      final other = BackupRepository(local);
      final target = await other.restore(
        source,
        preview,
        keep,
        BackupCancellation(),
      );
      await local.close();
      final restored = LocalStore.persistent(target);
      final result = await restored.readSessions();
      expect(result.sessions.map((item) => item.id).toSet(), {
        'same',
        'added',
        'local',
      });
      expect(
        result.sessions.singleWhere((session) => session.id == 'same').name,
        'Local name',
      );
      expect((await restored.readGenerationSettings()).system, 'Local setting');
      final repaired = BackupRepository(restored);
      final secondPreview = await repaired.inspect(
        source,
        _password,
        BackupCancellation(),
      );
      final merged = await repaired.restore(
        source,
        secondPreview,
        keep,
        BackupCancellation(),
      );
      final afterMerge = LocalStore.persistent(merged);
      expect((await afterMerge.readSessions()).sessions.length, 3);
      await restored.close();
      await afterMerge.close();
    },
  );
}
