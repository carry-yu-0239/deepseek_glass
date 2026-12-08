import 'dart:async';
import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/reply_failure.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _composer = ValueKey('composer-input');
const _sendStop = ValueKey('send-stop');

enum _DuringSave { release, stop, revokeCredential, fail }

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  required String Function() reason,
}) async {
  for (var i = 0; i < 40 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 3)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: reason());
}

void main() {
  for (final scenario in _DuringSave.values) {
    testWidgets(
      switch (scenario) {
        _DuringSave.release =>
          'durable pending snapshot precedes provider dispatch',
        _DuringSave.stop => 'stop during pending save never dispatches',
        _DuringSave.revokeCredential =>
          'clearing the credential during pending save revokes the sealed turn',
        _DuringSave.fail => 'failed pending save never dispatches',
      },
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1100, 850);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final events = <String>[];
        final history = _HeldPendingStore(events);
        final wire = <({String path, Map<String, dynamic> body})>[];
        await tester.pumpWidget(
          buildGlassSeekApp(
            liquidGlass: null,
            store: history,
            clientFactory: () => DeepSeekClient(
              client: MockClient.streaming((request, stream) async {
                events.add('http-dispatch');
                wire.add((
                  path: request.url.path,
                  body:
                      jsonDecode(await stream.bytesToString())
                          as Map<String, dynamic>,
                ));
                return http.StreamedResponse(
                  Stream.fromIterable([
                    for (final frame in [
                      {
                        'type': 'content_block_start',
                        'index': 0,
                        'content_block': {'type': 'text', 'text': '回答'},
                      },
                      {'type': 'content_block_stop', 'index': 0},
                      {
                        'type': 'message_delta',
                        'delta': {'stop_reason': 'end_turn'},
                      },
                      {'type': 'message_stop'},
                    ])
                      utf8.encode('data: ${jsonEncode(frame)}\n\n'),
                  ]),
                  200,
                  headers: {'content-type': 'text/event-stream'},
                );
              }),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(_composer), '必须先保存的问题');
        await tester.tap(find.byKey(_sendStop));
        await _pumpUntil(
          tester,
          () => history.pending != null,
          reason: () =>
              'the pending assistant must be staged in local history: $events',
        );
        final pending = history.pending!;
        expect(pending['role'], 'assistant');
        expect(pending['status'], 'pending');
        expect(pending['content'], isEmpty);
        expect(history.savedMessages('send-owner'), isEmpty);
        final restarted = ChatMessage.fromJson(pending);
        expect(restarted.status, MessageStatus.interrupted);
        expect(restarted.stopReason, 'process_restarted');
        expect(events, ['pending-save-start']);
        expect(wire, isEmpty);

        await tester.pump(const Duration(milliseconds: 180));
        switch (scenario) {
          case _DuringSave.release:
            await tester.pump(const Duration(milliseconds: 100));
          case _DuringSave.stop:
            await tester.tap(find.byKey(_sendStop));
            await tester.pump();
          case _DuringSave.revokeCredential:
            await tester.tap(find.byKey(const ValueKey('settings')));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 600));
            await tester.enterText(find.byKey(const ValueKey('api-key')), '');
            await tester.pump();
            await tester.tap(find.byKey(const ValueKey('settings-save')));
            await _pumpUntil(
              tester,
              () => events.contains('credential-cleared'),
              reason: () =>
                  'settings must retire the current credential: $events',
            );
            await tester.pump(const Duration(milliseconds: 600));
            expect(events, ['pending-save-start', 'credential-cleared']);
          case _DuringSave.fail:
            break;
        }
        expect(wire, isEmpty);
        if (scenario == _DuringSave.fail) {
          history.commitPending.completeError(
            StateError('fixture storage failure'),
          );
        } else {
          history.commitPending.complete();
        }

        final expectedStatus = switch (scenario) {
          _DuringSave.release => 'completed',
          _DuringSave.stop || _DuringSave.revokeCredential => 'interrupted',
          _DuringSave.fail => 'failed',
        };
        await _pumpUntil(
          tester,
          () =>
              history.savedMessages('send-owner').lastOrNull?['status'] ==
              expectedStatus,
          reason: () =>
              'the final assistant state must reach local history: $events; status=${history.savedMessages('send-owner').lastOrNull?['status']}; stopReason=${history.savedMessages('send-owner').lastOrNull?['stopReason']}; failure=${history.savedMessages('send-owner').lastOrNull?['failure']}',
        );
        final saved = history.savedMessages('send-owner');
        expect(saved, hasLength(2));
        expect(saved.first['content'], '必须先保存的问题');
        expect(saved.last['id'], pending['id']);
        expect(saved.last['versionId'], pending['versionId']);
        expect(history.savedMessages('unrelated').single['content'], '保持原样');

        switch (scenario) {
          case _DuringSave.release:
            expect(events, [
              'pending-save-start',
              'pending-save-committed',
              'http-dispatch',
            ]);
            expect(wire.single.path, '/anthropic/v1/messages');
            expect(
              jsonEncode(wire.single.body['messages']),
              contains('必须先保存的问题'),
            );
            expect(saved.last['content'], '回答');
          case _DuringSave.stop:
            expect(events, ['pending-save-start', 'pending-save-committed']);
            expect(wire, isEmpty);
            expect(saved.last['stopReason'], 'stopped');
            expect(saved.last['failure'], isNull);
          case _DuringSave.revokeCredential:
            expect(events, [
              'pending-save-start',
              'credential-cleared',
              'pending-save-committed',
            ]);
            expect(wire, isEmpty);
            expect(saved.last['stopReason'], 'scope_revoked');
            expect(
              ChatMessage.fromJson(saved.last).failure?.kind,
              ReplyFailureKind.scopeChanged,
            );
          case _DuringSave.fail:
            expect(events, ['pending-save-start']);
            expect(wire, isEmpty);
            expect(
              ChatMessage.fromJson(saved.last).failure?.kind,
              ReplyFailureKind.storage,
            );
        }
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
    );
  }
}

class _HeldPendingStore extends LocalStore {
  _HeldPendingStore(this.events);

  final List<String> events;
  final commitPending = Completer<void>();
  Map<String, dynamic>? pending;
  String? _key = 'fixture-not-a-secret';
  List<Map<String, dynamic>> _snapshots = [
    ChatSession(id: 'send-owner', name: '原对话').toJson(),
    ChatSession(
      id: 'unrelated',
      name: '不相关会话',
      messages: [ChatMessage(role: 'user', content: '保持原样')],
    ).toJson(),
  ];

  List<Map<String, dynamic>> savedMessages(String ownerId) => [
    for (final item
        in _snapshots.singleWhere((item) => item['id'] == ownerId)['messages']
            as List)
      item as Map<String, dynamic>,
  ];

  @override
  Future<String?> readApiKey() async => _key;

  @override
  Future<void> clearApiKey() async {
    events.add('credential-cleared');
    _key = null;
  }

  @override
  Future<GenerationSettings> readGenerationSettings() async =>
      const GenerationSettings();

  @override
  Future<void> saveGenerationSettings(GenerationSettings settings) async {}

  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (
    sessions: _snapshots.map(ChatSession.fromJson).toList(),
    activeId: 'send-owner',
  );

  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    // Take the snapshot before waiting, as LocalStore does for queued writes.
    final next = [
      for (final session in sessions)
        jsonDecode(jsonEncode(session.toJson())) as Map<String, dynamic>,
    ];
    final messages =
        next.singleWhere((item) => item['id'] == 'send-owner')['messages']
            as List;
    if (messages.lastOrNull case final Map<String, dynamic> reply
        when reply['status'] == 'pending') {
      if (pending == null) {
        pending = reply;
        events.add('pending-save-start');
        await commitPending.future;
        events.add('pending-save-committed');
      } else {
        await commitPending.future;
      }
    }
    _snapshots = next;
  }
}
