import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/screens/appearance_sheet.dart';
import 'package:deepseek_glass/screens/history_sheet.dart';
import 'package:deepseek_glass/screens/settings_sheet.dart';
import 'package:deepseek_glass/screens/usage_sheet.dart';
import 'package:deepseek_glass/storage/local_store.dart';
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

  Future<void> openApp(WidgetTester tester, {bool wide = false}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = wide
        ? const Size(1100, 800)
        : const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
    await tester.pumpAndSettle();
  }

  Future<void> selectTab(WidgetTester tester, String label) async {
    final dock = find.byKey(const ValueKey('native-chat-dock'));
    await tester.tap(
      find.descendant(of: dock, matching: find.text(label)).first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('phone history and settings use only the navigation title', (
    tester,
  ) async {
    await openApp(tester);
    await selectTab(tester, '历史');
    expect(find.text('对话历史'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(HistorySheet),
        matching: find.text('对话历史'),
      ),
      findsNothing,
    );
    expect(find.byType(prism.SearchField), findsWidgets);

    await selectTab(tester, '设置');
    expect(
      find.descendant(
        of: find.byType(SettingsSheet),
        matching: find.text('设置'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(SettingsSheet),
        matching: find.text('保存'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide history and standalone settings retain their own titles', (
    tester,
  ) async {
    await openApp(tester, wide: true);
    expect(
      find.descendant(
        of: find.byType(HistorySheet),
        matching: find.text('对话历史'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('settings')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(SettingsSheet),
        matching: find.text('设置'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile appearance handle stays as narrow as the usage handle', (
    tester,
  ) async {
    await openApp(tester);
    await selectTab(tester, '设置');
    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();
    final appearance = find.byType(GlassAppearanceSheet);
    final handle = find.descendant(
      of: appearance,
      matching: find.byType(prism.SheetDragHandle),
    );
    final measured = tester.getSize(handle);
    expect(measured.width, 28);
    expect(
      tester.getCenter(handle).dx,
      closeTo(tester.getCenter(appearance).dx, .01),
    );
    await tester.tap(find.byKey(const ValueKey('close-appearance')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('余额与用量'));
    await tester.pumpAndSettle();
    final usage = find.byType(UsageSheet);
    final usageHandle = find.descendant(
      of: usage,
      matching: find.byType(prism.SheetDragHandle),
    );
    expect(tester.getSize(usageHandle), measured);
    expect(tester.takeException(), isNull);
  });

  testWidgets('prediction switch is opt-in and persists through Save', (
    tester,
  ) async {
    await openApp(tester);
    await selectTab(tester, '设置');
    final toggle = find.byWidgetPredicate(
      (widget) => widget is prism.Switch && widget.semanticLabel == '提示词预测',
    );
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<prism.Switch>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<prism.Switch>(toggle).value, isFalse);
    await tester.tap(find.text('启用预测'));
    await tester.pumpAndSettle();
    expect(tester.widget<prism.Switch>(toggle).value, isTrue);
    expect((await LocalStore().readGenerationSettings()).predictions, isFalse);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect((await LocalStore().readGenerationSettings()).predictions, isTrue);
    expect(tester.takeException(), isNull);
  });
}
