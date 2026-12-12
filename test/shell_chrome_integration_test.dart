import 'package:deepseek_glass/main.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'responsive chrome keeps tab intent and platform Back keeps draft',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final composer = find.byKey(const ValueKey('composer-input'));
      final dock = find.byKey(const ValueKey('native-chat-dock'));
      final sidebar = find.byKey(const ValueKey('tablet-history-pane'));
      int tab() => tester.widget<prism.NavigationDock>(dock).selectedIndex;

      await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
      await tester.pumpAndSettle();
      final initial = tester.widget<prism.TextField>(composer);
      final draft = initial.controller!;
      await tester.enterText(composer, '还没发送');
      await tester.pumpAndSettle();

      await tester.dragFrom(const Offset(80, 290), const Offset(210, 0));
      await tester.pumpAndSettle();
      expect(tab(), 0);
      expect(composer, findsNothing);

      tester.view.physicalSize = const Size(1024, 768);
      await tester.pumpAndSettle();
      expect(sidebar, findsOneWidget);
      expect(dock, findsNothing);
      expect(tester.widget<prism.TextField>(composer).controller, same(draft));

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(sidebar, findsNothing);
      expect(composer, findsNothing);
      expect(tab(), 0);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tab(), 1);
      final restored = tester.widget<prism.TextField>(composer);
      expect(restored.controller, same(draft));
      expect(restored.controller!.text, '还没发送');
      expect(restored.focusNode!.hasFocus, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('history reflows without losing search on rotation', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(640, 320);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
    await tester.pumpAndSettle();
    await tester.tap(find.text('历史'));
    await tester.pumpAndSettle();
    final search = find.byType(prism.SearchField);
    expect(
      tester.getCenter(search).dy,
      closeTo(tester.getCenter(find.text('收藏')).dy, 2),
    );
    final editor = find.descendant(
      of: search,
      matching: find.byType(EditableText),
    );
    await tester.enterText(editor, '不存在');
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(360, 740);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(search).dy,
      lessThan(tester.getTopLeft(find.text('收藏')).dy),
    );
    expect(tester.widget<EditableText>(editor).controller.text, '不存在');
    expect(find.text('没有匹配的对话'), findsOneWidget);
  });

  testWidgets(
    'keyboard leaves the send control and multiline field reachable',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(640, 320);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('composer-input'));
      await tester.enterText(input, '多行草稿\n' * 14);
      tester.view.viewInsets = const FakeViewPadding(bottom: 155);
      await tester.pumpAndSettle();
      expect(find.byType(prism.NavigationDock), findsNothing);
      for (final control in [input, find.byKey(const ValueKey('send-stop'))]) {
        expect(tester.getBottomLeft(control).dy, lessThan(165));
        expect(
          tester.getCenter(control).dy,
          greaterThan(tester.getBottomLeft(find.byType(prism.AppBar)).dy),
        );
      }
      expect(tester.takeException(), isNull);
    },
  );
}
