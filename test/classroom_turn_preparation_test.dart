import 'package:deepseek_glass/application/classroom_turn_preparation.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/classroom.dart';
import 'package:deepseek_glass/models/classroom_audio_job.dart';
import 'package:deepseek_glass/models/classroom_turn_manifest.dart';
import 'package:deepseek_glass/models/context_selection.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/request_evidence.dart';
import 'package:deepseek_glass/services/classroom_audio.dart';
import 'package:deepseek_glass/services/classroom_context.dart';
import 'package:deepseek_glass/services/classroom_query_plan.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime second(int value) => DateTime.utc(2026, 12, 7, 1, 0, value);

ClassroomSegment segment(int i, String text) => ClassroomSegment(
  id: 'C${i + 1}',
  text: text,
  startedAt: second(i),
  endedAt: second(i + 1),
);

ClassroomAudioReceipt receipt(int i, String text) => ClassroomAudioReceipt(
  chunkId: 'wav-$i',
  captureEpoch: 'capture',
  captureSeq: i,
  sampleStart: i * 1000,
  sampleEnd: (i + 1) * 1000,
  startedAt: second(i),
  endedAt: second(i + 1),
  segmentIds: ['C${i + 1}'],
  rawText: text,
);

AudioJob job(int i) => AudioJob(
  classroomId: 'room',
  captureEpoch: 'capture',
  captureSeq: i,
  chunkId: 'wav-$i',
  sampleStart: i * 1000,
  sampleEnd: (i + 1) * 1000,
  startedAt: second(i),
  endedAt: second(i + 1),
  byteLength: 2044,
  expiresAt: second(120),
);

({bool invalidSelection, ClassroomPreparedEvidence? evidence}) prepare(
  ClassroomSnapshot snapshot,
  String question, {
  Set<ContextSource> excluded = const {},
  List<DraftClassroomQuote> quotes = const [],
  List<ChatMessage> history = const [],
  Set<String> allowedWorkspaceIds = const {},
  String? captureToken,
  ClassroomCaptureFence? fence,
  List<AudioJob> queue = const [],
  int? queuePending,
}) => ClassroomTurnPreparation.prepare(
  snapshot: snapshot,
  question: question,
  askedAt: second(3),
  roomId: 'room',
  excluded: excluded,
  quotes: quotes,
  history: history,
  allowedWorkspaceIds: allowedWorkspaceIds,
  needsLive: ClassroomTurnPreparation.needsLive(question, excluded),
  captureToken: captureToken,
  fence: fence,
  queue: queue,
  queuePending: queuePending,
);

void main() {
  test(
    'unrelated questions stay ordinary; live cues respect transcript exclusion',
    () {
      final snapshot = ClassroomSnapshot(
        segments: [segment(0, '直接存储器访问需要独立控制器。')],
      );
      final ordinary = prepare(snapshot, '明天晚上去哪里吃饭？');
      expect(ordinary, (invalidSelection: false, evidence: null));
      for (final question in [
        '刚刚老师说了什么？',
        'What was just said?',
        'Review the last 5 minutes',
      ]) {
        expect(ClassroomTurnPreparation.needsLive(question, {}), isTrue);
        expect(
          ClassroomTurnPreparation.needsLive(question, {
            ContextSource.transcript,
          }),
          isFalse,
        );
      }
      expect(ClassroomTurnPreparation.needsLive('复习整堂课', {}), isFalse);
    },
  );

  test('explicit Unicode source retains D1.2 and the original wire block', () {
    const original = '前缀 <α&> 后缀';
    final snapshot = ClassroomSnapshot(
      nextDocument: 2,
      segments: [segment(0, 'TRANSCRIPT_MARKER')],
      documents: [
        ClassroomDocument(
          id: 'D1',
          name: '讲义',
          addedAt: second(0),
          chunks: const ['DOC_MARKER', original],
        ),
      ],
    );
    final quote = DraftClassroomQuote.capture(
      snippetId: 'D1.2',
      source: original,
      codeUnitStart: original.indexOf('<'),
      codeUnitEnd: original.indexOf('>') + 1,
    );
    const excluded = {ContextSource.classroomFiles, ContextSource.transcript};
    const text = '请解释我选中的内容';
    final result = prepare(snapshot, text, excluded: excluded, quotes: [quote]);
    expect(result.invalidSelection, isFalse);
    final evidence = result.evidence!;
    final baselineSnapshot = ClassroomSnapshot(
      documents: [
        ClassroomDocument(
          id: 'D1',
          name: '讲义',
          addedAt: second(0),
          chunks: const ['', original],
        ),
      ],
      nextDocument: 2,
    );
    final legacyContext = ClassroomContext.build(
      baselineSnapshot,
      text,
      askedAt: second(3),
      plan: ClassroomQueryPlan.build(
        text,
        snapshot: baselineSnapshot,
        classroomId: 'room',
        hasExplicitQuote: true,
      ),
      quotes: [quote],
    );
    expect(evidence.coverage, isNull);
    expect(evidence.binding.toJson(), {
      'classroomId': 'room',
      'citations': ['D1.2'],
    });
    expect(evidence.manifest.toJson(), legacyContext.manifest('room').toJson());
    expect(evidence.wire, legacyContext.userContent);
    expect(evidence.wire, contains(r'\u003cα\u0026\u003e'));
    expect(evidence.wire, isNot(contains('DOC_MARKER')));
    expect(evidence.wire, isNot(contains('TRANSCRIPT_MARKER')));

    final missing = prepare(
      ClassroomSnapshot(
        documents: [
          ClassroomDocument(
            id: 'D1',
            name: '讲义',
            addedAt: second(0),
            chunks: const ['DOC_MARKER', '改变前缀 <α&> 后缀'],
          ),
        ],
      ),
      text,
      excluded: excluded,
      quotes: [quote],
    );
    expect(missing, (invalidSelection: true, evidence: null));
  });

  test(
    'late audio completion cannot cross the sample fence or wall-time cutoff',
    () {
      const stable = '老师刚才讨论了同步总线的公共时钟。';
      const tooLate = '老师刚才讨论了 UNSEALED_MARKER。';
      const future = '老师刚才讨论了 FUTURE_MARKER。';
      final snapshot = ClassroomSnapshot(
        segments: [segment(0, stable), segment(2, tooLate), segment(3, future)],
        audioReceipts: [
          receipt(0, stable),
          receipt(2, tooLate),
          receipt(3, future),
        ],
      );
      final evidence = prepare(
        snapshot,
        '刚才老师说了什么？',
        captureToken: 'capture',
        fence: const ClassroomCaptureFence('capture', 2000, 2800),
        queue: [job(1), job(3)],
        queuePending: 2,
      ).evidence!;
      expect(evidence.binding.citations, {'C1'});
      expect(evidence.wire, isNot(contains('UNSEALED_MARKER')));
      expect(evidence.wire, isNot(contains('FUTURE_MARKER')));
      expect(evidence.coverage!.pendingBeforeCutoff, 1);
      expect(evidence.coverage!.queuePending, 2);
      expect(evidence.coverage!.sealedSample, 2000);
      expect(evidence.coverage!.latestMayBeIncomplete, isTrue);
      expect(
        evidence.wire,
        '${evidence.manifest.contextBlock()}\n${evidence.coverage!.evidenceNote}',
      );
    },
  );

  test(
    'history exclusion does not infer a prior topic from archived evidence',
    () {
      final snapshot = ClassroomSnapshot(
        segments: [segment(0, '直接存储器访问有独立控制器。'), segment(1, '这个设计用来调节字体大小。')],
      );
      final history = [
        ChatMessage(role: 'user', content: 'What is DMA?'),
        ChatMessage(
          role: 'assistant',
          content: 'UNVERIFIED_ASSISTANT_PROSE',
          requestEvidence: RequestEvidence(
            workspaceIds: ['handout'],
            classroom: ClassroomEvidenceBinding(
              classroomId: 'room',
              citations: ['C1'],
            ),
          ),
        ),
      ];
      const followUp = 'Why was it designed like that?';
      final allowed = prepare(
        snapshot,
        followUp,
        history: history,
        allowedWorkspaceIds: {'handout'},
      ).evidence!;
      expect(allowed.binding.citations, {'C1'});
      expect(allowed.wire, isNot(contains('UNVERIFIED_ASSISTANT_PROSE')));
      for (final removed in [
        prepare(snapshot, followUp, history: history),
        prepare(
          snapshot,
          followUp,
          history: history,
          allowedWorkspaceIds: {'handout'},
          excluded: {ContextSource.history},
        ),
      ]) {
        expect(removed.evidence!.binding.citations, isEmpty);
        expect(removed.evidence!.wire, isEmpty);
      }
    },
  );

  test(
    'replay requires exact evidence, scope, project and workspace proof',
    () {
      const raw = '授权资料：直接存储器访问。';
      final snapshot = ClassroomSnapshot(
        segments: [segment(0, raw), segment(1, '分支创建之后才出现')],
        nextSegment: 3,
      );
      final prepared = prepare(
        snapshot,
        '刚才老师说了什么？',
        quotes: [
          DraftClassroomQuote.capture(
            snippetId: 'C1',
            source: raw,
            codeUnitStart: 0,
            codeUnitEnd: raw.length,
          ),
        ],
      ).evidence!;
      ClassroomReplayPolicy policy({
        ClassroomSnapshot? cached,
        ClassroomBinding? binding,
        bool readFailed = false,
        bool classroomMode = true,
        String room = 'room',
      }) => ClassroomReplayPolicy(
        roomId: room,
        classroomMode: classroomMode,
        binding: binding,
        cachedSnapshot: cached,
        readFailed: readFailed,
      );

      ChatMessage question({String? wire, ClassroomTurnManifest? manifest}) =>
          ChatMessage(
            role: 'user',
            content: '刚才老师说了什么？',
            classroomManifest: manifest ?? prepared.manifest,
            classroomEvidence: wire ?? prepared.wire,
            classroomCoverage: prepared.coverage,
            classroomInput: prepared.binding,
          );

      final permitted = policy(cached: snapshot);
      expect(permitted.allowsQuestion(question()), isTrue);
      expect(
        permitted.allowsQuestion(question(wire: '${prepared.wire} extra')),
        isFalse,
      );
      final legacy = ClassroomTurnManifest(
        roomId: 'room',
        promptVersion: prepared.manifest.promptVersion - 1,
        taskPreset: prepared.manifest.taskPreset,
        excerpts: prepared.manifest.excerpts,
      );
      expect(permitted.allowsQuestion(question(manifest: legacy)), isFalse);
      expect(
        policy(cached: snapshot, readFailed: true).allowsQuestion(question()),
        isFalse,
      );
      expect(
        policy(
          cached: snapshot,
          room: 'another-room',
        ).allowsQuestion(question()),
        isFalse,
      );
      expect(
        policy(
          cached: snapshot,
          classroomMode: false,
        ).allowsQuestion(question()),
        isFalse,
      );
      final replaced = policy(
        cached: ClassroomSnapshot(
          segments: [segment(0, '同样的编号，内容已替换'), segment(1, '分支创建之后才出现')],
        ),
      );
      expect(replaced.hasEvidence(prepared.binding), isTrue);
      expect(replaced.allowsQuestion(question()), isFalse);
      expect(policy().hasEvidence(prepared.binding), isFalse);

      final pinned = policy(
        cached: snapshot,
        binding: const ClassroomBinding.live(
          'room',
        ).inherit(const ClassroomSnapshot(nextSegment: 2)),
      );
      expect(
        pinned.hasEvidence(
          ClassroomEvidenceBinding(classroomId: 'room', citations: ['C2']),
        ),
        isFalse,
      );
      expect(
        pinned.hasEvidence(
          ClassroomEvidenceBinding(classroomId: 'room', citations: ['C1']),
        ),
        isTrue,
      );

      final reply = ChatMessage(
        role: 'assistant',
        content: 'Answer',
        classroomManifest: prepared.manifest,
        generationScopeRecorded: true,
        generationProjectId: 'project',
        requestEvidence: RequestEvidence(
          workspaceIds: ['handout'],
          classroom: prepared.binding,
        ),
      );
      for (final (project, workspace, expected) in [
        ('project', {'handout'}, true),
        ('project', <String>{}, false),
        ('another-project', {'handout'}, false),
      ]) {
        expect(
          permitted.allowsReply(
            question(),
            reply,
            projectId: project,
            workspaceAllows: workspace.containsAll,
          ),
          expected,
        );
      }
    },
  );
}
