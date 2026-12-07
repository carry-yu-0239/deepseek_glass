import 'dart:io';

import 'package:deepseek_glass/api/request_history.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/project_deletion.dart';
import 'package:deepseek_glass/models/sent_attachment.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/storage/workspace_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Map<String, dynamic> document(String id) => {
    'type': 'document',
    'source': {'type': 'file', 'file_id': id},
  };

  test(
    'revocation preserves verified local and unrelated workspace blocks',
    () {
      final question = ChatMessage(
        role: 'user',
        content: '正文保留',
        attachments: ['A.txt', 'B.txt', 'C.txt'],
        sentAttachments: {
          'A.txt': const SentAttachmentReference.workspace('private-a'),
          'B.txt': const SentAttachmentReference.workspace('allowed-b'),
          'C.txt': const SentAttachmentReference.local(
            ownerId: 'owner',
            attachment: DraftAttachment(
              assetId: 'asset',
              name: 'C.txt',
              size: 4,
            ),
          ),
        },
        blocks: [
          document('wire-private-a'),
          document('wire-allowed-b'),
          document('wire-local-c'),
          {'type': 'text', 'text': '正文保留'},
        ],
      );
      final first = revokeProjectAttachments(
        question,
        deletedFiles: {'private-a'},
        migratingProject: true,
      );
      final reopened = ChatMessage.fromJson(first.toJson());
      expect(
        identical(
          revokeProjectAttachments(
            reopened,
            deletedFiles: {'private-a'},
            migratingProject: false,
          ),
          reopened,
        ),
        isTrue,
      );
      final second = revokeProjectAttachments(
        reopened,
        deletedFiles: {'allowed-b'},
        migratingProject: false,
      );
      expect(second.content, '正文保留');
      expect(second.attachments, ['A.txt', 'B.txt', 'C.txt']);
      expect(second.blocks, [
        document('wire-local-c'),
        {'type': 'text', 'text': '正文保留'},
      ]);
    },
  );

  testWidgets(
    'cold start completes a deletion interrupted before chat migration',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final root = Directory.systemTemp.createTempSync(
        'glassseek-project-delete-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      WorkspaceStore workspace() =>
          WorkspaceStore(supportDirectory: () async => root);

      late String projectId, keptFile;
      await tester.runAsync(() async {
        final files = workspace();
        final project = await files.saveProject(
          name: '已删除项目',
          systemPrompt: '仅项目使用',
        );
        projectId = project.id;
        final source = File('${root.path}/fixture.txt')
          ..writeAsStringSync('private file');
        final resource = await files.importFile(
          PlatformFile(
            name: 'fixture.txt',
            size: source.lengthSync(),
            path: source.path,
          ),
          projectId: project.id,
        );
        final global = await files.importFile(
          PlatformFile(
            name: 'shared.txt',
            size: source.lengthSync(),
            path: source.path,
          ),
        );
        keptFile = global.id;
        final history = LocalStore()
          ..draftSnapshots = {
            'saved-chat': DraftSnapshot(
              text: '要恢复的草稿',
              references: {resource.id, global.id},
            ),
          };
        await history.saveSessions([
          ChatSession(
            id: 'saved-chat',
            projectId: project.id,
            name: '应恢复的项目对话',
            messages: [
              ChatMessage(
                role: 'user',
                content: '之前的消息',
                attachments: ['fixture.txt', 'shared.txt'],
                sentAttachments: {
                  'fixture.txt': SentAttachmentReference.workspace(resource.id),
                  'shared.txt': SentAttachmentReference.workspace(global.id),
                },
                blocks: [
                  document('redacted-id'),
                  document('permitted-id'),
                  {'type': 'text', 'text': '之前的消息'},
                ],
              ),
              ChatMessage(role: 'assistant', content: '之前的回复'),
            ],
          ),
        ], 'saved-chat');
        await files.deleteProject(project.id);
        await files.saveProject(name: '别的项目');
        final journal = await files.read();
        expect(journal.pendingDeletions, {
          project.id: {resource.id},
        });
        expect(journal.files.single.id, global.id);
        // Crash window: project index has committed. No app callback has run.
        final before = await LocalStore().readSessions();
        expect(before.sessions.single.projectId, project.id);
      });

      Future<void> waitFor(bool Function() done) async {
        for (var i = 0; i < 40 && !done(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 40));
        }
      }

      // Simulate a failing history transaction, then a fresh app boot.
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          workspaceStore: workspace(),
          store: _RejectMigration(),
        ),
      );
      final failed = find.text('未能迁移项目对话，请重新打开资料库重试');
      await waitFor(() => failed.evaluate().isNotEmpty);
      expect(failed, findsOneWidget);
      final midway = (await tester.runAsync(
        () => LocalStore().readSessions(),
      ))!;
      expect(midway.sessions.single.projectId, projectId);
      await tester.pumpWidget(const SizedBox.shrink());

      final nextWorkspace = workspace();
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, workspaceStore: nextWorkspace),
      );
      final active = find.byKey(const ValueKey(('chat-scroll', 'saved-chat')));
      // Interleave filesystem progress with fake widget time.
      var read = false;
      await waitFor(() => active.evaluate().isNotEmpty);
      nextWorkspace.read().then((snapshot) {
        read = snapshot.pendingDeletions.isEmpty;
      });
      await waitFor(() => read);
      if (!read) {
        nextWorkspace.read().then((snapshot) {
          read = snapshot.pendingDeletions.isEmpty;
        });
        await waitFor(() => read);
      }
      expect(read, isTrue);
      expect(active, findsOneWidget);
      final restored = LocalStore();
      final actual = (await tester.runAsync(() => restored.readSessions()))!;
      expect(actual.sessions.single.projectId, isNull);
      expect(actual.sessions.single.title, '应恢复的项目对话');
      expect(actual.activeId, 'saved-chat');
      expect(restored.draftSnapshots['saved-chat']?.text, '要恢复的草稿');
      expect(restored.draftSnapshots['saved-chat']?.references, [keptFile]);
      final wire = requestHistory([
        ...actual.sessions.single.messages,
        ChatMessage(role: 'user', content: '新问题'),
      ]);
      expect(wire.first['content'], [
        document('permitted-id'),
        {'type': 'text', 'text': '之前的消息'},
      ]);
    },
  );
}

class _RejectMigration extends LocalStore {
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    if (sessions.any((s) => s.id == 'saved-chat' && s.projectId == null)) {
      throw StateError('fixture interrupted history write');
    }
    await super.saveSessions(sessions, activeId);
  }
}
