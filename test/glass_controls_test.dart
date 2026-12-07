import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/screens/history_sheet.dart';
import 'package:deepseek_glass/ui/glass_controls.dart';
import 'package:deepseek_glass/ui/prism_motion.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

class _MotionStore extends LocalStore {
  final session = ChatSession(
    id: 'motion-fixture',
    name: '植物观察',
    messages: [ChatMessage(role: 'user', content: '记录一片叶子')],
  );
  @override
  Future<String?> readApiKey() async => null;
  @override
  Future<GenerationSettings> readGenerationSettings() async =>
      const GenerationSettings();
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: [session], activeId: session.id);
  @override
  Future<void> saveSessions(
    List<ChatSession> sessions,
    String activeId,
  ) async {}
}

void main() {
  void phone(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('undo restores history without committing a pending deletion', (
    tester,
  ) async {
    phone(tester);
    final store = _MotionStore();
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null, store: store));
    await tester.pumpAndSettle();
    final dock = find.byKey(const ValueKey('native-chat-dock'));
    await tester.tap(
      find.descendant(of: dock, matching: find.text('历史')).first,
    );
    await tester.pumpAndSettle();
    final menu = tester
        .widgetList<GlassActionMenu>(find.byType(GlassActionMenu))
        .singleWhere(
          (item) =>
              item.buttonKey == const ValueKey('chat-options-motion-fixture'),
        );
    menu.items.singleWhere((item) => item.label == '删除').onPressed!();
    await tester.pumpAndSettle();
    final confirm = find.descendant(
      of: find.byType(ConfirmDelete),
      matching: find.text('删除'),
    );
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    final undo = find.byKey(const ValueKey('undo-history-deletion'));
    expect(undo, findsOneWidget);
    expect(
      find.byKey(const ValueKey('chat-options-motion-fixture')),
      findsNothing,
    );
    await tester.tap(undo);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    expect(
      find.byKey(const ValueKey('chat-options-motion-fixture')),
      findsOneWidget,
    );
    expect(find.text('植物观察'), findsOneWidget);
    expect(undo, findsNothing);
  });

  testWidgets(
    'native dock supports tap and drag without losing the composer draft',
    (tester) async {
      phone(tester);
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, store: _MotionStore()),
      );
      await tester.pumpAndSettle();
      final dock = find.byKey(const ValueKey('native-chat-dock'));
      final composer = find.byKey(const ValueKey('composer-input'));
      final chats = find.descendant(of: dock, matching: find.text('对话')).first;
      final history = find
          .descendant(of: dock, matching: find.text('历史'))
          .first;
      expect(dock, findsOneWidget);
      await tester.enterText(composer, '保留草稿');
      await tester.tap(history);
      await tester.pumpAndSettle();
      expect(tester.widget<prism.NavigationDock>(dock).selectedIndex, 0);
      expect(find.text('植物观察'), findsOneWidget);
      final start = tester.getCenter(history);
      final finish = tester.getCenter(chats);
      final drag = await tester.startGesture(start);
      await drag.moveTo(start + (finish - start) * .52);
      await tester.pump(const Duration(milliseconds: 90));
      await drag.moveTo(finish);
      await drag.up();
      await tester.pumpAndSettle();
      expect(tester.widget<prism.NavigationDock>(dock).selectedIndex, 1);
      expect(tester.widget<prism.TextField>(composer).controller!.text, '保留草稿');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'header and conversation actions use anchored menus; pin persists',
    (tester) async {
      phone(tester);
      final store = _MotionStore();
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, store: store),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-more')));
      await tester.pumpAndSettle();
      expect(find.byType(prism.PopupMenu), findsOneWidget);
      expect(find.text('外观'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      final dock = find.byKey(const ValueKey('native-chat-dock'));
      await tester.tap(
        find.descendant(of: dock, matching: find.text('历史')).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('chat-options-motion-fixture')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(prism.PopupMenu), findsOneWidget);
      await tester.tap(find.text('置顶'));
      await tester.pumpAndSettle();
      expect(store.session.pinned, isTrue);
      expect(find.byType(prism.PopupMenu), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'system reduced-motion keeps controls usable without dock springs or popup morph',
    (tester) async {
      phone(tester);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, store: _MotionStore()),
      );
      await tester.pumpAndSettle();
      expect(find.byType(prism.NavigationDock), findsNothing);
      expect(find.byType(prism.ElasticPress), findsNothing);
      await tester.tap(find.text('历史'));
      await tester.pumpAndSettle();
      expect(find.text('植物观察'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('chat-more')));
      await tester.pumpAndSettle();
      expect(find.byType(prism.PopupMenu), findsNothing);
      expect(find.text('余额与用量'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact phone hides the dock for the keyboard and does not overflow',
    (tester) async {
      phone(tester);
      tester.view.physicalSize = const Size(320, 720);
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, store: _MotionStore()),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('native-chat-dock')), findsOneWidget);
      final composer = find.byKey(const ValueKey('composer-input'));
      await tester.enterText(composer, '编辑中');
      addTearDown(tester.view.resetViewInsets);
      tester.view.viewInsets = const FakeViewPadding(bottom: 265);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('native-chat-dock')), findsNothing);
      expect(tester.widget<prism.TextField>(composer).controller!.text, '编辑中');
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('native-chat-dock')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('pointer cancel does not activate an elastic action', (
    tester,
  ) async {
    var hits = 0;
    await tester.pumpWidget(
      prism.PrismApp(
        liquidGlass: null,
        home: Center(
          child: GlassIconAction(
            buttonKey: const ValueKey('fixture'),
            tooltip: '测试',
            icon: const GlyphIcon(ChatGlyphs.chat),
            onPressed: () => hits++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final button = find.byKey(const ValueKey('fixture'));
    final gesture = await tester.startGesture(tester.getCenter(button));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(hits, 0);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(hits, 1);
  });
}
