import 'dart:convert';
import 'dart:typed_data';

import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/screens/history_sheet.dart';
import 'package:deepseek_glass/ui/attachment_preview.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

Widget _host(Widget body, {bool reduced = false}) => prism.PrismApp(
  theme: prism.ThemeData(
    colorScheme: prism.ColorScheme.fromSeed(seedColor: const Color(0xff496ae9)),
  ),
  localizationsDelegates: const [GlassLocalizationsDelegate()],
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
    child: prism.ViewScope(
      size: MediaQuery.sizeOf(context),
      isMobile: true,
      child: child!,
    ),
  ),
  home: body,
);

void _phone(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('history row releases its Prism spring after selection updates', (
    tester,
  ) async {
    _phone(tester);
    final first = ChatSession(id: 'first', name: '第一条');
    final second = ChatSession(id: 'second', name: '第二条');
    var active = first;

    Widget app({bool reduced = false}) => _host(
      prism.PrismScaffold(
        bar: const PreferredSize(
          preferredSize: Size.zero,
          child: SizedBox.shrink(),
        ),
        body: StatefulBuilder(
          builder: (context, setState) => HistorySheet(
            inline: true,
            sessions: [first, second],
            active: active,
            onSelect: (session) => setState(() => active = session),
            rename: (_) async {},
            remove: (_) async {},
          ),
        ),
      ),
      reduced: reduced,
    );

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey(('history-row', 'second')));
    final surface = tester.renderObject<RenderBox>(row);
    expect(prism.ElasticPress.liftOf(surface), 0);
    final hand = await tester.startGesture(tester.getCenter(row));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(prism.ElasticPress.liftOf(surface), greaterThan(.05));

    await hand.up();
    await tester.pump();
    expect(active, same(second));
    expect(tester.renderObject<RenderBox>(row), same(surface));
    expect(tester.widget<prism.PressSurface>(row).selected, isTrue);
    await tester.pumpAndSettle();
    expect(prism.ElasticPress.liftOf(surface), closeTo(0, .02));

    await tester.pumpWidget(app(reduced: true));
    await tester.pumpAndSettle();
    expect(
      find.ancestor(of: row, matching: find.byType(prism.ElasticPress)),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey(('history-row', 'first'))));
    await tester.pumpAndSettle();
    expect(active, same(first));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'attachment scroll still wins horizontal drag; remove stays separate',
    (tester) async {
      _phone(tester);
      final files = [
        for (var index = 0; index < 5; index++)
          PlatformFile(
            name: '详细的实验记录 $index.txt',
            bytes: Uint8List.fromList(utf8.encode('fixture')),
            size: 7,
          ),
      ];
      int? removed;
      await tester.pumpWidget(
        _host(
          Align(
            alignment: Alignment.topCenter,
            child: AttachmentStrip(
              items: [
                for (final file in files)
                  (name: file.name, draft: file, saved: null),
              ],
              onRemove: (index) => removed = index,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final first = find.byKey(ValueKey(('attachment-open', files.first.name)));
      final scroller = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      final drag = await tester.startGesture(tester.getCenter(first));
      await tester.pump(const Duration(milliseconds: 40));
      await drag.moveBy(const Offset(-175, 0));
      await tester.pump();
      await drag.moveBy(const Offset(-500, 0));
      await drag.up();
      await tester.pumpAndSettle();
      expect(scroller.position.pixels, greaterThan(0));
      expect(find.text('分享文件'), findsNothing);
      expect(removed, isNull);

      final remove = find.byTooltip('移除附件').hitTestable().last;
      expect(
        find.ancestor(of: remove, matching: find.byType(prism.ElasticPress)),
        findsOneWidget,
      );
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(removed, isNotNull);
      expect(find.text('分享文件'), findsNothing);

      final last = find.byKey(ValueKey(('attachment-open', files.last.name)));
      await tester.ensureVisible(last);
      await tester.pumpAndSettle();
      expect(last.hitTestable(), findsOneWidget);
      await tester.tap(last.hitTestable());
      await tester.pumpAndSettle();
      final close = find.byTooltip('关闭附件');
      final share = find.text('分享文件');
      for (final item in [close, share]) {
        expect(
          find.ancestor(of: item, matching: find.byType(prism.ElasticPress)),
          findsOneWidget,
        );
      }
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(share, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
