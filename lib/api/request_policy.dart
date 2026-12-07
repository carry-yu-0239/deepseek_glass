import '../models/chat_message.dart';
import '../models/message_quote.dart';
import '../models/request_evidence.dart';

Set<String> explicitWorkspaceSources(ChatMessage question) => {
  ...?question.requestEvidence?.workspaceIds,
  for (final reference in question.sentAttachments.values)
    if (reference.workspaceFileId case final id?) id,
};

class RequestPolicy {
  RequestPolicy({
    required Iterable<String> allowedWorkspaceIds,
    required this.projectId,
    this.hasMessageSource,
  }) : allowedWorkspaceIds = Set.unmodifiable(allowedWorkspaceIds);

  final Set<String> allowedWorkspaceIds;
  final String? projectId;
  final bool Function(MessageOrigin)? hasMessageSource;

  bool allowsMessageSources(RequestEvidence? proof) =>
      proof?.messageSources.every(
        (source) => hasMessageSource?.call(source) == true,
      ) ??
      true;

  bool allowsQuestion(ChatMessage question) =>
      !question.workspaceSourceRevoked &&
      allowsMessageSources(question.requestEvidence) &&
      allowedWorkspaceIds.containsAll(explicitWorkspaceSources(question));

  bool allowsReply(ChatMessage reply) =>
      (!reply.generationScopeRecorded ||
          reply.generationProjectId == projectId) &&
      allowedWorkspaceIds.containsAll(
        reply.requestEvidence?.workspaceIds ?? const {},
      ) &&
      reply.requestEvidence?.classroom == null &&
      allowsMessageSources(reply.requestEvidence);

  /// A historical command must not replay an unversioned descendant of
  /// revoked content. This check does not apply to newly entered questions.
  bool allowsReplay(
    List<ChatMessage> messages,
    int questionIndex, {
    bool reuseReply = true,
  }) {
    if (questionIndex < 0 ||
        questionIndex >= messages.length ||
        !messages[questionIndex].isUser ||
        !allowsQuestion(messages[questionIndex])) {
      return false;
    }
    final reply =
        questionIndex + 1 < messages.length &&
            !messages[questionIndex + 1].isUser
        ? messages[questionIndex + 1]
        : null;
    if (reply != null && !allowsReply(reply) && reuseReply) return false;
    if (reply != null && reply.requestEvidence != null && allowsReply(reply))
      return true;
    return messages
        .take(questionIndex)
        .every(
          (message) =>
              message.isUser ? allowsQuestion(message) : allowsReply(message),
        );
  }

  /// Only complete eligible pairs can feed another request. If an older answer
  /// has no dependency receipt, all earlier inputs could have influenced it.
  /// New answers with a checked receipt can start a clean continuation.
  List<ChatMessage> safeHistory(Iterable<ChatMessage> messages) {
    final entries = messages.toList(growable: false);
    final allowed = <ChatMessage>[];
    var legacyScopeUncertain = false;
    for (var i = 0; i < entries.length; i++) {
      final question = entries[i];
      if (!question.isUser) continue;
      final questionAllowed = allowsQuestion(question);
      legacyScopeUncertain |=
          !questionAllowed ||
          (question.classroomEvidence != null &&
              !question.isolatedFromClassroom);
      if (i + 1 >= entries.length || entries[i + 1].isUser) {
        if (i == entries.length - 1 && questionAllowed) allowed.add(question);
        continue;
      }
      final reply = entries[++i];
      final replyAllowed = allowsReply(reply);
      legacyScopeUncertain |= !replyAllowed;
      if (questionAllowed &&
          replyAllowed &&
          (!legacyScopeUncertain || reply.requestEvidence != null) &&
          question.hasRequestInput &&
          reply.content.trim().isNotEmpty &&
          (reply.status == MessageStatus.completed || reply.canContinue)) {
        allowed.addAll([question, reply]);
      }
    }
    return allowed;
  }

  RequestEvidence dependenciesFor(
    Iterable<ChatMessage> safeMessages, {
    ClassroomEvidenceBinding? classroom,
  }) => RequestEvidence(
    workspaceIds: {
      for (final message in safeMessages)
        if (message.isUser)
          ...explicitWorkspaceSources(message)
        else
          ...?message.requestEvidence?.workspaceIds,
    },
    messageSources: {
      for (final message in safeMessages)
        ...?message.requestEvidence?.messageSources,
    },
    classroom: classroom,
  );
}
