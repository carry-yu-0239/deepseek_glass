import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/api/request_history.dart';
import 'package:deepseek_glass/api/request_policy.dart';
import 'package:deepseek_glass/models/request_evidence.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/sent_attachment.dart';
import 'package:deepseek_glass/models/workspace.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/storage/workspace_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:deepseek_glass/models/context_manifest.dart';
import 'package:deepseek_glass/models/context_selection.dart';
import 'package:shared_preferences/shared_preferences.dart';

ChatMessage question(String id, String content) => ChatMessage(
  role: 'user',
  content: content,
  attachments: ['$id.txt'],
  sentAttachments: {'$id.txt': SentAttachmentReference.workspace(id)},
  blocks: [
    {
      'type': 'document',
      'source': {'type': 'file', 'file_id': 'wire-$id'},
    },
    {'type': 'text', 'text': content},
  ],
);

void main() {
  test('only an independently checked descendant becomes eligible again', () {
    final policy = RequestPolicy(
      projectId: null,
      allowedWorkspaceIds: ['kept'],
    );
    final revoked = question('removed', '撤销来源');
    final legacy = ChatMessage(role: 'user', content: '旧追问');
    final fresh = ChatMessage(role: 'user', content: '有记录的新问题');
    final messages = [
      revoked,
      ChatMessage(role: 'assistant', content: '旧回复'),
      legacy,
      ChatMessage(role: 'assistant', content: '没有来源记录的回复'),
      fresh,
      ChatMessage(
        role: 'assistant',
        content: '独立回复',
        requestEvidence: RequestEvidence(workspaceIds: ['kept']),
      ),
    ];
    expect(policy.allowsReplay(messages, 2), isFalse);
    expect(policy.allowsReplay(messages, 4), isTrue);
    expect(policy.safeHistory(messages).map((message) => message.content), [
      '有记录的新问题',
      '独立回复',
    ]);
  });

  testWidgets('a removed source and dependent replies remain local', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 850);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final history = _History();
    final sent = <String>[];
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        store: history,
        workspaceStore: _Workspace(),
        clientFactory: () => _Client(sent),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('composer-input')),
      '独立新问题',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('send-stop')));
    await tester.pumpAndSettle();

    expect(sent.single, contains('独立的早期回复'));
    expect(sent.single, isNot(contains('wire-kept')));
    expect(history.chat.messages.last.requestEvidence?.workspaceIds, {'kept'});
    expect(sent.single, contains('独立新问题'));
    expect(sent.single, isNot(contains('wire-removed')));
    expect(sent.single, isNot(contains('来自已撤销资料的正文')));
    expect(sent.single, isNot(contains('依赖上一条的旧回复')));
    final payload = jsonEncode(history.chat.toJson());
    expect(payload, contains('来自已撤销资料的正文'));
    expect(payload, contains('依赖上一条的旧回复'));
  });
  testWidgets(
    'context inspector excludes history on the wire only for that send',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 850);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _History();
      final sent = <String>[];
      DeepSeekClient clientFactory() => DeepSeekClient(
        client: MockClient.streaming((request, stream) async {
          final body = jsonDecode(await stream.bytesToString()) as Map;
          sent.add(jsonEncode(body['messages']));
          return http.StreamedResponse(
            Stream.fromIterable([
              for (final frame in [
                {
                  'type': 'content_block_start',
                  'index': 0,
                  'content_block': {'type': 'text', 'text': '新回复'},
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
      );
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          workspaceStore: _Workspace(),
          clientFactory: clientFactory,
        ),
      );
      await tester.pumpAndSettle();
      Future<void> type(String text) async {
        await tester.enterText(
          find.byKey(const ValueKey('composer-input')),
          text,
        );
        await tester.pumpAndSettle();
      }

      Future<void> send(int expected) async {
        await tester.tap(find.byKey(const ValueKey('send-stop')));
        for (
          var i = 0;
          i < 30 &&
              (sent.length < expected ||
                  store.chat.messages.last.status != MessageStatus.completed);
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 40));
        }
        expect(sent, hasLength(expected));
        expect(
          store.chat.messages.last.status,
          MessageStatus.completed,
          reason: store.chat.messages.last.failure?.toJson().toString(),
        );
        await tester.pumpAndSettle();
      }

      await type('本轮不带旧记录');
      await tester.tap(find.byKey(const ValueKey('context-inspector')));
      await tester.pumpAndSettle();
      expect(find.textContaining('历史对话 ·'), findsOneWidget);
      await tester.tap(find.text('本轮排除'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('context-inspector-apply')));
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      await send(1);
      expect(sent.single, contains('本轮不带旧记录'));
      expect(sent.single, isNot(contains('独立的早期回复')));
      expect(sent.single, isNot(contains('wire-removed')));
      expect(
        store.chat.messages[store.chat.messages.length - 2].excludedContext,
        {ContextSource.history},
      );
      final manifest = store.chat.messages.last.contextManifest!;
      expect(manifest.parts.keys, isNot(contains(ContextPart.history)));
      expect(
        manifest.parts.values.fold(0, (sum, amount) => sum + amount),
        manifest.estimatedInput,
      );

      await type('下轮仍可带历史');
      await send(2);
      expect(sent, hasLength(2));
      expect(sent.last, contains('独立的早期回复'));
      expect(sent.last, isNot(contains('wire-removed')));
      expect(
        store.chat.messages.last.contextManifest!.parts[ContextPart.history],
        greaterThan(0),
      );
    },
  );
}

class _Workspace extends WorkspaceStore {
  @override
  Future<void> purgeStagedFiles({
    Duration maxAge = const Duration(hours: 12),
  }) async {}

  @override
  Future<WorkspaceSnapshot> read() async => WorkspaceSnapshot(
    files: [
      WorkspaceFile(
        id: 'kept',
        name: 'kept.txt',
        size: 50,
        addedAt: DateTime.utc(2026, 12, 5),
      ),
    ],
  );
}

class _History extends LocalStore {
  ChatSession chat = ChatSession(
    id: 'config',
    messages: [
      question('kept', '允许复用的资料'),
      ChatMessage(role: 'assistant', content: '独立的早期回复'),
      question('removed', '后来撤权的资料'),
      ChatMessage(role: 'assistant', content: '来自已撤销资料的正文'),
      ChatMessage(role: 'user', content: '接着讲'),
      ChatMessage(role: 'assistant', content: '依赖上一条的旧回复'),
    ],
  );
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

class _Client extends DeepSeekClient {
  _Client(this.sent);
  final List<String> sent;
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
    sent.add(jsonEncode(requestHistory(history)));
    yield '新回复';
    onStop?.call('end_turn');
  }
}
