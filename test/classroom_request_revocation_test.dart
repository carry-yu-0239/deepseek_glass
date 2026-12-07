import 'dart:async';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/classroom.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/reply_failure.dart';
import 'package:deepseek_glass/screens/classroom_sheet.dart';
import 'package:deepseek_glass/storage/classroom_store.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('removing classroom evidence stops its in-flight request', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 850);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final history = _Store();
    final classroom = _Classroom();
    final wire = _Client();
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        store: history,
        classroomStore: classroom,
        clientFactory: () => wire,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('composer-input')),
      '同步总线的公共时钟有什么作用？',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('send-stop')));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(wire.started, isTrue);
    expect(history.chat.messages.last.requestEvidence?.classroom?.citations, {
      'D1.1',
    });

    await tester.tap(find.text('课堂'));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    final sheet = tester.widget<ClassroomSheet>(find.byType(ClassroomSheet));
    await sheet.onRemoveFile('D1');
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(wire.cancelled, isTrue);
    expect(history.chat.messages.last.stopReason, 'scope_revoked');
    expect(
      history.chat.messages.last.failure?.kind,
      ReplyFailureKind.scopeChanged,
    );
    expect(history.chat.messages.last.canContinue, isFalse);
  });
}

class _Store extends LocalStore {
  ChatSession chat = ChatSession(id: 'class', classroomMode: true);
  @override
  Future<String?> readApiKey() async => 'fixture';
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async =>
      (sessions: [ChatSession.fromJson(chat.toJson())], activeId: chat.id);
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    chat = ChatSession.fromJson(sessions.single.toJson());
  }
}

class _Classroom extends ClassroomStore {
  var removed = false;
  @override
  Future<ClassroomSnapshot> read(String id) async => ClassroomSnapshot(
    nextDocument: 2,
    documents: [
      if (!removed)
        ClassroomDocument(
          id: 'D1',
          name: '同步总线资料',
          addedAt: DateTime.utc(2026, 12, 5),
          chunks: const ['同步总线依赖公共时钟定义操作时间。'],
        ),
    ],
  );
  @override
  Future<ClassroomSnapshot> removeDocument(
    String classroomId,
    String id,
  ) async {
    removed = true;
    return read(classroomId);
  }
}

class _Client extends DeepSeekClient {
  var started = false, cancelled = false;
  @override
  Stream<String> streamReply({
    required String apiKey,
    required List<ChatMessage> history,
    required bool thinking,
    required bool webSearch,
    GenerationSettings settings = const GenerationSettings(),
    ChatMessage? prefix,
    Future<void>? abortTrigger,
    void Function(List<Map<String, dynamic>> blocks)? onComplete,
    void Function(List<Map<String, dynamic>> blocks)? onProgress,
    void Function(String? reason)? onStop,
  }) async* {
    started = true;
    await abortTrigger;
    cancelled = true;
  }
}
