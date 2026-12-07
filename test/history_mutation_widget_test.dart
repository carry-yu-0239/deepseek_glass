import 'dart:async';

import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/glass_controls.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'failed archive leaves the active conversation intact and reports failure',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _HeldStore();
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, store: store),
      );
      await tester.pumpAndSettle();

      Future<void> archive() async {
        final menu = tester
            .widgetList<GlassActionMenu>(find.byType(GlassActionMenu))
            .singleWhere(
              (item) => item.buttonKey == const ValueKey('chat-options-one'),
            );
        menu.items.singleWhere((item) => item.label == '归档').onPressed!();
        await tester.pump();
      }

      store.failNext = true;
      await archive();
      expect(store.active.archived, isFalse);
      expect(
        find.byKey(const ValueKey(('chat-scroll', 'one'))),
        findsOneWidget,
      );
      expect(store.requestedArchive, isTrue);
      store.pending!.completeError(StateError('fixture disk failure'));
      await tester.pumpAndSettle();
      expect(store.active.archived, isFalse);
      expect(
        find.byKey(const ValueKey(('chat-scroll', 'one'))),
        findsOneWidget,
      );
      expect(find.text('无法保存对话'), findsOneWidget);

      await archive();
      await tester.pumpAndSettle();
      expect(store.active.archived, isTrue);
      expect(
        find.byKey(const ValueKey(('chat-scroll', 'two'))),
        findsOneWidget,
      );
      expect(store.writtenActive, 'two');
    },
  );
}

class _HeldStore extends LocalStore {
  final active = ChatSession(
    id: 'one',
    name: '第一条',
    messages: [ChatMessage(role: 'user', content: '保留这条')],
  );
  final other = ChatSession(
    id: 'two',
    name: '第二条',
    messages: [ChatMessage(role: 'user', content: '另一条')],
  );
  bool failNext = false;
  bool? requestedArchive;
  String? writtenActive;
  Completer<void>? pending;

  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: [active, other], activeId: active.id);

  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    requestedArchive = sessions.firstWhere((s) => s.id == active.id).archived;
    writtenActive = activeId;
    if (failNext) {
      failNext = false;
      pending = Completer<void>();
      await pending!.future;
    }
  }
}
