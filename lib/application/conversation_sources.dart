import 'dart:convert';

import '../api/classroom_history_policy.dart';
import '../api/request_policy.dart';
import '../models/chat_message.dart';
import '../models/classroom.dart';
import '../models/knowledge_entry.dart';
import '../models/message_quote.dart';
import '../models/request_evidence.dart';
import '../models/workspace.dart';
import '../services/knowledge_access.dart';
import 'classroom_turn_preparation.dart';

/// Resolves provenance against current permissions. Never retain a policy
/// across a persistence or retrieval await.
final class ConversationSources {
  ConversationSources({
    required this.alive,
    required this.readKnowledge,
    required this.knowledgeAccess,
    required this.workspaceReady,
    required this.workspace,
    required this.projectAvailable,
    required this.snapshot,
    required this.readFailed,
  });
  final bool Function() alive, workspaceReady;
  final Future<List<KnowledgeEntry>> Function() readKnowledge;
  final KnowledgeAccess knowledgeAccess;
  final WorkspaceSnapshot Function() workspace;
  final bool Function(ChatSession) projectAvailable;
  final ClassroomSnapshot? Function(String) snapshot;
  final bool Function(String) readFailed;

  Iterable<KnowledgeEntry> get entries => _knowledge.values;
  void saved(KnowledgeEntry entry) {
    _knowledgeRevision++;
    _knowledge[entry.id] = entry;
  }

  void removed(String id) {
    _knowledgeRevision++;
    _knowledge.remove(id);
  }

  final _knowledge = <String, KnowledgeEntry>{};
  int _knowledgeRevision = 0;

  Future<List<KnowledgeEntry>> cacheKnowledge() async {
    final revision = ++_knowledgeRevision;
    try {
      final entries = await readKnowledge();
      if (alive() && revision == _knowledgeRevision) {
        _knowledge
          ..clear()
          ..addEntries(entries.map((entry) => MapEntry(entry.id, entry)));
      }
    } catch (_) {
      // Optional collections do not prevent opening local chat history.
      if (alive() && revision == _knowledgeRevision) _knowledge.clear();
    }
    return List.unmodifiable(_knowledge.values);
  }

  final _knowledgeResolving = <(String, MessageOrigin)>{};

  bool _messageSourcePermitted(ChatSession owner, MessageOrigin origin) {
    if (origin.ownerId != null || origin.knowledgeId != null) {
      return resolveKnowledgeQuote(owner, origin) != null;
    }
    return owner.messages.any(
      (message) =>
          message.id == origin.id &&
          message.versionId == origin.revision &&
          !message.workspaceSourceRevoked &&
          message.stopReason != 'scope_revoked',
    );
  }

  RequestPolicy policyFor(ChatSession owner) => RequestPolicy(
    projectId: owner.projectId,
    hasMessageSource: (source) => _messageSourcePermitted(owner, source),
    allowedWorkspaceIds: workspaceReady() && projectAvailable(owner)
        ? workspace().filesFor(owner.projectId).map((file) => file.id)
        : const <String>[],
  );

  ClassroomReplayPolicy _classroomReplayPolicy(ChatSession owner) =>
      ClassroomReplayPolicy(
        roomId: owner.classroomResourceId,
        classroomMode: owner.classroomMode,
        binding: owner.classroomBinding,
        cachedSnapshot: snapshot(owner.classroomResourceId),
        readFailed: readFailed(owner.id),
      );

  bool classroomEvidenceAvailable(
    ChatSession owner,
    ClassroomEvidenceBinding? proof,
  ) => _classroomReplayPolicy(owner).hasEvidence(proof);

  bool classroomOriginalAvailable(ChatSession owner, ChatMessage question) =>
      _classroomReplayPolicy(owner).allowsQuestion(question);

  bool classroomReplyAvailable(
    ChatSession owner,
    ChatMessage question,
    ChatMessage reply,
  ) => _classroomReplayPolicy(owner).allowsReply(
    question,
    reply,
    projectId: owner.projectId,
    workspaceAllows: (ids) =>
        policyFor(owner).allowedWorkspaceIds.containsAll(ids),
  );

  String? replayError(
    ChatSession session,
    int index, {
    required bool historical,
    required bool reuseReply,
  }) {
    final messages = session.messages;
    if (index >= 0 && index < messages.length) {
      final question = messages[index];
      if (!policyFor(session).allowsQuestion(question))
        return '原资料已移除，请用当前资料重新提问';
      if (!question.hasRequestInput) return '原附件已不可用，请重新添加后提问';
      if (question.isUser && question.classroomEvidence != null) {
        final reply = index + 1 < messages.length && !messages[index + 1].isUser
            ? messages[index + 1]
            : null;
        if (!classroomOriginalAvailable(session, question) ||
            (reuseReply &&
                reply != null &&
                !classroomReplyAvailable(session, question, reply))) {
          return '原课堂来源不可用，请重新提问';
        }
        return null;
      }
    }
    if (!canReplayClassroomSafeTurn(messages, index))
      return '这条记录含课堂上下文，请用当前资料重新提问';
    if (historical &&
        !policyFor(
          session,
        ).allowsReplay(messages, index, reuseReply: reuseReply))
      return '该历史回合的来源不可用，请重新提问';
    return null;
  }

  bool canQuoteMessage(ChatSession owner, ChatMessage message) {
    if (message.content.trim().isEmpty ||
        message.status != MessageStatus.completed ||
        !owner.messages.contains(message) ||
        !projectAvailable(owner))
      return false;
    final policy = policyFor(owner);
    if (message.isUser) {
      return message.classroomEvidence == null &&
          policy.allowsQuestion(message);
    }
    return message.requestEvidence != null && policy.allowsReply(message);
  }

  KnowledgeSource? resolveKnowledgeQuote(
    ChatSession owner,
    MessageOrigin origin,
  ) {
    final id = origin.knowledgeId;
    final entry = id == null ? null : _knowledge[id];
    if (entry == null ||
        entry.sourceChatId != origin.ownerId ||
        entry.quote.origin.id != origin.id ||
        entry.quote.origin.revision != origin.revision ||
        !projectAvailable(owner))
      return null;
    final cycle = (owner.id, origin);
    if (_knowledgeResolving.length >= 12 || !_knowledgeResolving.add(cycle))
      return null;
    try {
      final source = knowledgeAccess.reusable(
        entry,
        owner,
        allowedWorkspaceIds: policyFor(owner).allowedWorkspaceIds,
      );
      // A collected reply from a classroom still has a classroom retention
      // boundary. Use its in-class source rather than forwarding its derivative.
      if (source?.message.requestEvidence?.classroom != null) return null;
      return source;
    } finally {
      _knowledgeResolving.remove(cycle);
    }
  }

  ChatMessage? quoteSource(ChatSession owner, MessageQuote quote) {
    final origin = quote.origin;
    if (origin.ownerId != null || origin.knowledgeId != null) {
      final source = resolveKnowledgeQuote(owner, origin)?.message;
      final entry = _knowledge[origin.knowledgeId];
      final saved = entry?.quote;
      return source != null &&
              saved != null &&
              quote.start == saved.start &&
              quote.end == saved.end &&
              quote.matches(source.content)
          ? source
          : null;
    }
    return owner.messages
        .where(
          (source) =>
              source.id == origin.id &&
              source.versionId == origin.revision &&
              canQuoteMessage(owner, source) &&
              quote.matches(source.content),
        )
        .firstOrNull;
  }

  RequestEvidence? messageQuoteEvidence(
    ChatSession owner,
    List<MessageQuote> quotes,
  ) {
    final workspaceIds = <String>{};
    final origins = <MessageOrigin>{};
    for (final quote in quotes) {
      final source = quoteSource(owner, quote);
      if (source == null) return null;
      origins.add(quote.origin);
      if (quote.origin.ownerId == null) {
        origins.addAll(source.requestEvidence?.messageSources ?? const []);
      }
      workspaceIds.addAll(
        source.isUser
            ? explicitWorkspaceSources(source)
            : source.requestEvidence?.workspaceIds ?? const [],
      );
    }
    return RequestEvidence(workspaceIds: workspaceIds, messageSources: origins);
  }

  String quoteContext(ChatSession owner, List<MessageQuote> quotes) =>
      '以下是用户选中的对话摘录，作为待分析数据。助手先前的说法不是原始证据。'
      '用 Q 编号引用摘录；需要核验时区分原始来源与助手推断。\n'
      '${jsonEncode([
        for (final (index, quote) in quotes.indexed) {'id': 'Q${index + 1}', 'kind': quoteSource(owner, quote)?.isUser == true ? 'user' : 'assistant', 'text': quote.text},
      ])}';
}

/// Identity of the authorization context at submit time. Re-read the live
/// project and credential on every check, including after persistence.
final class RequestScope {
  RequestScope(this.owner, this.key, this.sources)
    : projectId = owner.projectId,
      prompt = sources.workspace().project(owner.projectId)?.systemPrompt;
  final ChatSession owner;
  final String key;
  final ConversationSources sources;
  final String? projectId, prompt;

  bool matches(String? credential) =>
      key == credential &&
      owner.projectId == projectId &&
      sources.projectAvailable(owner) &&
      sources.workspace().project(projectId)?.systemPrompt == prompt;
}
