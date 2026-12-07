import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'history recovery reads a healthy conversation and never overwrites damaged slots',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final seed = LocalStore();
      await seed.saveSessions([
        ChatSession(
          id: 'bad',
          messages: [ChatMessage(role: 'user', content: '旧数据')],
        ),
        ChatSession(
          id: 'good',
          messages: [ChatMessage(role: 'user', content: '完好会话')],
        ),
      ], 'bad');
      final prefs = await SharedPreferences.getInstance();
      final slot = prefs.getKeys().firstWhere(
        (k) => k.startsWith('glassseek_sessions_v3_record_'),
      );
      final original = prefs.getString(slot)!;
      await prefs.setString(slot, 'not a decryptable record');
      final manifest = prefs.getString('glassseek_sessions_v3_manifest');

      await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
      await tester.pumpAndSettle();
      expect(find.text('完好会话'), findsWidgets);
      expect(
        find.byKey(const ValueKey('history-recovery-banner')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('composer-input')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('retry-history-recovery')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('history-recovery-banner')),
        findsOneWidget,
      );
      expect(prefs.getString(slot), 'not a decryptable record');
      expect(prefs.getString('glassseek_sessions_v3_manifest'), manifest);

      await prefs.setString(slot, original);
      await tester.tap(find.byKey(const ValueKey('retry-history-recovery')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('history-recovery-banner')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('composer-input')), findsOneWidget);
      expect(find.text('旧数据'), findsWidgets);
    },
  );
}
