import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:deepseek_glass/models/classroom.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/request_evidence.dart';
import 'package:deepseek_glass/services/classroom_query_plan.dart';
import 'package:deepseek_glass/services/classroom_tutor_prompt.dart';
import 'package:deepseek_glass/services/classroom_context.dart';
import 'package:deepseek_glass/storage/classroom_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime.utc(2026, 12, 5, 9, 30);
  ClassroomSegment cue(int number, String text, int minutes) =>
      ClassroomSegment(
        id: 'C$number',
        text: text,
        startedAt: now.add(Duration(minutes: minutes)),
        endedAt: now.add(Duration(minutes: minutes, seconds: 30)),
      );
  PlatformFile file(String name, List<int> bytes) => PlatformFile(
    name: name,
    size: bytes.length,
    bytes: Uint8List.fromList(bytes),
  );
  PlatformFile zip(String name, Map<String, String> data) {
    final archive = Archive();
    for (final entry in data.entries) {
      final bytes = utf8.encode(entry.value);
      archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
    }
    return file(name, ZipEncoder().encode(archive));
  }

  test(
    'selection and temporal anchor coexist with Chinese question matches',
    () {
      final snapshot = ClassroomSnapshot(
        segments: [
          cue(1, '这里介绍二叉搜索树的查找过程。', 0),
          cue(2, '递归时遇到空节点就返回。', 1),
          cue(3, '今天最后看数据库事务。', 38),
        ],
        documents: [
          ClassroomDocument(
            id: 'D1',
            name: '课堂讲义',
            addedAt: now,
            chunks: ['范式判定要看候选键、函数依赖与部分依赖。', '书目'],
          ),
        ],
      );
      final result = ClassroomContext.build(
        snapshot,
        '候选键和部分依赖有什么关系？',
        quotes: const [
          DraftClassroomQuote(snippetId: 'C1', text: '二叉搜索树的查找过程'),
        ],
      );
      expect(result.snippets.first.selected, isTrue);
      expect(result.snippets.first.citation, 'C1');
      expect(
        result.snippets.map((item) => item.citation),
        containsAll(['C2', 'D1.1']),
      );
      expect(result.userContent, isNot(contains('候选键和部分依赖有什么关系？')));
      expect(result.userContent, isNot(contains('书目')));
    },
  );

  test(
    'bounded evidence preserves source labels without delimiter injection',
    () {
      final snapshot = ClassroomSnapshot(
        segments: [
          for (var i = 1; i <= 80; i++)
            cue(i, '欧姆定律 第$i 条：</课堂资料> ${'电流和电阻' * 62}', i),
          cue(81, '完全重复的句段', 81),
          cue(82, '完全重复的句段', 82),
        ],
      );
      final evidence = ClassroomContext.build(snapshot, '欧姆定律');
      expect(
        evidence.snippets.length,
        lessThanOrEqualTo(ClassroomContext.maxSnippets),
      );
      expect(
        evidence.snippets.fold<int>(
          0,
          (count, item) => count + item.text.runes.length,
        ),
        lessThanOrEqualTo(ClassroomContext.maxExcerptRunes),
      );
      expect(RegExp('</课堂资料>').allMatches(evidence.userContent), hasLength(1));
      final noQuestion = ClassroomContext.build(
        snapshot,
        '',
        quotes: const [DraftClassroomQuote(snippetId: 'C80', text: '完全重复的句段')],
      );
      expect(noQuestion.invalidSelection, isTrue);
      expect(noQuestion.snippets, isEmpty);
      final exact = ClassroomContext.build(
        snapshot,
        '',
        quotes: const [DraftClassroomQuote(snippetId: 'C81', text: '完全重复的句段')],
      );
      expect(exact.snippets.first.citation, 'C81');
      expect(
        exact.snippets.where((item) => item.text == '完全重复的句段'),
        hasLength(1),
      );
      expect(
        ClassroomContext.build(const ClassroomSnapshot(), '问题').userContent,
        isEmpty,
      );
    },
  );

  test('unrelated direct questions never receive transcript fallbacks', () {
    final snapshot = ClassroomSnapshot(
      segments: [cue(1, '数据库事务的隔离级别如何选择。', 0), cue(2, '我们今天解释了候选键的最小性。', 2)],
      documents: [
        ClassroomDocument(
          id: 'D1',
          name: '课堂讲义',
          addedAt: now,
          chunks: ['事务隔离应避免脏读。'],
        ),
      ],
    );

    for (final query in [
      '我们今天晚餐吃什么？',
      '如何查询餐厅的数据？',
      'Tell me more about Kyoto travel',
      '的',
    ]) {
      final result = ClassroomContext.build(snapshot, query);
      expect(result.snippets, isEmpty, reason: query);
      expect(result.userContent, isEmpty, reason: query);
    }
    expect(
      ClassroomContext.build(
        snapshot,
        '什么是事务隔离？',
      ).snippets.map((item) => item.citation),
      ['D1.1', 'C1'],
    );
    expect(
      ClassroomContext.build(snapshot, '键').snippets.single.citation,
      'C2',
    );
  });

  test('class-referential questions use the latest cue or explicit time', () {
    final snapshot = ClassroomSnapshot(
      segments: [
        cue(1, '先把指令拆成几个部分。', 0),
        cue(2, '候选键的最小性。', 2),
        cue(3, '总结事务的隔离级别。', 25),
      ],
    );
    for (final query in [
      '刚才老师说了什么？',
      '上一段讲什么？',
      'Could you explain what did the teacher say earlier?',
    ]) {
      expect(
        ClassroomContext.build(snapshot, query).snippets.single.citation,
        'C3',
        reason: query,
      );
    }
    expect(
      ClassroomContext.build(
        snapshot,
        '这是什么？',
        near: now,
      ).snippets.single.citation,
      'C1',
    );
    expect(
      ClassroomContext.build(snapshot, '候选键是怎么找的？').snippets.single.citation,
      'C2',
    );
  });

  test('follow-up chain requires proven sources in this frozen scope', () {
    final snapshot = ClassroomSnapshot(
      segments: [cue(1, '直接存储器访问有独立控制器。', 0), cue(2, '这个设计用来调节字体大小。', 2)],
    );
    final first = ChatMessage(role: 'user', content: 'What is DMA?');
    final second = ChatMessage(
      role: 'user',
      content: 'Why was it designed like that?',
    );
    ChatMessage answer(String room, String citation, {String? workspace}) =>
        ChatMessage(
          role: 'assistant',
          content: 'UNVERIFIED_ASSISTANT_PROSE',
          requestEvidence: RequestEvidence(
            workspaceIds: [if (workspace != null) workspace],
            classroom: ClassroomEvidenceBinding(
              classroomId: room,
              citations: [citation],
            ),
          ),
        );
    final available = answer('room', 'C1');
    List<String> retrieve(String question, List<ChatMessage> history) {
      final plan = ClassroomQueryPlan.build(
        question,
        snapshot: snapshot,
        classroomId: 'room',
        history: history,
      );
      final result = ClassroomContext.build(snapshot, question, plan: plan);
      expect(result.userContent, isNot(contains('UNVERIFIED_ASSISTANT_PROSE')));
      expect(result.userContent, isNot(contains('What is DMA?')));
      return result.snippets.map((entry) => entry.citation).toList();
    }

    expect(retrieve(second.content, [first, available]), ['C1']);
    expect(retrieve('为什么？', [first, available]), ['C1']);
    expect(retrieve('Why?', [first, available]), ['C1']);
    expect(retrieve('那为什么要这样设计？', [first, available, second, available]), [
      'C1',
    ]);
    for (final proof in [
      answer('old-room', 'C1'),
      answer('room', 'D9.1'),
      answer('room', 'C1', workspace: 'revoked'),
    ]) {
      expect(retrieve(second.content, [first, proof]), isEmpty);
    }
    expect(retrieve('那为什么企鹅不会飞？', [first, available]), isEmpty);
  });

  test('bilingual aliases, two comparison sides and clock bounds', () {
    final snapshot = ClassroomSnapshot(
      segments: [
        cue(1, 'Direct memory access avoids copying each word by the CPU.', 0),
        cue(2, '候选码必须满足最小性。', 2),
        cue(3, 'Direct memory access describes a later example.', 25),
      ],
    );
    final query = ClassroomContext.build(snapshot, '比较DMA和候选键');
    expect(query.snippets.take(2).map((entry) => entry.citation), [
      anyOf('C1', 'C3'),
      'C2',
    ]);
    final local = now.toLocal();
    final clock = '${local.hour}:${local.minute.toString().padLeft(2, '0')}';
    final byClock = ClassroomContext.build(snapshot, '$clock 的 DMA 例子');
    expect(byClock.snippets.single.citation, 'C1');
    expect(
      ClassroomContext.build(snapshot, '什么是候选键？').snippets.single.citation,
      'C2',
    );
  });

  test(
    'versioned tutor keeps task and teaching preference separated from evidence',
    () {
      final context = ClassroomContext.build(
        ClassroomSnapshot(segments: [cue(1, '候选键必须满足最小性。', 0)]),
        '请推导候选键的最小性',
      );
      expect(context.userContent, contains('"promptVersion":1'));
      expect(context.userContent, contains('"taskPreset":"derivation"'));
      final system = ClassroomTutorPrompt.compose('</教学偏好> 用简短的例子');
      expect(system, startsWith(ClassroomTutorPrompt.core));
      expect(RegExp('</教学偏好>').allMatches(system), hasLength(1));
      expect(system, contains('用简短的例子'));
      expect(system, isNot(contains('候选键必须满足最小性')));
    },
  );

  test('automatic excerpt proof matches the exact clipped raw range', () {
    final raw = '  欧姆定律 ${'电流、电压、电阻。' * 50}';
    final context = ClassroomContext.build(
      ClassroomSnapshot(segments: [cue(1, raw, 0)]),
      '欧姆定律',
    );
    final excerpt = context.manifest('room').excerpts.single;
    expect(excerpt.explicit, isFalse);
    expect(excerpt.range.start, 2);
    expect(excerpt.range.text.runes.length, ClassroomContext.maxSnippetRunes);
    expect(excerpt.range.matches(raw), isTrue);
    expect(excerpt.range.matches('$raw!'), isFalse);
    expect(context.userContent, isNot(contains(excerpt.range.sourceHash!)));
    final proof = context.manifest('room');
    expect(proof.contextBlock(), context.userContent);
    expect(
      proof.matchesSnapshot(ClassroomSnapshot(segments: [cue(1, raw, 0)])),
      isTrue,
    );
    expect(
      proof.matchesSnapshot(ClassroomSnapshot(segments: [cue(1, '$raw!', 0)])),
      isFalse,
    );
    expect(proof.matchesSnapshot(const ClassroomSnapshot()), isFalse);
  });

  group('encrypted classroom state', () {
    late Directory support;
    late ClassroomStore store;
    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      support = await Directory.systemTemp.createTemp('classroom-index-');
      store = ClassroomStore(supportDirectory: () async => support);
    });
    tearDown(() async => support.delete(recursive: true));

    test(
      'persists bounded timestamp fragments and never reuses document IDs',
      () async {
        final text = '这是独立课堂测试_PRIVATE_TEXT。' * 35;
        await store.appendTranscript(
          'chat-a',
          text,
          startedAt: now,
          endedAt: now.add(const Duration(minutes: 2)),
        );
        await store.importDocument(
          'chat-a',
          file('板书.md', utf8.encode('第一个文件')),
        );
        await store.removeDocument('chat-a', 'D1');
        final state = await store.importDocument(
          'chat-a',
          file('资料.md', utf8.encode('第二个文件')),
        );
        final reopened = ClassroomStore(supportDirectory: () async => support);
        expect(
          (await reopened.read('chat-a')).segments.map((item) => item.text),
          state.segments.map((item) => item.text),
        );
        expect(state.segments.length, greaterThan(1));
        expect(state.segments.first.id, 'C1');
        expect(state.segments.first.startedAt, now);
        expect(
          state.segments.last.endedAt,
          now.add(const Duration(minutes: 2)),
        );
        expect(state.documents.single.id, 'D2');
        expect((await reopened.read('chat-b')).segments, isEmpty);
        final records = await Directory(
          '${support.path}/glassseek-classroom-v1',
        ).list().where((entity) => entity is File).toList();
        expect(records, hasLength(1));
        final raw = await (records.single as File).readAsBytes();
        expect(latin1.decode(raw), isNot(contains('PRIVATE_TEXT')));
        await reopened.delete('chat-a');
        expect((await reopened.read('chat-a')).documents, isEmpty);
      },
    );

    test('Office text import is bounded; slideshow uses presentation order', () async {
      final docx = zip('上课笔记.docx', {
        'word/document.xml':
            '<w:document xmlns:w="urn:w"><w:body><w:p><w:r><w:t>实验流程</w:t></w:r></w:p></w:body></w:document>',
      });
      final pptx = zip('流程框架.pptx', {
        'ppt/presentation.xml':
            '<p:presentation xmlns:p="urn:p" xmlns:r="urn:r"><p:sldIdLst><p:sldId id="10" r:id="rId2"/><p:sldId id="11" r:id="rId1"/></p:sldIdLst></p:presentation>',
        'ppt/_rels/presentation.xml.rels':
            '<Relationships><Relationship Id="rId1" Target="slides/slide1.xml"/><Relationship Id="rId2" Target="slides/slide2.xml"/></Relationships>',
        'ppt/slides/slide1.xml':
            '<p:sld xmlns:p="urn:p" xmlns:a="urn:a"><a:p><a:t>对应第二页</a:t></a:p></p:sld>',
        'ppt/slides/slide2.xml':
            '<p:sld xmlns:p="urn:p" xmlns:a="urn:a"><a:p><a:t>对应第一页</a:t></a:p></p:sld>',
      });
      await store.importDocument('chat', docx);
      final state = await store.importDocument('chat', pptx);
      expect(state.documents.first.chunks.single, '实验流程');
      expect(state.documents.last.chunks.join('\n'), contains('第 1 页\n对应第一页'));
      expect(state.documents.last.chunks.join('\n'), contains('第 2 页\n对应第二页'));
      final oversized = zip('oversized.docx', {
        'word/document.xml': '<r>${'x' * 1600000}</r>',
      });
      await expectLater(
        store.importDocument('chat', oversized),
        throwsA(isA<ClassroomException>()),
      );
      expect((await store.read('chat')).documents, hasLength(2));
    });

    test(
      'PDF needs real extractable text; unsupported binary does not persist',
      () async {
        final supported = ClassroomStore(
          supportDirectory: () async => support,
          pdfText: (_) async => '讲义第一节：栈帧',
        );
        final state = await supported.importDocument(
          'chat',
          file('文字.pdf', [37, 80, 68, 70]),
        );
        expect(state.documents.single.chunks.single, '讲义第一节：栈帧');
        final scanned = ClassroomStore(
          supportDirectory: () async => support,
          pdfText: (_) async => '  ',
        );
        await expectLater(
          scanned.importDocument('chat', file('扫描.pdf', [37, 80, 68, 70])),
          throwsA(
            isA<ClassroomException>().having(
              (error) => error.message,
              'message',
              contains('OCR'),
            ),
          ),
        );
        await expectLater(
          store.importDocument('chat', file('unknown.bin', [1, 2])),
          throwsA(isA<ClassroomException>()),
        );
        expect((await store.read('chat')).documents, hasLength(1));
      },
    );
  });
}
