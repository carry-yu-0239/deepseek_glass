import 'dart:convert';

import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/message_quote.dart';
import 'package:deepseek_glass/models/web_reply_citation.dart';
import 'package:deepseek_glass/screens/chat_export_sheet.dart';
import 'package:deepseek_glass/services/chat_export.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _a = MessageOrigin('kept', 'v1');
const _b = MessageOrigin('other', 'v1');
const _theme = ChatExportTheme(
  surface: Color(0xffffffff),
  onSurface: Color(0xff111111),
  muted: Color(0xff666666),
  accent: Color(0xff345678),
);

ChatSession _session() => ChatSession(
  messages: [
    ChatMessage(
      id: 'revoked',
      versionId: 'v1',
      role: 'user',
      content: '原课堂资料机密',
      workspaceSourceRevoked: true,
    ),
    ChatMessage(
      id: _a.id,
      versionId: _a.revision,
      role: 'assistant',
      content: '可以导出这条 my_real_test_api_token',
      attachments: ['/home/private/location/讲义.pdf'],
      blocks: [
        {'type': 'thinking', 'thinking': '内部思考不能导出'},
        {'type': 'document', 'id': 'provider_file_id'},
      ],
      classroomEvidence: '不输出原始课堂转录',
      generation: const GenerationSettings(system: '不输出系统指令'),
      webCitations: [
        WebReplyCitation.fromProvider({
          'url':
              'https://example.com/article?q=cjk&access_token=private_secret#local',
          'title': '公开参考',
        }, 8)!,
      ],
    ),
    ChatMessage(
      id: _b.id,
      versionId: _b.revision,
      role: 'user',
      content: '仅留在选择列表',
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'range, exact revision and safe metadata in JSON and Markdown',
    () async {
      final session = _session();
      ChatExportSnapshot capture() => ChatExportSnapshot.fromSession(
        session,
        allowed: {_a, _b},
        apiKey: 'my_real_test_api_token',
      ).select({_a});

      final snapshot = capture();
      final output = (await snapshot.build(
        ChatExportFormat.data,
        _theme,
      )).single;
      final data = jsonDecode(utf8.decode(output.bytes)) as Map;
      expect(output.name, endsWith('.json'));
      expect(data['type'], 'glassseek.chat');
      expect(data['title'], '对话摘录');
      final message = (data['messages'] as List).single as Map;
      expect(message['revision'], 'v1');
      expect(message['attachments'], ['讲义.pdf']);
      expect(message['generation']['model'], 'deepseek-flash');
      expect(message['references'], [
        {
          'kind': 'web',
          'title': '公开参考',
          'url': 'https://example.com/article?q=cjk',
        },
      ]);
      for (final raw in [snapshot.json, snapshot.markdown]) {
        for (final secret in [
          '原课堂资料机密',
          '内部思考不能导出',
          'provider_file_id',
          '不输出原始课堂转录',
          '不输出系统指令',
          'private_secret',
          'my_real_test_api_token',
          'home/private/location',
          '仅留在选择列表',
        ]) {
          expect(raw, isNot(contains(secret)));
        }
        expect(raw, contains('可以导出这条 [已隐藏]'));
      }
      session.messages[1].content = '预览后修改正文';
      expect(snapshot.sameContent(capture()), false);
    },
  );

  testWidgets('only checked revisions are shown and returned from preview', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final source = ChatExportSnapshot.fromSession(
      _session(),
      allowed: {_a, _b},
    );
    ChatExportSelection? result;
    await tester.pumpWidget(
      prism.PrismApp(
        theme: prism.ThemeData(
          colorScheme: prism.ColorScheme.fromSeed(
            seedColor: const Color(0xff496ae9),
          ),
        ),
        localizationsDelegates: const [GlassLocalizationsDelegate()],
        builder: (context, child) => prism.ViewScope(
          size: MediaQuery.sizeOf(context),
          isMobile: true,
          child: child!,
        ),
        home: Builder(
          builder: (context) => prism.PrismScaffold(
            bar: const PreferredSize(
              preferredSize: Size.zero,
              child: SizedBox.shrink(),
            ),
            body: Center(
              child: prism.TextButton(
                onPressed: () async {
                  result = await prism.showFormSheet<ChatExportSelection>(
                    context: context,
                    builder: (_) => ChatExportSheet(
                      source: source,
                      format: ChatExportFormat.markdown,
                    ),
                  );
                },
                child: const Text('打开导出'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开导出'));
    await tester.pumpAndSettle();
    expect(find.text('原课堂资料机密'), findsNothing);
    expect(find.text('仅留在选择列表'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey(('export-row', _b))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预览'));
    await tester.pumpAndSettle();
    expect(find.text('仅留在选择列表'), findsNothing);
    expect(result, isNull);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result?.origins, {_a});
    expect(tester.takeException(), isNull);
  });

  testWidgets('long image output stays PNG with the same selected body', (
    tester,
  ) async {
    final source = ChatExportSnapshot.fromSession(_session(), allowed: {_a});
    await tester.runAsync(() async {
      final output = (await source.build(
        ChatExportFormat.image,
        _theme,
        pixelRatio: 1,
      )).single;
      expect(output.name, endsWith('.png'));
      expect(output.bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    });
  });
}
