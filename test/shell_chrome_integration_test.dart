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
}
