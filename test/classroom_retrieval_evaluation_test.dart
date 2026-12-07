import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/classroom.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/request_evidence.dart';
import 'package:deepseek_glass/services/classroom_context.dart';
import 'package:deepseek_glass/services/classroom_query_plan.dart';
import 'package:flutter_test/flutter_test.dart';

typedef Topic = ({
  String term,
  String alternate,
  String original,
  String acceptable,
  String excluded,
});
typedef Example = ({
  String kind,
  String question,
  Set<String> requiredRefs,
  String acceptable,
  String excluded,
  List<ChatMessage> history,
  List<DraftClassroomQuote> quotes,
});

void main() {
  // Synthetic mixed lecture, intentionally disjoint domains. Ground truth is
  // authored independently of the ranker and includes answer constraints for
  // later opt-in provider evaluation; this test does not grade model prose.
  const topics = <Topic>[
    (
      term: 'DMA',
      alternate: '直接存储器访问',
      original: '直接存储器访问由 DMA 控制器完成，CPU 不必搬运每个字。',
      acceptable: '指出控制器负责搬运，CPU 无需逐字处理。',
      excluded: '不能声称传输不需要 CPU 配置。',
    ),
    (
      term: '候选键',
      alternate: '候选码',
      original: '候选键又叫候选码，是能够唯一标识元组且不可再缩减的属性集。',
      acceptable: '说明唯一性与最小性两个条件。',
      excluded: '不能把任意超键称为候选键。',
    ),
    (
      term: '异步总线',
      alternate: 'asynchronous bus',
      original: '异步总线没有统一公共时钟，利用请求和应答完成握手。',
      acceptable: '指出通过请求应答同步传输。',
      excluded: '不能声称时序约束完全不存在。',
    ),
    (
      term: '动态规划',
      alternate: '动态规划',
      original: '动态规划复用重叠子问题的答案，同时要求问题满足相应最优子结构。',
      acceptable: '指出重叠子问题和可用的最优子结构。',
      excluded: '不能把所有递归都当成动态规划。',
    ),
    (
      term: '堆栈指针',
      alternate: '栈指针',
      original: '堆栈指针简称栈指针，指向当前栈顶；压栈后以实际体系结构规则更新。',
      acceptable: '说明当前栈顶与压栈关联。',
      excluded: '不能宣称所有体系结构的栈向低地址增长。',
    ),
    (
      term: '欧姆定律',
      alternate: '欧姆定律',
      original: '欧姆定律在适用条件下表示 U=IR，电压等于电流乘以电阻。',
      acceptable: '保留原式 U=IR 和适用条件。',
      excluded: '不能无条件推广到所有器件。',
    ),
    (
      term: '跨域资源共享',
      alternate: 'CORS',
      original: '跨域资源共享 CORS 通过响应头声明允许哪些来源读取响应。',
      acceptable: '明确响应头与浏览器跨来源访问。',
      excluded: '不能声称 CORS 本身是身份认证。',
    ),
    (
      term: '梯度下降',
      alternate: '梯度下降',
      original: '梯度下降沿梯度负方向更新参数，更新步长由学习率控制。',
      acceptable: '区分梯度方向和学习率控制的步长。',
      excluded: '不能保证非凸问题的全局最优。',
    ),
    (
      term: '散列表',
      alternate: '哈希表',
      original: '散列表也称哈希表，使用散列函数把键映射到位置；处理冲突仍然必要。',
      acceptable: '说明映射与冲突处理。',
      excluded: '不能声称查找最坏时间恒为 O(1)。',
    ),
    (
      term: '主存容量',
      alternate: '主存容量',
      original: '主存容量的示例是假定按字节编址，16 条地址线得到 2^16 个字节。',
      acceptable: '说明按字节编址的假设并给出 2^16 字节。',
      excluded: '不能省略编址单位前提。',
    ),
  ];
  final origin = DateTime(2026, 12, 7, 10);
  final cues = <ClassroomSegment>[
    for (final (i, topic) in topics.indexed)
      ClassroomSegment(
        id: 'C${i + 1}',
        text: topic.original,
        startedAt: origin.add(Duration(minutes: i * 4)),
        endedAt: origin.add(Duration(minutes: i * 4, seconds: 12)),
        timePrecision: ClassroomTimePrecision.capturedChunk,
      ),
  ];
  final lecture = ClassroomSnapshot(segments: cues);
  final cases = <Example>[];
  void add(
    String kind,
    String question,
    Set<String> requiredRefs,
    String acceptable,
    String excluded, {
    List<ChatMessage> history = const [],
    List<DraftClassroomQuote> quotes = const [],
  }) => cases.add((
    kind: kind,
    question: question,
    requiredRefs: requiredRefs,
    acceptable: acceptable,
    excluded: excluded,
    history: history,
    quotes: quotes,
  ));

  for (final (i, topic) in topics.indexed) {
    final id = cues[i].id;
    for (final question in [
      '什么是${topic.term}？',
      '${topic.term}的要点是什么？',
      '课堂怎么解释${topic.term}？',
      '概念辨析：${topic.term}',
      '我没听懂，${topic.alternate}是什么意思？',
      '解释${topic.alternate}，先给出课堂里的关键信息。',
    ]) {
      add('concept', question, {id}, topic.acceptable, topic.excluded);
    }
    add(
      'selection',
      '只解释我选中的这句，不需要复述全文。',
      {id},
      topic.acceptable,
      topic.excluded,
      quotes: [
        DraftClassroomQuote.capture(
          snippetId: id,
          source: topic.original,
          codeUnitStart: 0,
          codeUnitEnd: topic.original.length,
        ),
      ],
    );
    add(
      'followUp',
      i.isOdd ? '为什么？' : '那为什么要这样设计？',
      {id},
      topic.acceptable,
      topic.excluded,
      history: [
        ChatMessage(role: 'user', content: '什么是${topic.term}？'),
        ChatMessage(
          role: 'assistant',
          content: '上轮解释。',
          requestEvidence: RequestEvidence(
            classroom: ClassroomEvidenceBinding(
              classroomId: 'fixture',
              citations: [id],
            ),
          ),
        ),
      ],
    );
    final time = cues[i].startedAt;
    final minute = time.minute.toString().padLeft(2, '0');
    add(
      'time',
      '${time.hour}:$minute 的例子讲了什么？',
      {id},
      topic.acceptable,
      '不能把下一个时段的课题归到这个时间。',
    );
  }

  for (final query in [
    '附近哪里有猫咖？',
    '帮我想一道晚餐菜',
    '给我讲个海豹笑话',
    '今天适合穿雨衣吗？',
    '推荐一朵适合送人的花',
    '台北有几条地铁线？',
    'Tell me a joke about a penguin',
    '帮我想周末野餐菜单',
    '夕阳照片用什么颜色好',
    '怎么挑一支口红？',
  ]) {
    add('unrelated', query, {}, '可直接回应生活问题。', '不得加入任何课堂原文或派生证据。');
  }

  for (var i = 0; i < topics.length - 1; i += 2) {
    add(
      'comparison',
      '${topics[i].term}与${topics[i + 1].term}的区别是什么？',
      {cues[i].id, cues[i + 1].id},
      '分别说明两个对象，不强加不存在的联系。',
      '不能只给一侧或把两个概念混为一谈。',
    );
  }
  add('review', '总结前十分钟', {'C1', 'C2', 'C3'}, '只按开头范围整理。', '不能把第四个主题提前。');

  test('labeled synthetic classroom retrieval benchmark (106 scenarios)', () {
    final hitsByKind = <String, (int, int)>{};
    expect(cases, hasLength(106));
    for (final item in cases) {
      final plan = ClassroomQueryPlan.build(
        item.question,
        snapshot: lecture,
        classroomId: 'fixture',
        history: item.history,
        hasExplicitQuote: item.quotes.isNotEmpty,
      );
      final output = ClassroomContext.build(
        lecture,
        item.question,
        plan: plan,
        quotes: item.quotes,
        askedAt: origin.add(const Duration(minutes: 40)),
      );
      final picked = output.snippets.map((snippet) => snippet.citation).toSet();
      if (item.requiredRefs.isEmpty) {
        expect(picked, isEmpty, reason: '${item.question}：${item.excluded}');
        continue;
      }
      if (item.kind == 'time' || item.kind == 'review')
        expect(picked, item.requiredRefs, reason: item.question);
      final hits = picked.intersection(item.requiredRefs).length;
      final previous = hitsByKind[item.kind] ?? (0, 0);
      hitsByKind[item.kind] = (
        previous.$1 + hits,
        previous.$2 + item.requiredRefs.length,
      );
    }
    for (final (kind, (observed, required)) in hitsByKind.entries.map(
      (entry) => (entry.key, entry.value),
    )) {
      expect(
        observed / required,
        greaterThanOrEqualTo(.90),
        reason: '$kind evidence Recall@budget: $observed/$required',
      );
    }
  });
}
