import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/api/request_history.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/workspace.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/storage/workspace_store.dart';
import 'package:deepseek_glass/ui/message_bubble.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const sources = {
  'wanted.txt': ('a', '楼顶太阳能逆变器的散热余量只有 4°C。这是现场记录。'),
  'irrelevant.txt': ('a', '食堂甜品供应以凉粉和绿豆汤为主。'),
  'outside.txt': ('b', '楼顶太阳能逆变器 并非本项目的外部资料 SECRET_OTHER。'),
  'global.txt': (null, '楼顶太阳能逆变器 全局资料不能自动使用 SECRET_GLOBAL。'),
};

void main() {
  testWidgets(
    'project retrieval adds relevant local evidence without uploading a file',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final workspace = _Workspace();
      final repo = _Local();
      final sent = <String>[];
      Widget app() => buildGlassSeekApp(
        liquidGlass: null,
        workspaceStore: workspace,
        store: repo,
        clientFactory: () => _Wire(sent),
      );
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('composer-input')),
        '楼顶太阳能逆变器的散热余量是多少？',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      for (var i = 0; i < 80 && sent.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();

      expect(sent.single, contains('散热余量只有 4°C'));
      expect(sent.single, contains('wanted.txt'));
      expect(sent.single, isNot(contains('SECRET_OTHER')));
      expect(sent.single, isNot(contains('SECRET_GLOBAL')));
      expect(sent.single, isNot(contains('凉粉和绿豆汤')));
      expect(sent.single, isNot(contains('file_id')));
      expect(
        workspace.staged,
        everyElement(anyOf('wanted.txt', 'irrelevant.txt')),
      );
      expect(repo.history.messages.last.requestEvidence?.workspaceIds, {
        'wanted.txt',
      });

      await tester.tap(
        find.descendant(
          of: find.byType(MessageBubble),
          matching: find.text('Flash'),
        ),
      );
      await tester.pumpAndSettle();
      final citation = find.text('[P1] wanted.txt · 摘录 1');
      expect(citation, findsOneWidget);
      await tester.tap(citation);
      await tester.pumpAndSettle();
      expect(find.textContaining('散热余量只有 4°C'), findsOneWidget);

      workspace.removed.add('wanted.txt');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('composer-input')),
        '再问楼顶太阳能逆变器的散热余量？',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      for (var i = 0; i < 80 && sent.length < 2; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();
      expect(sent, hasLength(2));
      expect(sent.last, isNot(contains('4°C')));
      expect(sent.last, isNot(contains('wanted.txt')));
      expect(
        repo.history.messages[1].projectCitations.single.fileId,
        'wanted.txt',
      );
      expect(repo.history.messages.last.requestEvidence?.workspaceIds, isEmpty);
    },
  );
}

class _Workspace extends WorkspaceStore {
  final staged = <String>[];
  final removed = <String>{};
  @override
  Future<void> purgeStagedFiles({
    Duration maxAge = const Duration(hours: 12),
  }) async {}

  @override
  Future<WorkspaceSnapshot> read() async => WorkspaceSnapshot(
    projects: const [
      ChatProject(id: 'a', name: '建筑项目'),
      ChatProject(id: 'b', name: '其他项目'),
    ],
    files: [
      for (final entry in sources.entries)
        if (!removed.contains(entry.key))
          WorkspaceFile(
            id: entry.key,
            name: entry.key,
            projectId: entry.value.$1,
            size: utf8.encode(entry.value.$2).length,
            addedAt: DateTime.utc(2026, 12, 1),
          ),
    ],
  );
  @override
  Future<StagedWorkspaceFiles> stageFiles(
    Iterable<String> ids, {
    required String? projectId,
  }) async {
    if (projectId != 'a') throw StateError('incorrect test project');
    final files = <PlatformFile>[];
    for (final id in ids) {
      if (removed.contains(id)) throw StateError('revoked fixture');
      final item = sources[id]!;
      if (item.$1 != projectId) throw StateError('unscoped retrieval');
      staged.add(id);
      final bytes = Uint8List.fromList(utf8.encode(item.$2));
      files.add(
        PlatformFile(
          name: id,
          size: bytes.length,
          bytes: bytes,
          identifier: id,
        ),
      );
    }
    return _Stage(files);
  }
}

class _Stage implements StagedWorkspaceFiles {
  _Stage(this.files);
  @override
  final List<PlatformFile> files;
  @override
  Future<void> dispose() async {}
}

class _Local extends LocalStore {
  ChatSession history = ChatSession(id: 'chat-a', projectId: 'a');
  @override
  Future<String?> readApiKey() async => 'fixture';
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (
    sessions: [ChatSession.fromJson(history.toJson())],
    activeId: history.id,
  );
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    history = ChatSession.fromJson(sessions.single.toJson());
  }
}

class _Wire extends DeepSeekClient {
  _Wire(this.received);
  final List<String> received;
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
    received.add(jsonEncode(requestHistory(history, prefix: prefix)));
    yield '项目回复';
    onStop?.call('end_turn');
  }
}
