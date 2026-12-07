import 'package:deepseek_glass/api/request_policy.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/message_quote.dart';
import 'package:deepseek_glass/models/request_evidence.dart';
import 'package:deepseek_glass/services/chat_artifact_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final request = RequestPolicy(
    allowedWorkspaceIds: const {},
    projectId: null,
    hasMessageSource: (_) => true,
  );
  ChatMessage entry(
    String role,
    String label, {
    RequestEvidence? proof,
    String? classroom,
    bool revoked = false,
  }) => ChatMessage(
    role: role,
    id: label,
    content: label,
    versionId: 'v1',
    requestEvidence: proof,
    classroomEvidence: classroom,
    workspaceSourceRevoked: revoked,
  );

  Set<String> ids(ChatArtifactPolicy policy, List<ChatMessage> messages) =>
      policy.eligible(ChatSession(messages: messages)).map((m) => m.id).toSet();

  test('does not export revoked legacy descendants or referenced excerpts', () {
    final policy = ChatArtifactPolicy(request: request);
    expect(
      ids(policy, [
        entry('user', 'ordinary'),
        entry('assistant', 'ordinary-answer'),
        entry('user', 'revoked', revoked: true),
        entry('assistant', 'revoked-answer', proof: RequestEvidence()),
        entry('user', 'legacy-question'),
        entry('assistant', 'unproven-descendant'),
        entry(
          'user',
          'stale-quote',
          proof: RequestEvidence(
            messageSources: const [MessageOrigin('revoked-answer', 'v1')],
          ),
        ),
        entry('assistant', 'stale-answer', proof: RequestEvidence()),
        entry('user', 'clean'),
        entry('assistant', 'clean-answer', proof: RequestEvidence()),
      ]),
      {
        'ordinary',
        'ordinary-answer',
        'legacy-question',
        'clean',
        'clean-answer',
      },
    );
  });

  test('requires live exact classroom evidence for a classroom pair', () {
    final q = entry(
      'user',
      'classroom-q',
      classroom: 'protected classroom raw',
    );
    final a = entry(
      'assistant',
      'classroom-a',
      proof: RequestEvidence(
        classroom: ClassroomEvidenceBinding(
          classroomId: 'c',
          citations: ['C1'],
        ),
      ),
    );
    expect(ids(ChatArtifactPolicy(request: request), [q, a]), isEmpty);
    final policy = ChatArtifactPolicy(
      request: request,
      classroomQuestion: (question) => identical(question, q),
      classroomReply: (question, answer) =>
          identical(question, q) && identical(answer, a),
    );
    expect(ids(policy, [q, a]), {'classroom-q', 'classroom-a'});
  });
}
