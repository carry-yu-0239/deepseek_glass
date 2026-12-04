import 'dart:async';

import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/workspace.dart';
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

const _workspace = WorkspaceSnapshot(
  projects: [ChatProject(id: 'signal', name: '信号处理')],
);

class _WorkspaceStore extends WorkspaceStore {
  @override
  Future<WorkspaceSnapshot> read() async => _workspace;
}

Future<void> _openWorkspace(
  WidgetTester tester, {
  bool reduced = false,
  Future<List<PlatformFile>> Function()? pickFiles,
  ValueChanged<WorkspaceSelection?>? onClose,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    prism.PrismApp(
      localizationsDelegates: const [_Strings()],
      builder: (context, child) => prism.ViewScope(
        size: MediaQuery.sizeOf(context),
        isMobile: true,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
          child: child!,
        ),
      ),
      home: Builder(
        builder: (context) => Center(
          child: prism.TextButton(
            onPressed: () async {
              final result = await prism.showFormSheet<WorkspaceSelection>(
                context: context,
                builder: (_) => WorkspacesSheet(
                  store: _WorkspaceStore(),
                  initial: _workspace,
                  pickFiles: pickFiles,
                ),
              );
              onClose?.call(result);
            },
            child: const Text('打开工作区'),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('打开工作区'));
  await tester.pumpAndSettle();
}

Finder _segmentControl() =>
    find.byWidgetPredicate((widget) => widget is prism.SegmentedControl);

Finder _workspaceRow(String key) => find
    .descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(prism.PressSurface),
    )
    .first;

void main() {
  testWidgets('workspace selection glides with Prism rather than snapping', (
    tester,
  ) async {
    await _openWorkspace(tester);
    final indicator = find.descendant(
      of: _segmentControl(),
      matching: find.byType(FractionallySizedBox),
    );
    final start = tester.getCenter(indicator).dx;
    await tester.tap(find.text('资料库'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 85));
    final during = tester.getCenter(indicator).dx;
    await tester.pumpAndSettle();
    final end = tester.getCenter(indicator).dx;

    expect(during, greaterThan(start));
    expect(during, lessThan(end));
    expect(end - start, greaterThan(100));
    expect(find.text('全局资料'), findsOneWidget);
  });

  testWidgets(
    'workspace row grows on hold, settles on cancel, selects on tap',
    (tester) async {
      WorkspaceSelection? selection;
      await _openWorkspace(tester, onClose: (value) => selection = value);
      final row = _workspaceRow('workspace-project-signal');

      double lift() =>
          prism.ElasticPress.liftOf(tester.renderObject<RenderBox>(row));

      final gesture = await tester.startGesture(tester.getCenter(row));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(lift(), greaterThan(.25));
      expect(selection, isNull);

      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(lift(), closeTo(0, .005));
      expect(selection, isNull);

      await tester.tap(find.text('信号处理'));
      await tester.pumpAndSettle();
      expect(selection?.projectId, 'signal');
    },
  );

  testWidgets(
    'reduced motion keeps selector and row operable without springs',
    (tester) async {
      await _openWorkspace(tester, reduced: true);
      expect(_segmentControl(), findsNothing);
      expect(
        find.ancestor(
          of: _workspaceRow('workspace-general'),
          matching: find.byType(prism.ElasticPress),
        ),
        findsNothing,
      );
      await tester.tap(find.text('资料库'));
      await tester.pumpAndSettle();
      expect(find.text('全局资料'), findsOneWidget);
    },
  );

  testWidgets('project editor keeps the save spring off for an empty form', (
    tester,
  ) async {
    await _openWorkspace(tester);
    await tester.tap(find.byKey(const ValueKey('workspace-add')));
    await tester.pumpAndSettle();

    Finder saveSpring() => find
        .ancestor(
          of: find.text('保存'),
          matching: find.byType(prism.ElasticPress),
        )
        .first;
    expect(tester.widget<prism.ElasticPress>(saveSpring()).enabled, isFalse);

    await tester.enterText(
      find.byKey(const ValueKey('workspace-project-name')),
      '阅读',
    );
    await tester.pumpAndSettle();
    expect(tester.widget<prism.ElasticPress>(saveSpring()).enabled, isTrue);
  });

  testWidgets('workspace tabs and import action disable during file picking', (
    tester,
  ) async {
    final pending = Completer<List<PlatformFile>>();
    await _openWorkspace(tester, pickFiles: () => pending.future);
    await tester.tap(find.text('资料库'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workspace-add')));
    await tester.pump();

    expect(_segmentControl(), findsNothing);
    final projects = find.ancestor(
      of: find.text('项目'),
      matching: find.byType(prism.PressSurface),
    );
    expect(tester.widget<prism.PressSurface>(projects).onPressed, isNull);
    expect(find.text('全局资料'), findsOneWidget);

    pending.complete([]);
    await tester.pumpAndSettle();
    expect(_segmentControl(), findsOneWidget);
  });
}
