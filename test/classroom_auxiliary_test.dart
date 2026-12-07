import 'dart:async';
import 'dart:convert';

import 'package:deepseek_glass/services/classroom/auxiliary_prompts.dart';
import 'package:deepseek_glass/services/classroom/auxiliary_tasks.dart';
import 'package:flutter_test/flutter_test.dart';

final source = AuxiliarySource(
  ref: 'C1',
  version: 'stable',
  text: '原始学生资料：两段锁协议。',
);
final doc = AuxiliarySource(ref: 'D1.1', version: 'stable', text: '课件原文，主码。');

ClassroomAuxGrant grant(
  ClassroomAuxTask task, {
  String revision = 'approved',
}) => ClassroomAuxGrant(
  ownerId: 'owner',
  roomId: 'room',
  revision: revision,
  tasks: [task],
  permitted: [source, doc],
);

ClassroomAuxInput input(
  ClassroomAuxTask task, {
  List<String> required = const [],
  bool explicit = false,
}) => ClassroomAuxInput(
  ownerId: 'owner',
  roomId: 'room',
  task: task,
  sources: [source, doc],
  requiredRefs: required,
  question: '这一步是什么？',
  userRequested: explicit,
);

Map<String, Object?> planner() => {
  'schemaVersion': 1,
  'intent': 'follow_up',
  'flags': ['concept'],
  'resolvedQuery': '两段锁',
  'entities': ['锁'],
  'queries': ['两段锁'],
  'anchors': [
    {'kind': 'recent', 'lookbackSec': 30},
  ],
  'sourceHints': ['transcript'],
  'topicIds': [],
  'documentIds': [],
  'requiredRefs': [],
  'coverage': 'focused',
  'uncertainty': null,
};

Future<AuxiliaryResult> evaluate(
  ClassroomAuxTask task,
  Object body, {
  List<String> required = const [],
  bool explicit = false,
}) => const ClassroomAuxRunner().run(
  input: input(task, required: required, explicit: explicit),
  currentGrant: () => grant(task),
  transport: (_, _) async => body is String ? body : jsonEncode(body),
);

void main() {
  test(
    'all eight prompts are registered; lack of purpose consent never contacts transport',
    () async {
      expect(
        classroomAuxiliaryPrompts.keys,
        containsAll([1, 2, 3, 4, 5, 6, 7, 8]),
      );
      var called = false;
      final result = await const ClassroomAuxRunner().run(
        input: input(ClassroomAuxTask.planner),
        currentGrant: () => grant(ClassroomAuxTask.correction),
        transport: (_, _) async {
          called = true;
          return '{}';
        },
      );
      expect(called, isFalse);
      expect((result as AuxiliaryFallback).reason, 'consent');
    },
  );

  test(
    'planner sends IDs without raw passages, and rejects fabricated references',
    () async {
      final result = await const ClassroomAuxRunner().run(
        input: input(ClassroomAuxTask.planner),
        currentGrant: () => grant(ClassroomAuxTask.planner),
        transport: (prompt, _) async {
          expect(prompt.userData, contains('C1'));
          expect(prompt.userData, isNot(contains(source.text)));
          return jsonEncode(planner());
        },
      );
      expect(result, isA<AuxiliaryValidated>());
      final spoof = planner()..['requiredRefs'] = ['C999'];
      expect(
        await evaluate(ClassroomAuxTask.planner, spoof),
        isA<AuxiliaryFallback>(),
      );
      final excessive = planner()..['queries'] = ['1', '2', '3', '4', '5'];
      expect(
        await evaluate(ClassroomAuxTask.planner, excessive),
        isA<AuxiliaryFallback>(),
      );
    },
  );

  test(
    'late results after permission revision and timed-out tasks fall back',
    () async {
      final result = Completer<String>();
      var revision = 'approved';
      final future = const ClassroomAuxRunner().run(
        input: input(ClassroomAuxTask.planner),
        currentGrant: () => grant(ClassroomAuxTask.planner, revision: revision),
        transport: (_, _) => result.future,
      );
      revision = 'revoked';
      result.complete(jsonEncode(planner()));
      expect((await future as AuxiliaryFallback).reason, 'revoked');
      final cancellationObserved = Completer<void>();
      final timeout = await const ClassroomAuxRunner().run(
        input: input(ClassroomAuxTask.planner),
        currentGrant: () => grant(ClassroomAuxTask.planner),
        timeout: const Duration(milliseconds: 1),
        transport: (_, cancellation) {
          cancellation.then((_) => cancellationObserved.complete());
          return Completer<String>().future;
        },
      );
      expect((timeout as AuxiliaryFallback).reason, 'timeout');
      await cancellationObserved.future.timeout(const Duration(seconds: 1));
    },
  );

  test(
    'reranker preserves required input and only user-requested review accepts prose',
    () async {
      final missing = {
        'ranked': [
          {'id': 'D1.1', 'relevance': 'high', 'reason': '课件中可查'},
        ],
        'neededRelations': [],
        'insufficient': false,
      };
      expect(
        await evaluate(ClassroomAuxTask.reranker, missing, required: ['C1']),
        isA<AuxiliaryFallback>(),
      );
      expect(
        await evaluate(ClassroomAuxTask.reranker, missing, required: ['D1.1']),
        isA<AuxiliaryValidated>(),
      );
      expect(
        await evaluate(ClassroomAuxTask.review, '结论[C99]', explicit: true),
        isA<AuxiliaryFallback>(),
      );
      expect(
        await evaluate(ClassroomAuxTask.review, '结合原文[C1]'),
        isA<AuxiliaryFallback>(),
      );
      expect(
        await evaluate(ClassroomAuxTask.review, '结合原文[C1]', explicit: true),
        isA<AuxiliaryValidated>(),
      );
    },
  );

  test('corrections cannot fabricate ASR offsets or rewrite numbers', () async {
    Object correction(String before, String after, int occurrence) => {
      'suggestions': [
        {
          'rawId': 'D1.1',
          'before': before,
          'after': after,
          'occurrence': occurrence,
          'certainty': 'medium',
          'supportRefs': ['C1'],
          'reason': '参考课程术语',
        },
      ],
      'uncertainties': [],
    };
    expect(
      await evaluate(
        ClassroomAuxTask.correction,
        correction('主码', '主键', 0),
        explicit: true,
      ),
      isA<AuxiliaryValidated>(),
    );
    expect(
      await evaluate(
        ClassroomAuxTask.correction,
        correction('主码', '主键', 1),
        explicit: true,
      ),
      isA<AuxiliaryFallback>(),
    );
    expect(
      await evaluate(
        ClassroomAuxTask.correction,
        correction('主码', '主码=3', 0),
        explicit: true,
      ),
      isA<AuxiliaryFallback>(),
    );
  });
}
