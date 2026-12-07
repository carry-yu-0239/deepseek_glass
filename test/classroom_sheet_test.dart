import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/screens/classroom_sheet.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

Widget _harness(
  ValueNotifier<ClassroomViewState> state, {
  required Future<void> Function() start,
  required Future<void> Function() stop,
  required Future<void> Function() add,
  required Future<void> Function(String) remove,
  required void Function(ClassroomQuote) quote,
}) => prism.PrismApp(
  localizationsDelegates: const [GlassLocalizationsDelegate()],
  builder: (context, child) => prism.ViewScope(
    size: MediaQuery.sizeOf(context),
    isMobile: true,
    child: child ?? const SizedBox.shrink(),
  ),
  home: Builder(
    builder: (context) => prism.PrismScaffold(
      bar: const PreferredSize(
        preferredSize: Size.zero,
        child: SizedBox.shrink(),
      ),
      body: Center(
        child: prism.TextButton(
          onPressed: () => showClassroom(
            context,
            state: state,
            onStart: start,
            onStop: stop,
            onAddFiles: add,
            onRemoveFile: remove,
            onQuote: quote,
          ),
          child: const Text('打开课堂'),
        ),
      ),
    ),
  ),
);

void _mobile(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 780);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
}

void main() {
  testWidgets(
    'local index finds and quotes the original passage without a remote task',
    (tester) async {
      _mobile(tester);
      final moment = DateTime(2026, 12, 7, 15, 5);
      final first = ClassroomSnippet(id: 'C1', at: moment, text: '「两段锁协议」介绍');
      final later = ClassroomSnippet(
        id: 'C2',
        at: moment.add(const Duration(minutes: 6)),
        text: 'MVCC 原文',
      );
      final documents = [
        ClassroomFile(
          id: 'D1',
          title: '概念.pdf',
          snippets: [
            ClassroomSnippet(
              id: 'D1.1',
              at: moment,
              text: '课程术语「数据隔离」',
              displayLabel: '[D1.1] · 第 1 页',
            ),
          ],
        ),
      ];
      final snapshot = ClassroomViewState(
        phase: ClassroomPhase.paused,
        snippets: [first, later],
        files: documents,
      );
      expect(
        classroomIndex(snapshot, terms: true).map((item) => item.label),
        containsAll(['MVCC', '两段锁协议', '数据隔离']),
      );
      expect(classroomIndex(snapshot, query: '15:11').single.source.id, 'C2');
      final state = ValueNotifier(snapshot);
      addTearDown(state.dispose);
      ClassroomQuote? quote;
      Future<void> noAction() async =>
          fail('Local navigation must not start external work');
      await tester.pumpWidget(
        _harness(
          state,
          start: noAction,
          stop: noAction,
          add: noAction,
          remove: (_) => noAction(),
          quote: (item) => quote = item,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开课堂'));
      await tester.pumpAndSettle();
      final open = find.byKey(const ValueKey('open-classroom-index'));
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pumpAndSettle();
      final edit = find.descendant(
        of: find.byType(prism.SearchField),
        matching: find.byType(EditableText),
      );
      await tester.enterText(edit, '数据隔离');
      await tester.pump(const Duration(milliseconds: 260));
      await tester.pumpAndSettle();
      final result = find.byKey(
        const ValueKey(('classroom-nav', 'D1.1', '[D1.1] · 第 1 页')),
      );
      await tester.tap(result);
      await tester.pumpAndSettle();
      expect(find.text('原文 · D1.1'), findsOneWidget);
      final reference = find.byKey(const ValueKey('classroom-quote-D1.1'));
      await tester.tap(reference);
      await tester.pumpAndSettle();
      expect(quote?.snippetId, 'D1.1');
      expect(quote?.text, '课程术语「数据隔离」');
    },
  );

  testWidgets(
    'confirms before capture and keeps stop and file actions accessible',
    (tester) async {
      _mobile(tester);
      final state = ValueNotifier(const ClassroomViewState());
      addTearDown(state.dispose);
      const file = ClassroomFile(id: 'file-1', title: '课件.pdf', detail: 'PDF');
      var starts = 0, stops = 0, adds = 0, removes = 0;
      await tester.pumpWidget(
        _harness(
          state,
          start: () async {
            starts++;
            state.value = const ClassroomViewState(
              phase: ClassroomPhase.recording,
            );
          },
          stop: () async {
            stops++;
            state.value = const ClassroomViewState(
              phase: ClassroomPhase.paused,
            );
          },
          add: () async {
            adds++;
            state.value = const ClassroomViewState(
              phase: ClassroomPhase.recording,
              files: [file],
            );
          },
          remove: (id) async {
            expect(id, file.id);
            removes++;
            state.value = const ClassroomViewState(
              phase: ClassroomPhase.recording,
            );
          },
          quote: (_) => fail('should not quote during file operations'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开课堂'));
      await tester.pumpAndSettle();
      expect(find.text('音频片段将发送至 DeepSeek 进行转写。'), findsOneWidget);
      expect(starts, 0);
      await tester.tap(find.byKey(const ValueKey('classroom-start')));
      await tester.pumpAndSettle();
      expect(starts, 1);
      expect(find.text('正在转写'), findsOneWidget);
      expect(find.text('音频片段将发送至 DeepSeek 进行转写。'), findsNothing);

      await tester.tap(find.text('课堂资料'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加文件'));
      await tester.pumpAndSettle();
      expect(adds, 1);
      expect(find.text('课件.pdf'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('classroom-remove-file-1')));
      await tester.pumpAndSettle();
      expect(removes, 1);
      expect(find.text('课件.pdf'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('classroom-stop')));
      await tester.pumpAndSettle();
      expect(stops, 1);
      expect(find.text('继续转写'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('quotes the exact selected span with its originating snippet', (
    tester,
  ) async {
    _mobile(tester);
    final at = DateTime(2026, 12, 5, 10, 7, 2);
    final state = ValueNotifier(
      ClassroomViewState(
        phase: ClassroomPhase.paused,
        snippets: [
          ClassroomSnippet(id: 'example', at: at, text: 'alpha beta gamma'),
        ],
      ),
    );
    addTearDown(state.dispose);
    ClassroomQuote? captured;
    Future<void> noop() async {}
    await tester.pumpWidget(
      _harness(
        state,
        start: noop,
        stop: noop,
        add: noop,
        remove: (_) => noop(),
        quote: (value) => captured = value,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开课堂'));
    await tester.pumpAndSettle();

    final selection = find.descendant(
      of: find.byKey(const ValueKey('classroom-text-example')),
      matching: find.byType(EditableText),
    );
    final editable = tester.state<EditableTextState>(selection);
    editable.widget.focusNode.requestFocus();
    await tester.pump();
    editable.userUpdateTextEditingValue(
      editable.textEditingValue.copyWith(
        selection: const TextSelection(baseOffset: 6, extentOffset: 10),
      ),
      SelectionChangedCause.longPress,
    );
    editable.showToolbar();
    await tester.pumpAndSettle();
    final quote = find.byKey(const ValueKey('classroom-quote-selection'));
    expect(quote, findsOneWidget);
    await tester.tap(quote);
    await tester.pumpAndSettle();

    expect(captured?.snippetId, 'example');
    expect(captured?.at, at);
    expect(captured?.text, 'beta');
    expect(find.text('课堂'), findsOneWidget);
    expect(captured?.start, 6);
    expect(captured?.end, 10);
    await tester.tap(find.byKey(const ValueKey('classroom-use-quotes')));
    await tester.pumpAndSettle();
    expect(find.text('课堂'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'inspects a file by citation and quotes without exposing remove',
    (tester) async {
      _mobile(tester);
      final at = DateTime(2026, 12, 5);
      final state = ValueNotifier(
        ClassroomViewState(
          phase: ClassroomPhase.recording,
          files: [
            ClassroomFile(
              id: 'paper',
              title: '论文.pdf',
              snippets: [
                ClassroomSnippet(
                  id: 'paper-1',
                  at: at,
                  text: '第一部分',
                  displayLabel: '[D1.1]',
                ),
                ClassroomSnippet(
                  id: 'paper-2',
                  at: at,
                  text: '可核对的第二段',
                  displayLabel: '[D1.2]',
                ),
              ],
            ),
          ],
        ),
      );
      addTearDown(state.dispose);
      ClassroomQuote? captured;
      Future<void> noop() async {}
      await tester.pumpWidget(
        _harness(
          state,
          start: noop,
          stop: noop,
          add: noop,
          remove: (_) async => fail('inspecting a file must not remove it'),
          quote: (value) => captured = value,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开课堂'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('课堂资料'));
      await tester.pumpAndSettle();
      final file = find.byKey(const ValueKey('classroom-inspect-paper'));
      final back = find.byKey(const ValueKey('classroom-inspector-back'));
      await tester.tap(file);
      await tester.pumpAndSettle();
      expect(find.text('[D1.2]'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('classroom-remove-paper')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('classroom-stop')), findsOneWidget);

      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(file, findsOneWidget);
      expect(find.text('[D1.2]'), findsNothing);
      await tester.tap(file);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('classroom-quote-paper-2')));
      await tester.pumpAndSettle();
      expect(captured?.snippetId, 'paper-2');
      expect(captured?.text, '可核对的第二段');
      expect(find.text('[D1.2]'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('classroom-use-quotes')));
      await tester.pumpAndSettle();
      expect(find.text('打开课堂'), findsOneWidget);
      expect(find.text('[D1.2]'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
