import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/reading_anchor.dart';
import 'package:deepseek_glass/models/message_location_link.dart';
import 'package:flutter/services.dart';
import 'package:deepseek_glass/ui/rich_reply.dart';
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

  testWidgets('draft survives quick prompts and cold restoration', (
    tester,
  ) async {
    final store = LocalStore();
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null, store: store));
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('composer-input'));
    await tester.enterText(input, '保留前文');
    await tester.tap(find.text('帮我分析代码'));
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pumpAndSettle();
    final merged = tester.widget<prism.TextField>(input).controller!.text;
    expect(merged, contains('保留前文'));
    expect(merged, contains('帮我分析下面的代码'));
    await tester.runAsync(() async {
      // The encrypted writes may be scheduled off the widget test clock.
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<prism.TextField>(input).controller!.text, merged);
  });

  testWidgets(
    'reading position is kept across chats and return arrow follows latest',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1050, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final chat = ChatSession(
        id: 'long-one',
        name: '长会话',
        messages: List.generate(
          32,
          (i) => ChatMessage(role: 'user', content: '消息 $i ：${'阅读测试。' * 28}'),
        ),
      );
      final other = ChatSession(
        id: 'other',
        name: '第二条会话',
        messages: [ChatMessage(role: 'user', content: '稍后回去继续读。')],
      );
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: _FixtureStore([chat, other]),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byKey(const ValueKey(('chat-scroll', 'long-one')));
      final latest = find.byKey(const ValueKey('jump-to-latest'));
      ScrollController controller() =>
          tester.widget<ListView>(list).controller!;
      expect(controller().position.extentAfter, lessThan(1));
      await tester.drag(list, const Offset(0, 240));
      await tester.pumpAndSettle();
      expect(latest, findsOneWidget);
      final oldOffset = controller().offset;
      expect(controller().position.extentAfter, greaterThan(100));
      final pane = find.byKey(const ValueKey('tablet-history-pane'));
      await tester.tap(find.descendant(of: pane, matching: find.text('第二条会话')));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: pane, matching: find.text('长会话')));
      await tester.pumpAndSettle();
      expect(controller().offset, closeTo(oldOffset, 2));
      expect(latest, findsOneWidget);
      await tester.tap(latest);
      await tester.pumpAndSettle();
      expect(controller().position.extentAfter, lessThan(1));
      expect(latest, findsNothing);
    },
  );
  testWidgets('history opens the matching bubble far from the latest message', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1050, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final chat = ChatSession(
      id: 'long-search',
      name: '学期笔记',
      messages: [
        for (var i = 0; i < 90; i++)
          ChatMessage(
            id: 'note-$i',
            role: i == 18 ? 'assistant' : 'user',
            content: switch (i) {
              4 => '第一次提到范德蒙行列式。',
              18 => '# 公式\n\n式子讨论。\n\n第二次提到范德蒙行列式。',
              _ => '其他主题第 $i 轮。${'说明。' * (i % 5 + 4) * 22}',
            },
          ),
      ],
    );
    await tester.pumpWidget(
      buildGlassSeekApp(liquidGlass: null, store: _FixtureStore([chat])),
    );
    await tester.pumpAndSettle();
    final search = find.descendant(
      of: find.byType(prism.SearchField),
      matching: find.byType(EditableText),
    );
    await tester.enterText(search, '范德蒙行列式');
    await tester.pump(const Duration(milliseconds: 280));
    await tester.pumpAndSettle();
    final hit = find.byKey(const ValueKey(('history-hit', 'long-search')));
    expect(
      tester.widget<Text>(hit).textSpan!.toPlainText(),
      contains('第二次提到范德蒙行列式'),
    );
    await tester.tap(hit);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('active-history-reply-hit')),
      findsOneWidget,
    );
    expect(find.text('2 / 2'), findsOneWidget);
    final queryView = find.byKey(
      const ValueKey(('chat-scroll', 'long-search')),
    );
    final centered = tester.widget<CustomScrollView>(queryView);
    expect(centered.controller!.position.extentAfter, greaterThan(100));
    await tester.tap(find.byKey(const ValueKey('chat-search-previous')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('active-history-question-hit')),
      findsOneWidget,
    );
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-search-next')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('active-history-reply-hit')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'saved reading anchor restores the same answer block after resizing',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1050, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final replyText =
          '# 开头\n\n${'前面的长段落。\n\n' * 48}# 继续读这里\n\n${'后文长段落。\n\n' * 52}';
      final reply = ChatMessage(
        id: 'pinned-reply',
        versionId: 'reply-v2',
        role: 'assistant',
        content: replyText,
      );
      final chat = ChatSession(
        id: 'anchor-chat',
        name: '课程笔记',
        messages: [
          for (var i = 0; i < 21; i++)
            ChatMessage(role: 'user', content: '别的讨论 $i'),
          reply,
          for (var i = 0; i < 21; i++)
            ChatMessage(role: 'user', content: '后来的讨论 $i'),
        ],
      );
      final offset = replyText.indexOf('# 继续读这里');
      final store = _FixtureStore(
        [chat],
        views: {
          chat.id: DraftSnapshot.fromJson(
            DraftSnapshot(
              readingAnchor: ReadingAnchor(reply.id, reply.versionId, offset),
            ).toJson(),
          ),
        },
      );
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, store: store),
      );
      await tester.pumpAndSettle();
      final answer = find.byKey(ValueKey((reply.id, reply.versionId)));
      final viewport = find.byKey(
        const ValueKey(('chat-scroll', 'anchor-chat')),
      );
      final scroll = tester.widget<ScrollView>(viewport);
      expect(
        answer,
        findsOneWidget,
        reason: '${scroll.runtimeType} ${scroll.controller?.position}',
      );
      expect(tester.widget<RichReply>(answer).readingStart, offset);
      final marker = find.byKey(const ValueKey('reply-reading-block'));
      expect(marker, findsOneWidget);
      expect(tester.getTopLeft(marker).dy, inInclusiveRange(35, 420));
      tester.view.physicalSize = const Size(680, 660);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(marker).dy, inInclusiveRange(35, 420));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('expanded draft shares the composer, Markdown tools, and undo', (
    tester,
  ) async {
    final store = _FixtureStore([ChatSession(id: 'draft-editor-chat')]);
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null, store: store));
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('composer-input'));
    final primaryController = tester.widget<prism.TextField>(input).controller;
    const draft = '原来的内容\n第二行';
    await tester.enterText(input, draft);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('expand-draft-editor')));
    await tester.pumpAndSettle();
    final expanded = find.byKey(const ValueKey('expanded-draft-input'));
    final field = tester.widget<prism.TextField>(expanded);
    expect(field.controller!.text, draft);
    expect(field.controller, primaryController);
    field.controller!.selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 5,
    );
    await tester.tap(find.text('粗体'));
    await tester.pumpAndSettle();
    final formatted = field.controller!.text;
    expect(formatted, startsWith('**原来的内容**'));
    await tester.tap(find.byKey(const ValueKey('draft-editor-undo')));
    await tester.pumpAndSettle();
    expect(field.controller!.text, draft);
    await tester.tap(find.byKey(const ValueKey('draft-editor-redo')));
    await tester.pumpAndSettle();
    expect(field.controller!.text, formatted);
    await tester.tap(find.byKey(const ValueKey('draft-quick-templates')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('概念讲解'));
    await tester.pumpAndSettle();
    expect(field.controller!.text, contains('请用通俗语言解释'));
    await tester.tap(find.byKey(const ValueKey('draft-editor-undo')));
    await tester.pumpAndSettle();
    expect(field.controller!.text, formatted);
    await tester.tap(find.byKey(const ValueKey('draft-editor-done')));
    await tester.pumpAndSettle();
    final composer = tester.widget<prism.TextField>(input);
    expect(composer.controller!.text, formatted);
    expect(composer.focusNode!.hasFocus, isFalse);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'reading focus hides the composer and restores the unsent draft',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(440, 850);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final chat = ChatSession(
        id: 'focus-chat',
        name: '阅读测试',
        messages: [ChatMessage(role: 'user', content: '正常的历史消息')],
      );
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, store: _FixtureStore([chat])),
      );
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('composer-input'));
      await tester.enterText(input, '暂时不发');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-more')));
      await tester.pumpAndSettle();
      final focus = find.text('专注阅读');
      await tester.ensureVisible(focus);
      await tester.tap(focus);
      await tester.pumpAndSettle();
      expect(input, findsNothing);
      expect(find.text('正常的历史消息'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('leave-reading-focus')));
      await tester.pumpAndSettle();
      final field = tester.widget<prism.TextField>(input);
      expect(field.controller!.text, '暂时不发');
      expect(field.focusNode!.hasFocus, isFalse);
    },
  );
  test(
    'opaque links reject other schemes, paths, and replaced reply revisions',
    () {
      final turn = ChatMessage(
        id: 'q1',
        versionId: 'r2',
        role: 'user',
        content: 'a😀b',
      );
      final chat = ChatSession(id: 'chat', messages: [turn]);
      final link = MessageLocationLink('chat', 'q1', 'r2', offset: 1);
      expect(
        MessageLocationLink.parse(link.uri.toString())?.resolve(chat),
        same(turn),
      );
      expect(
        const MessageLocationLink('chat', 'q1', 'r2', offset: 2).resolve(chat),
        isNull,
      );
      expect(
        const MessageLocationLink('chat', 'q1', 'r1').resolve(chat),
        isNull,
      );
      expect(MessageLocationLink.parse('https://message/chat/q1?v=r2'), isNull);
      expect(
        MessageLocationLink.parse('glassseek://message/chat/q1?v=r2&send=1'),
        isNull,
      );
    },
  );

  testWidgets(
    'opening a local message link centers a nonrecent bubble without sending',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1050, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final clip = const MessageLocationLink(
        'link-chat',
        'link-3',
        'fixed',
      ).uri.toString();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            SystemChannels.platform,
            (call) async =>
                call.method == 'Clipboard.getData' ? {'text': clip} : null,
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final chat = ChatSession(
        id: 'link-chat',
        name: '可链接笔记',
        messages: [
          for (var i = 0; i < 70; i++)
            ChatMessage(
              id: 'link-$i',
              versionId: 'fixed',
              role: 'user',
              content: '第$i段说明。${'材料。' * 32}',
            ),
        ],
      );
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, store: _FixtureStore([chat])),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-more')));
      await tester.pumpAndSettle();
      final action = find.text('打开定位链接');
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      final target = find.byKey(const ValueKey('active-history-question-hit'));
      expect(
        tester.widget<Text>(target).textSpan!.toPlainText(),
        startsWith('第3段'),
      );
      expect(chat.messages, hasLength(70));
      expect(tester.takeException(), isNull);
    },
  );
}

class _FixtureStore extends LocalStore {
  _FixtureStore(this.sessions, {this.views = const {}});
  final Map<String, DraftSnapshot> views;
  @override
  Map<String, DraftSnapshot> get draftSnapshots => views;
  final List<ChatSession> sessions;
  @override
  Future<String?> readApiKey() async => null;
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: sessions, activeId: sessions.first.id);

  @override
  Future<void> saveSessions(
    List<ChatSession> sessions,
    String activeId,
  ) async {}
}
