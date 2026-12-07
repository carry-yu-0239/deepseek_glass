import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/knowledge_entry.dart';
import 'package:deepseek_glass/models/message_quote.dart';
import 'package:deepseek_glass/models/request_evidence.dart';
import 'package:deepseek_glass/services/knowledge_access.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = '0db6b434-73b6-4ec9-81b4-57ee7caea2ff';
const _other = '23ad28be-52cd-4437-bb7a-b6272d7a389e';
const _text = '资料库里保留精确的原文 😀。';

KnowledgeEntry _entry(String id) => KnowledgeEntry(
  id: id,
  sourceChatId: 'source-chat',
  blockId: 'reply:0',
  quote: MessageQuote.capture(
    const MessageOrigin('reply', 'v1'),
    _text,
    0,
    _text.length,
  ),
  title: '知识条目示例',
  savedAt: DateTime.utc(2026, 12, 7),
  tags: const ['复习', '复习', '数据库'],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'records are authenticated separately and can be removed independently',
    () async {
      final store = LocalStore();
      await Future.wait([
        store.saveKnowledge(_entry(_id)),
        store.saveKnowledge(_entry(_other)),
      ]);
      final prefs = await SharedPreferences.getInstance();
      final first = 'glassseek_knowledge_v1_$_id';
      final second = 'glassseek_knowledge_v1_$_other';
      final rawFirst = prefs.getString(first)!;
      final rawSecond = prefs.getString(second)!;
      expect(rawFirst, isNot(contains('知识条目示例')));
      expect(rawFirst, isNot(rawSecond));
      final restarted = LocalStore();
      expect(
        (await restarted.readKnowledge()).map((item) => item.id),
        unorderedEquals([_id, _other]),
      );
      await prefs.setString(first, rawSecond);
      final recovered = await restarted.readKnowledge();
      expect(recovered.single.id, _other);
      expect(recovered.single.tags, ['复习', '数据库']);
      await restarted.removeKnowledge(_other);
      expect(await restarted.readKnowledge(), isEmpty);
      expect(prefs.getString(first), rawSecond);
    },
  );

  test('original bytes, scope and destination permissions govern reuse', () {
    final item = _entry(_id);
    final reply = ChatMessage(
      role: 'assistant',
      content: _text,
      id: 'reply',
      versionId: 'v1',
      requestEvidence: RequestEvidence(workspaceIds: ['notes']),
    );
    final source = ChatSession(
      id: 'source-chat',
      projectId: 'p',
      messages: [reply],
    );
    var hasAuthority = true;
    final access = KnowledgeAccess(
      findSession: (id) => id == source.id ? source : null,
      allows: (_, _) => hasAuthority,
    );
    expect(access.resolve(item)?.message, same(reply));
    expect(
      access.reusable(item, ChatSession(), allowedWorkspaceIds: {'notes'}),
      isNull,
    );
    final target = ChatSession(projectId: 'p');
    expect(access.reusable(item, target, allowedWorkspaceIds: {}), isNull);
    expect(
      access.reusable(item, target, allowedWorkspaceIds: {'notes'})?.message,
      same(reply),
    );
    reply.content = 'changed';
    expect(access.resolve(item), isNull);
    reply.content = _text;
    hasAuthority = false;
    expect(access.resolve(item), isNull);
  });
}
