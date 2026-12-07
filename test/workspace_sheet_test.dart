import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/workspace.dart';
import 'package:deepseek_glass/models/generation_overrides.dart';
import 'package:deepseek_glass/screens/workspace_sheet.dart';
import 'package:deepseek_glass/storage/workspace_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/l10n.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

class _Strings extends GlassLocalizationsDelegate {
  const _Strings();

  @override
  Future<UiLocalizations> load(Locale locale) =>
      SynchronousFuture(GlassLocalizations());
}

class _Store extends WorkspaceStore {
  _Store(this.snapshot);

  WorkspaceSnapshot snapshot;

  @override
  Future<WorkspaceSnapshot> read() async => snapshot;

  @override
  Future<ChatProject> saveProject({
    String? id,
    required String name,
    String systemPrompt = '',
    GenerationOverrides? overrides,
  }) async {
    final project = ChatProject(
      id: id ?? 'new-project',
      name: name,
      systemPrompt: systemPrompt,
      overrides:
          overrides ??
          snapshot.project(id)?.overrides ??
          const GenerationOverrides(),
    );
    snapshot = WorkspaceSnapshot(
      projects: [
        ...snapshot.projects.where((existing) => existing.id != project.id),
        project,
      ],
      files: snapshot.files,
    );
    return project;
  }

  @override
  Future<void> removeFile(String id, {required String? projectId}) async {
    snapshot = WorkspaceSnapshot(
      projects: snapshot.projects,
      files: snapshot.files
          .where((file) => file.id != id || file.projectId != projectId)
          .toList(),
    );
  }

  @override
  Future<WorkspaceFile> importFile(
    PlatformFile source, {
    String? projectId,
  }) async {
    final file = _file(
      'imported-${snapshot.files.length}',
      source.name,
      projectId: projectId,
    );
    snapshot = WorkspaceSnapshot(
      projects: snapshot.projects,
      files: [...snapshot.files, file],
    );
    return file;
  }
}

WorkspaceFile _file(String id, String name, {String? projectId}) =>
    WorkspaceFile(
      id: id,
      name: name,
      projectId: projectId,
      size: 1234,
      addedAt: DateTime.utc(2026, 12, 3),
    );

Widget _app(Future<void> Function(BuildContext) open) => prism.PrismApp(
  localizationsDelegates: const [_Strings()],
  builder: (context, child) {
    final media = MediaQuery.of(context);
    return prism.ViewScope(
      size: media.size,
      isMobile: media.size.width < 760,
      child: MediaQuery(
        data: media.copyWith(disableAnimations: true),
        child: child!,
      ),
    );
  },
  home: Builder(
    builder: (context) => Center(
      child: prism.FilledButton(
        onPressed: () => open(context),
        child: const Text('打开工作区'),
      ),
    ),
  ),
);

Future<void> _open(WidgetTester tester, Widget app) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(app);
  await tester.pumpAndSettle();
  await tester.tap(find.text('打开工作区'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('project name and prompt save before the workspace is selected', (
    tester,
  ) async {
    const initial = WorkspaceSnapshot();
    final store = _Store(initial);
    WorkspaceSelection? selection;
    WorkspaceSnapshot? published;
    await _open(
      tester,
      _app((context) async {
        selection = await showGlassWorkspaces(
          context,
          store: store,
          initial: initial,
          onChanged: (value) => published = value,
        );
      }),
    );
    await tester.tap(find.byKey(const ValueKey('workspace-add')));
    await tester.pumpAndSettle();
    final dragHandle = find.byKey(const ValueKey('project-editor-handle'));
    expect(dragHandle, findsOneWidget);
    expect(tester.getSize(dragHandle).width, 28);
    expect(tester.getCenter(dragHandle).dx, closeTo(195, 1));
    await tester.enterText(
      find.byKey(const ValueKey('workspace-project-name')),
      '信号处理',
    );
    await tester.enterText(
      find.byKey(const ValueKey('workspace-project-prompt')),
      '优先用具体例子解释。',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(published?.projects.single.systemPrompt, '优先用具体例子解释。');
    expect(selection, isNull);
    await tester.tap(find.text('信号处理'));
    await tester.pumpAndSettle();
    expect(selection?.projectId, 'new-project');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'library import refreshes its owner scope without exposing private files',
    (tester) async {
      final initial = WorkspaceSnapshot(
        projects: const [ChatProject(id: 'a', name: '甲')],
        files: [_file('local', '甲的资料.pdf', projectId: 'a')],
      );
      final store = _Store(initial);
      WorkspaceSnapshot? published;
      await _open(
        tester,
        _app((context) async {
          await prism.showFormSheet<WorkspaceSelection>(
            context: context,
            builder: (_) => WorkspacesSheet(
              store: store,
              initial: initial,
              showLibrary: true,
              onChanged: (value) => published = value,
              pickFiles: () async => [
                PlatformFile(name: '全局笔记.md', size: 2, bytes: Uint8List(2)),
              ],
            ),
          );
        }),
      );
      expect(find.text('全局资料'), findsOneWidget);
      expect(find.text('甲的资料.pdf'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('workspace-add')));
      await tester.pumpAndSettle();
      expect(find.text('全局笔记.md'), findsOneWidget);
      expect(published?.filesFor(null).single.name, '全局笔记.md');
      expect(
        published?.filesFor('a', includeGlobal: false).single.name,
        '甲的资料.pdf',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('project file manager only lists and removes its own files', (
    tester,
  ) async {
    final initial = WorkspaceSnapshot(
      projects: const [ChatProject(id: 'a', name: '甲')],
      files: [
        _file('global', '共享.pdf'),
        _file('a-file', '项目.pdf', projectId: 'a'),
      ],
    );
    final store = _Store(initial);
    await _open(
      tester,
      _app((context) async {
        await showGlassWorkspaces(context, store: store, initial: initial);
      }),
    );
    await tester.tap(find.byTooltip('管理项目'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('项目文件'));
    await tester.pumpAndSettle();
    expect(find.text('共享.pdf'), findsNothing);
    expect(find.text('项目.pdf'), findsOneWidget);
    await tester.tap(find.byTooltip('管理文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    expect(store.snapshot.files.single.id, 'global');
    expect(find.text('没有文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('composer picker shows global and current files only', (
    tester,
  ) async {
    final initial = WorkspaceSnapshot(
      projects: const [
        ChatProject(id: 'a', name: '甲'),
        ChatProject(id: 'b', name: '乙'),
      ],
      files: [
        _file('global', '共享资料.pdf'),
        _file('a-document', '信号笔记.pdf', projectId: 'a'),
        _file('b-document', '乙的资料.pdf', projectId: 'b'),
        _file('existing', '已引用.md', projectId: 'a'),
      ],
    );
    WorkspaceFile? chosen;
    await _open(
      tester,
      _app((context) async {
        chosen = await showWorkspaceFilePicker(
          context,
          snapshot: initial,
          projectId: 'a',
          excludedIds: const {'existing'},
        );
      }),
    );
    expect(find.text('共享资料.pdf'), findsOneWidget);
    expect(find.text('信号笔记.pdf'), findsOneWidget);
    expect(find.text('乙的资料.pdf'), findsNothing);
    expect(find.text('已引用.md'), findsNothing);
    await tester.enterText(find.byType(prism.TextField), '信号');
    await tester.pumpAndSettle();
    expect(find.text('共享资料.pdf'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(chosen?.id, 'a-document');
    expect(tester.takeException(), isNull);
  });
}
