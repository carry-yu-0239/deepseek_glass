import 'dart:async';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/application/conversation_sources.dart';
import 'package:deepseek_glass/application/generation_attempt.dart';
import 'package:deepseek_glass/application/generation_runtime.dart';
import 'package:deepseek_glass/application/send_queue.dart';
import 'package:deepseek_glass/application/session_drafts.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/reply_failure.dart';
import 'package:deepseek_glass/models/request_evidence.dart';
import 'package:deepseek_glass/models/workspace.dart';
import 'package:deepseek_glass/services/knowledge_access.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

SendSubmission submit(ChatSession owner, List<PlatformFile> files) =>
    SendSubmission(
      id: 'submitted',
      owner: owner,
      submittedText: ' original ',
      files: files,
      references: const [],
      quotes: const [],
      messageQuotes: const [],
      quoteEvidence: RequestEvidence(),
      excluded: const {},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('completion consumes only the captured owner and matching draft', () {
    final drafts = SessionDrafts();
    final owner = ChatSession(id: 'a');
    final first = PlatformFile(name: 'first.txt', size: 1);
    final files = [first];
    final submission = submit(owner, files);
    drafts['a'].remember(' original ', files, {});
    drafts['b'].remember('untouched', [], {});
    files.clear();
    expect(submission.files.single, same(first));
    drafts['a'].appendDictation('new');
    final sent = submission.commit(
      null,
      authorized: () => true,
      consume: () {
        expect(drafts.consume(submission), isFalse);
      },
    );
    expect(owner.messages.single, same(sent));
    expect(sent!.content, 'original');
    expect(drafts['a'].text, ' original  new');
    drafts['a'].remember(' original ', [], {});
    expect(drafts.consume(submission), isFalse);
    drafts['a'].remember(' original ', [first], {});
    expect(drafts.consume(submission), isTrue);
    expect(drafts['a'].isEmpty, isTrue);
    expect(drafts['b'].text, 'untouched');
  });

  test('denied commit preserves draft and conversation', () {
    final owner = ChatSession(id: 'a');
    final submission = submit(owner, []);
    final sent = submission.commit(
      null,
      authorized: () => false,
      consume: () => fail('denied send consumed draft'),
    );
    expect(sent, isNull);
    expect(owner.messages, isEmpty);
  });

  test(
    'unresolved references survive save until explicit project deletion',
    () {
      final drafts = SessionDrafts();
      final draft = drafts['a'];
      draft.restore(DraftSnapshot(references: ['one', 'missing']), []);
      draft.resolve([
        WorkspaceFile(
          id: 'one',
          name: 'one.txt',
          size: 2,
          addedAt: DateTime.utc(2025),
        ),
      ]);
      expect(draft.snapshot().references, ['one', 'missing']);
      expect(draft.snapshot(omitReferences: {'one'}).references, ['missing']);
      expect(drafts.referencesAny({'one'}), isTrue);
      drafts.prune((_) => true);
      expect(draft.snapshot().references, ['missing']);
      drafts.prune((_) => true, includeMissing: true);
      expect(draft.snapshot().isEmpty, isTrue);
    },
  );

  testWidgets('backgrounding cancels deferred sends before timeout', (
    tester,
  ) async {
    final queue = SendQueue();
    final submission = submit(ChatSession(id: 'a'), []);
    final result = queue.defer(submission, () {});
    await tester.pump(const Duration(seconds: 2));
    expect(queue.deferredFor('a')!.seconds.value, 1);
    queue.revokeDeferred();
    await tester.pump();
    expect(await result, isFalse);
    expect(queue.count, 0);
    queue.dispose();
  });

  test(
    'revocation during pending save prevents HTTP dispatch of a sealed source',
    () async {
      var workspace = WorkspaceSnapshot(
        files: [
          WorkspaceFile(
            id: 'source',
            name: 'private.txt',
            size: 10,
            addedAt: DateTime.utc(2025),
          ),
        ],
      );
      final sources = ConversationSources(
        alive: () => true,
        readKnowledge: () async => [],
        knowledgeAccess: KnowledgeAccess(
          findSession: (_) => null,
          allows: (_, _) => false,
        ),
        workspaceReady: () => true,
        workspace: () => workspace,
        projectAvailable: (_) => true,
        snapshot: (_) => null,
        readFailed: (_) => false,
      );
      final owner = ChatSession(id: 'a')
        ..messages.add(
          ChatMessage(
            role: 'user',
            content: 'private excerpt',
            requestEvidence: RequestEvidence(workspaceIds: ['source']),
          ),
        );
      final attempt = GenerationAttempt(
        session: owner,
        questionIndex: 0,
        key: 'fake',
        credential: () => 'fake',
        writable: () => true,
        ownsSession: () => true,
        sources: sources,
        requestSettings: const GenerationSettings(),
      );
      expect(attempt.canPrepare, isTrue);
      final (:request, :assistant) = attempt.prepare(null);
      expect(request.proof.workspaceIds, contains('source'));
      expect(attempt.canDispatch(request.proof), isTrue);
      final runtime = GenerationRuntime(checkpointHistory: () async => true);
      addTearDown(runtime.dispose);
      final pending = Completer<void>();
      var calls = 0;
      final operation = runtime.execute(
        session: owner,
        client: DeepSeekClient(
          client: MockClient((_) async {
            calls++;
            return http.Response('', 500);
          }),
        ),
        assistant: assistant,
        history: request.history,
        prefix: null,
        sealedPrefix: request.sealedPrefix,
        requestSettings: attempt.requestSettings,
        key: 'fake',
        sourcePrompt: null,
        alive: () => true,
        showStreaming: () => false,
        canDispatch: () => attempt.canDispatch(request.proof),
        savePending: () => pending.future,
        onStart: () => owner.messages.add(assistant),
        markDirty: () {},
        onRegistered: () {},
        onTitleChanged: () {},
        recordUsage: (_) {},
        onRefresh: () {},
        onFinalized: () {},
        afterFinalSave: () {},
      );
      expect(owner.messages.last.status, MessageStatus.pending);
      workspace = const WorkspaceSnapshot();
      pending.complete();
      await operation;
      expect(calls, 0);
      expect(assistant.failure?.kind, ReplyFailureKind.scopeChanged);
    },
  );
}
