import 'dart:convert';
import 'dart:ui' as ui;

import 'package:deepseek_glass/api/request_policy.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/services/chat_artifact_policy.dart';
import 'package:deepseek_glass/screens/history_sheet.dart';
import 'package:deepseek_glass/screens/prompt_templates.dart';
import 'package:deepseek_glass/services/chat_export.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

ChatExportSnapshot _capture(ChatSession session) =>
    ChatExportSnapshot.fromSession(
      session,
      allowed: ChatArtifactPolicy(
        request: RequestPolicy(
          allowedWorkspaceIds: const [],
          projectId: session.projectId,
        ),
      ).eligible(session),
    );

void main() {
  const theme = ChatExportTheme(
    surface: ui.Color(0xfff0f6ff),
    onSurface: ui.Color(0xff162129),
    muted: ui.Color(0xff556174),
    accent: ui.Color(0xff244ba6),
  );

  setUp(TestWidgetsFlutterBinding.ensureInitialized);

  test(
    'pin, favorite and archive persist separately and legacy chats still load',
    () {
      final a = ChatSession(id: 'a');
      final b = ChatSession(id: 'b', pinned: true, favorite: true);
      final c = ChatSession(id: 'c', archived: true, favorite: true);
      final sessions = [
        a,
        b,
        c,
      ].map((x) => ChatSession.fromJson(x.toJson())).toList();
      expect(
        visibleHistory(sessions, HistoryFilter.chats, '').map((x) => x.id),
        ['b', 'a'],
      );
      expect(
        visibleHistory(sessions, HistoryFilter.favorites, '').map((x) => x.id),
        ['b'],
      );
      expect(
        visibleHistory(sessions, HistoryFilter.archive, '').map((x) => x.id),
        ['c'],
      );
      expect(sessions.first.pinned, false);
      expect(sessions.first.favorite, false);
      expect(sessions.first.archived, false);
      expect(sessions.last.favorite, true);
    },
  );

  test('prompt templates retain Unicode and edits under the same ID', () async {
    FlutterSecureStorage.setMockInitialValues({});
    const book = PromptTemplateBook();
    expect(await book.read(), isEmpty);
    expect(PromptTemplateBook.presets, isNotEmpty);
    await book.save([const PromptTemplate('t1', '讲题', '讲解范式与候选键')]);
    var entry = (await book.read()).single;
    expect(entry.text, '讲解范式与候选键');
    await book.save([PromptTemplate(entry.id, '练习', '给出三道练习题')]);
    entry = (await book.read()).single;
    expect(entry.name, '练习');
    expect(entry.id, 't1');
    await book.save([]);
    expect(await book.read(), isEmpty);
  });

  test('exports raw Markdown without leaking reasoning or file IDs', () async {
    final chat = ChatSession(
      name: '数据库/课程总结',
      messages: [
        ChatMessage(
          role: 'user',
          content: '什么是候选键？',
          attachments: ['实验报告.pdf'],
        ),
        ChatMessage(
          role: 'assistant',
          content: '**候选键**能够唯一标识元组。',
          blocks: [
            {'type': 'thinking', 'thinking': 'PRIVATE_REASONING'},
            {'type': 'file', 'id': 'PRIVATE_FILE_ID'},
          ],
        ),
      ],
    );
    final source = _capture(chat);
    chat.messages.first.content = 'after snapshot';
    final part = (await source.build(ChatExportFormat.markdown, theme)).single;
    expect(part.name, '数据库_课程总结.md');
    final text = utf8.decode(part.bytes);
    expect(text, contains('什么是候选键？'));
    expect(text, contains('附件：实验报告.pdf'));
    expect(text, contains('**候选键**能够唯一标识元组。'));
    expect(text, isNot(contains('PRIVATE_')));
    expect(text, isNot(contains('after snapshot')));
  });

  testWidgets('export renders a share PNG and a multipage PDF', (tester) async {
    await tester.runAsync(() async {
      final chat = ChatSession(
        name: '计算机组成原理',
        messages: [
          ChatMessage(role: 'user', content: '请说明这次实验。'),
          ChatMessage(
            role: 'assistant',
            content: List.filled(135, '执行指令后，栈顶指针按照字长变化。').join('\n'),
          ),
        ],
      );
      final source = _capture(chat);
      final png = (await source.build(
        ChatExportFormat.image,
        theme,
        pixelRatio: 1,
      )).first;
      expect(png.bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      final codec = await ui.instantiateImageCodec(png.bytes);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 560);
      expect(frame.image.height, inInclusiveRange(200, 3600));
      frame.image.dispose();
      codec.dispose();
      final pdf = (await source.build(
        ChatExportFormat.pdf,
        theme,
        pixelRatio: 1,
      )).single;
      expect(latin1.decode(pdf.bytes.take(4).toList()), '%PDF');
      expect(
        RegExp(r'/Type\s*/Page\b').allMatches(latin1.decode(pdf.bytes)).length,
        greaterThan(1),
      );
    });
  });
}
