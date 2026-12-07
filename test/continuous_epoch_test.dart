import 'dart:convert';
import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/api/prepared_wire_request.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/usage.dart';
import 'package:deepseek_glass/services/classroom/continuous_epoch.dart';
import 'package:deepseek_glass/services/classroom/continuous_trial.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final start = DateTime.utc(2026, 12, 7, 1);

ContinuousRange slice(int i, {DateTime? available}) => ContinuousRange.capture(
  classroomId: 'course',
  id: 'C$i',
  version: '1',
  kind: ContinuousEvidenceKind.transcript,
  raw: '相干数据🧪$i',
  start: 0,
  end: 5,
  eventId: 'event-$i',
  availableAt: available ?? start,
  capturedEnd: start.subtract(Duration(minutes: i)),
);

ContinuousGrant grant(
  Iterable<ContinuousRange> slices, {
  bool enabled = true,
  bool transcript = true,
  String owner = 'owner',
}) => ContinuousGrant(
  ownerId: owner,
  classroomId: 'course',
  consentId: 'explicit-test',
  approvedExperiment: enabled,
  transcript: transcript,
  permitted: slices.map((range) => range.source),
);

PreparedWireRequest packet(
  List<Map<String, dynamic>> previous,
  String question,
  List<ContinuousRange> evidence, {
  String model = 'deepseek-flash',
  bool tools = false,
}) => PreparedWireRequest.capture({
  'model': model,
  'stream': true,
  'max_tokens': 4096,
  'system': '只处理当前问题，引用课堂原文。',
  'messages': [
    ...previous,
    {
      'role': 'user',
      'content': [
        if (evidence.isNotEmpty) continuousEvidenceBlock(evidence),
        {'type': 'text', 'text': question},
      ],
    },
  ],
  if (tools)
    'tools': [
      {'type': 'deepseek_web_search'},
    ],
});

Matcher rejects(ContinuousFallback reason) => throwsA(
  isA<ContinuousRejected>().having((e) => e.reason, 'reason', reason),
);

void main() {
  test(
    'transport uses byte-for-byte snapshot, with no credential in body',
    () async {
      PreparedWireRequest? sealed;
      final client = DeepSeekClient(
        client: MockClient((request) async {
          expect(request.body, sealed!.body);
          expect(request.bodyBytes.length, sealed!.byteCount);
          expect(request.headers['x-api-key'], 'mock-credential-unused');
          expect(sealed!.body, isNot(contains('mock-credential-unused')));
          return http.Response(
            'data: {"type":"message_stop"}\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      )..onPreparedRequest = (value) => sealed = value;
      addTearDown(client.close);
      await client
          .streamReply(
            apiKey: 'mock-credential-unused',
            thinking: false,
            webSearch: false,
            history: [ChatMessage(role: 'user', content: '含有中文与 🧪')],
          )
          .drain<void>();
      expect(sealed!.hash.length, 64);
      expect(jsonDecode(sealed!.messages.single)['content'], '含有中文与 🧪');
    },
  );

  test(
    'append the actual first through thirtieth turns without shifting the wire prefix',
    () {
      final evidence = List.generate(30, (index) => slice(index + 1));
      final auth = grant(evidence);
      final epoch = ContinuousEpoch(grant: auth);
      final history = <Map<String, dynamic>>[];
      PreparedWireRequest? prior;
      for (var i = 0; i < 30; i++) {
        final newest = evidence[i];
        final req = packet(history, '真实问题 $i', [newest]);
        if (prior != null)
          expect(req.extendsPrefix(prior.profile, prior.messages), isTrue);
        final attempt = epoch.begin(
          grant: auth,
          request: req,
          actualSentRanges: [newest],
          questionAt: start,
          conservativelyEstimatedInput: 900 + i * 300,
        );
        expect(identical(epoch.authorizeDispatch(auth, attempt), req), isTrue);
        expect(epoch.authorizeDispatch(auth, attempt).hash, req.hash);
        final assistant = <String, dynamic>{
          'role': 'assistant',
          'content': '从原文得到的实际回覆 $i',
        };
        epoch.commit(auth, attempt, assistant, completedWithoutTool: true);
        history.add(jsonDecode(req.messages.last) as Map<String, dynamic>);
        history.add(assistant);
        prior = req;
        if ([1, 5, 15, 30].contains(i + 1)) {
          expect(epoch.committedMessageCount, (i + 1) * 2);
          expect(epoch.committedRangeCount, i + 1);
        }
      }
      expect(epoch.unsent(evidence), isEmpty);
      final late = slice(4, available: start.add(const Duration(minutes: 1)));
      // The same exact range is not retransmitted because an event was retried.
      expect(epoch.unsent([late]), isEmpty);
    },
  );

  test(
    'failed and late inputs stay eligible; cutoffs, credentials and expiry fail closed',
    () {
      final first = slice(5);
      final late = slice(2, available: start.add(const Duration(seconds: 1)));
      final auth = grant([first, late]);
      final epoch = ContinuousEpoch(grant: auth, hardInputCap: 1200);
      final req = packet([], '请解释这个概念', [first]);
      final pending = epoch.begin(
        grant: auth,
        request: req,
        actualSentRanges: [first],
        questionAt: start,
        conservativelyEstimatedInput: 900,
      );
      epoch.abandon(pending);
      expect(epoch.committedRangeCount, 0);
      expect(epoch.unsent([first, late]), [first, late]);
      expect(
        () => epoch.begin(
          grant: auth,
          request: req,
          actualSentRanges: [first],
          questionAt: start,
          conservativelyEstimatedInput: 1201,
        ),
        rejects(ContinuousFallback.overflow),
      );
      expect(
        () => epoch.begin(
          grant: auth,
          request: packet([], '问题', [late]),
          actualSentRanges: [late],
          questionAt: start,
          conservativelyEstimatedInput: 900,
        ),
        rejects(ContinuousFallback.incompatible),
      );
      expect(
        () => epoch.begin(
          grant: auth,
          request: req,
          actualSentRanges: [late],
          questionAt: start.add(const Duration(seconds: 2)),
          conservativelyEstimatedInput: 900,
        ),
        rejects(ContinuousFallback.incompatible),
      );
      final approved = epoch.begin(
        grant: auth,
        request: req,
        actualSentRanges: [first],
        questionAt: start,
        conservativelyEstimatedInput: 900,
      );
      expect(
        () => epoch.authorizeDispatch(
          grant([first], transcript: false),
          approved,
        ),
        rejects(ContinuousFallback.revoked),
      );
      expect(epoch.isInvalid, isTrue);
      expect(epoch.committedRangeCount, 0);
    },
  );

  test(
    'research A/B requires actual usage, all four arms, and independent measurements',
    () {
      final samples = [
        for (final n in [1, 5, 15, 30])
          for (final arm in TrialArm.values)
            TrialSample(
              arm: arm,
              turns: n,
              fixtureId: 'synthetic-structure',
              usage: DeepSeekUsageRecord(
                id: '$n-$arm',
                model: 'deepseek-flash',
                startedAt: start,
                reportedAt: start,
                uncachedInput: 12000,
                output: 400,
                complete: true,
              ),
              firstText: const Duration(milliseconds: 400),
              bytes: n * 2500,
              checkedClaims: 10,
              supportedClaims: 10,
            ),
      ];
      expect(
        evaluateContinuousTrial(samples, evidence: TrialEvidence.synthetic),
        ContinuousTrialOutcome.syntheticOnly,
      );
      expect(
        evaluateContinuousTrial(
          samples.take(5),
          evidence: TrialEvidence.providerMeasured,
        ),
        ContinuousTrialOutcome.insufficientMeasurements,
      );
      expect(
        evaluateContinuousTrial(
          samples,
          evidence: TrialEvidence.providerMeasured,
        ),
        ContinuousTrialOutcome.notWorthEnabling,
      );
    },
  );
}
