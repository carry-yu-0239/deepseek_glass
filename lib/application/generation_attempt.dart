import 'dart:async';

import '../api/request_policy.dart';
import '../models/chat_message.dart';
import '../models/context_selection.dart';
import '../models/generation_settings.dart';
import '../models/project_citation.dart';
import '../models/reply_failure.dart';
import '../models/request_evidence.dart';
import '../models/workspace.dart';
import '../services/project_retrieval.dart';
import '../storage/classroom_store.dart';
import 'conversation_sources.dart';
import 'generation_request_preparation.dart';

/// Captures the specific question, credential and project for a single
/// generation. The active tab is never consulted to authorize a request.
final class GenerationAttempt {
  GenerationAttempt({
    required this.session,
    required this.questionIndex,
    required String key,
    required this.credential,
    required this.writable,
    required this.ownsSession,
    required ConversationSources sources,
    required this.requestSettings,
    this.prefix,
    List<ProjectCitation>? exactProjectEvidence,
  }) : lastQuestion = session.messages[questionIndex],
       _sources = sources,
       scope = RequestScope(session, key, sources),
       exact = exactProjectEvidence ?? prefix?.projectCitations;

  final ChatSession session;
  final int questionIndex;
  final ChatMessage lastQuestion;
  final ChatMessage? prefix;
  final ConversationSources _sources;
  final RequestScope scope;
  final String? Function() credential;
  final bool Function() writable, ownsSession;
  final GenerationSettings requestSettings;
  final List<ProjectCitation>? exact;
  final gate = Completer<void>();
  List<ProjectExcerpt> _excerpts = const [];
  ReplyFailure? _preflightFailure;
  bool _cancelledDuringPreparation = false;

  bool get classroom => lastQuestion.classroomEvidence != null;
  bool get ownsQuestion =>
      ownsSession() &&
      session.messages.length > questionIndex &&
      identical(session.messages[questionIndex], lastQuestion);
  bool get _quotesAllowed =>
      lastQuestion.messageQuotes.isEmpty ||
      _sources.messageQuoteEvidence(session, lastQuestion.messageQuotes) !=
          null;

  bool get canPrepare {
    final prefix = this.prefix;
    final policy = _sources.policyFor(session);
    return policy.allowsQuestion(lastQuestion) &&
        _quotesAllowed &&
        _sources.classroomEvidenceAvailable(
          session,
          lastQuestion.classroomInput,
        ) &&
        (prefix == null ||
            (classroom
                ? _sources.classroomReplyAvailable(
                    session,
                    lastQuestion,
                    prefix,
                  )
                : policy.allowsReply(prefix)));
  }

  // No asynchronous gap for requests without retrieval.
  Future<void>? retrieveIfNeeded(
    ProjectRetrieval retrieval,
    Future<void> Function() save,
    void Function() register,
  ) {
    final project = scope.projectId;
    final exact = this.exact;

    final explicitFiles = explicitWorkspaceSources(lastQuestion);
    final projectFiles =
        project == null ||
            classroom ||
            exact?.isEmpty == true ||
            lastQuestion.excludedContext.contains(ContextSource.project)
        ? const <WorkspaceFile>[]
        : _sources
              .workspace()
              .filesFor(project, includeGlobal: false)
              .where(
                (file) =>
                    !explicitFiles.contains(file.id) &&
                    ClassroomStore.supportsDocumentExtraction(
                      file.extension,
                      file.size,
                    ),
              )
              .toList();

    if (project != null &&
        projectFiles.isNotEmpty &&
        lastQuestion.content.trim().isNotEmpty) {
      register();
      return _retrieve(project, projectFiles, explicitFiles, retrieval, save);
    }
    return null;
  }

  Future<void> _retrieve(
    String project,
    List<WorkspaceFile> files,
    Set<String> explicitFiles,
    ProjectRetrieval retrieval,
    Future<void> Function() save,
  ) async {
    bool active() =>
        writable() &&
        ownsQuestion &&
        scope.matches(credential()) &&
        !gate.isCompleted;
    try {
      await save();
      if (active()) {
        _excerpts = await retrieval.retrieve(
          projectId: project,
          candidates: files,
          query: lastQuestion.content,
          authorized: active,
          exclude: explicitFiles,
          exact: exact,
        );
      }
      if (gate.isCompleted) {
        _cancelledDuringPreparation = true;
      } else if (!active()) {
        _preflightFailure = ReplyFailure(ReplyFailureKind.scopeChanged);
      }
    } catch (_) {
      _preflightFailure = ReplyFailure(ReplyFailureKind.storage);
    }
  }

  ({GenerationRequestPreparation request, ChatMessage assistant}) prepare(
    ChatMessage? previousReply,
  ) {
    final prepared = prepareGenerationRequest(
      question: lastQuestion,
      historyThroughQuestion: session.messages.take(questionIndex + 1),
      policy: _sources.policyFor(session),
      settings: requestSettings,
      excerpts: _excerpts,
      exactProjectEvidence: exact,
      quoteContext: () =>
          _sources.quoteContext(session, lastQuestion.messageQuotes),
      prefix: prefix,
      preflightFailure: _preflightFailure,
      cancelledDuringPreparation: _cancelledDuringPreparation,
    );
    final failure = prepared.failure;

    final assistant = ChatMessage(
      id: previousReply?.id,
      previousReplies: [
        ...?previousReply?.previousReplies,
        if (previousReply != null) ReplyVersion.freeze(previousReply),
      ],
      role: 'assistant',
      content: prefix?.content ?? '',
      status: _cancelledDuringPreparation
          ? MessageStatus.interrupted
          : failure == null
          ? MessageStatus.pending
          : MessageStatus.failed,
      stopReason: _cancelledDuringPreparation ? 'stopped' : null,
      failure: failure,
      projectCitations: prepared.projectCitations,
      contextManifest: prepared.manifest,
      messageQuotes: prepared.canDispatch
          ? lastQuestion.messageQuotes
          : const [],
      generation: requestSettings,
      requestEvidence: prepared.proof,
      classroomCoverage: lastQuestion.classroomCoverage,
      classroomManifest: prepared.canDispatch
          ? lastQuestion.classroomManifest
          : null,
      generationProjectId: scope.projectId,
      generationScopeRecorded: true,
      blocks: prefix?.blocks,
      usage: prefix?.usage,
      webCitations: prefix?.webCitations ?? const [],
    );

    return (request: prepared, assistant: assistant);
  }

  /// Called after saving the pending reply. The proof describes what was
  /// included, while the sources reader reflects any intervening revocation.
  bool canDispatch(RequestEvidence proof) {
    if (!scope.matches(credential())) return false;
    final policy = _sources.policyFor(session);
    return policy.allowedWorkspaceIds.containsAll(proof.workspaceIds) &&
        _sources.classroomEvidenceAvailable(session, proof.classroom) &&
        policy.allowsMessageSources(proof) &&
        _quotesAllowed &&
        (!classroom ||
            _sources.classroomOriginalAvailable(session, lastQuestion));
  }
}
