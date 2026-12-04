import 'package:deepseek_glass/main.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const pages = ValueKey('dock-content-edge');
  const composer = ValueKey('composer-input');
  const dock = ValueKey('native-chat-dock');

  Future<void> mount(WidgetTester tester, {bool reduced = false}) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: reduced);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
    await tester.pumpAndSettle();
  }

  Finder panel(int index) =>
      find.byKey(ValueKey('phone-workspace-page-$index'), skipOffstage: false);

  int selection(WidgetTester tester) =>
      tester.widget<prism.NavigationDock>(find.byKey(dock)).selectedIndex;

  testWidgets('pan follows the finger, then spring settles and updates Dock', (
    tester,
  ) async {
    await mount(tester);
    expect(selection(tester), 1);
    final start = tester.getTopLeft(panel(1)).dx;
    final drag = await tester.startGesture(const Offset(140, 300));
    await drag.moveBy(const Offset(35, 0));
    await drag.moveBy(const Offset(97, 0));
    await tester.pump();
    expect(tester.getTopLeft(panel(1)).dx, greaterThan(start + 45));
    expect(selection(tester), 1);
    await drag.up();
    await tester.pump();
    expect(selection(tester), 0);
    expect(tester.getTopLeft(panel(0)).dx, lessThan(start));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(panel(0)).dx, closeTo(start, .01));

    await tester.dragFrom(const Offset(320, 285), const Offset(-226, 0));
    await tester.pumpAndSettle();
    expect(selection(tester), 1);
    await tester.dragFrom(const Offset(320, 285), const Offset(-226, 0));
    await tester.pumpAndSettle();
    expect(selection(tester), 2);
    expect(find.byKey(const ValueKey('settings-scroll')), findsOneWidget);
    expect(find.byKey(pages), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('canceled or vertical drags leave the current tab unchanged', (
    tester,
  ) async {
    await mount(tester);
    final drag = await tester.startGesture(const Offset(160, 275));
    await drag.moveBy(const Offset(26, 0));
    await drag.moveBy(const Offset(36, 0));
    await tester.pump(const Duration(milliseconds: 160));
    await drag.up();
    await tester.pumpAndSettle();
    expect(selection(tester), 1);
    await tester.dragFrom(const Offset(175, 300), const Offset(12, 230));
    await tester.pumpAndSettle();
    expect(selection(tester), 1);
  });

  testWidgets('keyboard owns the workspace; swipe later preserves the draft', (
    tester,
  ) async {
    await mount(tester);
    await tester.enterText(find.byKey(composer), '还没发送的草稿');
    tester.view.viewInsets = const FakeViewPadding(bottom: 250);
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(300, 250), const Offset(-195, 0));
    await tester.pumpAndSettle();
    expect(find.byKey(composer), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(310, 290), const Offset(-205, 0));
    await tester.pumpAndSettle();
    expect(selection(tester), 2);
    await tester.dragFrom(const Offset(84, 288), const Offset(205, 0));
    await tester.pumpAndSettle();
    expect(selection(tester), 1);
    expect(
      tester.widget<prism.TextField>(find.byKey(composer)).controller?.text,
      '还没发送的草稿',
    );
  });

  testWidgets('reduce motion switches by swipe without a sliding frame', (
    tester,
  ) async {
    await mount(tester, reduced: true);
    final start = tester.getTopLeft(panel(1)).dx;
    final drag = await tester.startGesture(const Offset(250, 300));
    await drag.moveBy(const Offset(-30, 0));
    await drag.moveBy(const Offset(-135, 0));
    await tester.pump();
    expect(tester.getTopLeft(panel(1)).dx, start);
    await drag.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(panel(2)).dx, start);
    expect(find.byKey(const ValueKey('settings-scroll')), findsOneWidget);
  });
}
