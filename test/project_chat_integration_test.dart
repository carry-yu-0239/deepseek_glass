import 'dart:convert';
import 'dart:async';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/workspace.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/storage/workspace_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets(
    'mobile clip meets actual Prism dock with and without safe area',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
      for (final bottom in [0.0, 31.0]) {
        tester.view.padding = FakeViewPadding(bottom: bottom);
        tester.view.viewPadding = FakeViewPadding(bottom: bottom);
        await tester.pumpAndSettle();
        expect(
          tester
              .getBottomLeft(find.byKey(const ValueKey('dock-content-edge')))
              .dy,
          closeTo(
            tester.getTopLeft(find.byType(prism.FloatingNavigationBar)).dy,
            .5,
          ),
        );
      }
    },
  );

  testWidgets(
    'project isolates history and @ references; send applies project prompt',
    (tester) async {
      final workspace = _WorkspaceFixture();
      const project = 'project-a';
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final requests = <Map<String, Object?>>[];
      final store = _MemoryStore();
      final uploaded = <String>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          workspaceStore: workspace,
          clientFactory: () => _FixtureClient(requests, uploaded),
        ),
      );
      await tester.pumpAndSettle();
      final menu = find.byKey(const ValueKey('workspace-menu'));
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('workspace-project-$project')));
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('composer-input'));
      TextEditingController controller() =>
          tester.widget<prism.TextField>(input).controller!;
      await tester.enterText(input, '请总结 @');
      await tester.pumpAndSettle();
      expect(find.text('project-note.txt'), findsOneWidget);
      expect(find.text('global-notes.txt'), findsOneWidget);
      expect(find.text('other-secret.txt'), findsNothing);
      await tester.tap(find.text('project-note.txt'));
      await tester.pumpAndSettle();
      expect(controller().text, '请总结 ');
      expect(uploaded, isEmpty);
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await tester.pumpAndSettle();
      expect(uploaded, ['project-note.txt']);
      expect(requests.single['system'], '用项目专用格式');
      expect(requests.single['file'], 'document');
      expect(find.text('项目答复'), findsOneWidget);
      expect(store.active?.projectId, project);
    },
  );
  testWidgets(
    'project send waits for authoritative configuration and preserves draft',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final workspace = _DelayedWorkspace();
      final storage = _SeededProjectStore();
      final requests = <Map<String, Object?>>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: storage,
          workspaceStore: workspace,
          clientFactory: () => _FixtureClient(requests, []),
        ),
      );
      await tester.pumpAndSettle();
      final field = find.byKey(const ValueKey('composer-input'));
      final send = find.byKey(const ValueKey('send-stop'));
      await tester.enterText(field, '只有项目可以回答');
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(requests, isEmpty);
      expect(find.text('项目配置尚未加载，请稍后重试'), findsOneWidget);
      expect(
        tester.widget<prism.TextField>(field).controller!.text,
        '只有项目可以回答',
      );
      workspace.ready.complete(
        WorkspaceSnapshot(
          projects: [
            ChatProject(
              id: 'waiting-project',
              name: '等待项目',
              systemPrompt: '已验证项目指令',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(requests.single['system'], '已验证项目指令');
    },
  );
}

class _MemoryStore extends LocalStore {
  ChatSession? active;
  @override
  Future<String?> readApiKey() async => 'sk-project-fixture';
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: <ChatSession>[], activeId: null);
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    active = sessions.firstWhere((s) => s.id == activeId);
  }
}

class _FixtureClient extends DeepSeekClient {
  _FixtureClient(this.requests, this.uploaded);
  final List<Map<String, Object?>> requests;
  final List<String> uploaded;

  @override
  Future<Map<String, dynamic>> uploadFile({
    required String key,
    required String name,
    required Stream<List<int>> bytes,
    required int length,
    required bool image,
    Future<void>? abortTrigger,
  }) async {
    final payload = await bytes.expand((b) => b).toList();
    expect(utf8.decode(payload), 'text from $name');
    uploaded.add(name);
    return {
      'type': image ? 'image' : 'document',
      'source': {'type': 'file', 'file_id': 'fixture-id'},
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
    requests.add({
      'system': settings.system,
      'file': history.last.blocks.firstOrNull?['type'],
    });
    yield '项目答复';
    onStop?.call('end_turn');
    onComplete?.call([
      {'type': 'text', 'text': '项目答复'},
    ]);
  }
}

class _WorkspaceFixture extends WorkspaceStore {
  final fixture = WorkspaceSnapshot(
    projects: const [
      ChatProject(id: 'project-a', name: '实验项目', systemPrompt: '用项目专用格式'),
      ChatProject(id: 'project-b', name: '另一项目'),
    ],
    files: [
      for (final (id, name, owner) in [
        ('doc-a', 'project-note.txt', 'project-a'),
        ('doc-b', 'other-secret.txt', 'project-b'),
        ('doc-global', 'global-notes.txt', null),
      ])
        WorkspaceFile(
          id: id,
          name: name,
          projectId: owner,
          size: utf8.encode('text from $name').length,
          addedAt: DateTime(2026),
        ),
    ],
  );

  @override
  Future<WorkspaceSnapshot> read() async => fixture;

  @override
  Future<StagedWorkspaceFiles> stageFiles(
    Iterable<String> ids, {
    required String? projectId,
  }) async {
    expect(projectId, 'project-a');
    expect(ids, ['doc-a']);
    final name = fixture
        .filesFor(projectId)
        .firstWhere((file) => file.id == ids.single)
        .name;
    final bytes = Uint8List.fromList(utf8.encode('text from $name'));
    return _StagedFixture([
      PlatformFile(name: name, size: bytes.length, bytes: bytes),
    ]);
  }
}

class _StagedFixture implements StagedWorkspaceFiles {
  const _StagedFixture(this.files);
  @override
  final List<PlatformFile> files;
  @override
  Future<void> dispose() async {}
}

class _DelayedWorkspace extends WorkspaceStore {
  final ready = Completer<WorkspaceSnapshot>();
  @override
  Future<WorkspaceSnapshot> read() => ready.future;
}

class _SeededProjectStore extends _MemoryStore {
  final projectSession = ChatSession(
    id: 'ready-check',
    projectId: 'waiting-project',
  );
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async =>
      (sessions: [projectSession], activeId: projectSession.id);
}
