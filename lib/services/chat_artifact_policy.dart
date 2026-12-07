import '../api/request_policy.dart';
import '../models/chat_message.dart';
import '../models/message_quote.dart';

/// Determines which historical turns a *new* local artifact may expose.
/// Browsing an already existing chat never grants permission to share it.
class ChatArtifactPolicy {
  const ChatArtifactPolicy({
    required this.request,
    this.classroomQuestion,
    this.classroomReply,
    this.externalDependency,
  });

  final RequestPolicy request;
  final bool Function(ChatMessage question)? classroomQuestion;
  final bool Function(ChatMessage question, ChatMessage reply)? classroomReply;
  final bool Function(MessageOrigin)? externalDependency;

  Set<MessageOrigin> eligible(ChatSession session) {
    final allowed = <MessageOrigin>{};
    var earlierScopeUncertain = false;
    ChatMessage? question;
    var questionAllowed = false;

    for (final message in session.messages) {
      final origin = MessageOrigin(message.id, message.versionId);
      final dependencies = message.requestEvidence?.messageSources ?? const {};
      final inScope =
          !message.workspaceSourceRevoked &&
          message.stopReason != 'scope_revoked' &&
          dependencies.every(
            (dependency) =>
                dependency.ownerId == null && dependency.knowledgeId == null
                ? allowed.contains(dependency)
                : externalDependency?.call(dependency) == true,
          );

      if (message.isUser) {
        question = message;
        final classroomBound =
            message.classroomInput != null ||
            message.classroomEvidence != null ||
            message.classroomQuotes.isNotEmpty ||
            message.classroomManifest != null;
        questionAllowed =
            inScope &&
            request.allowsQuestion(message) &&
            (!classroomBound || classroomQuestion?.call(message) == true);
        if (questionAllowed) allowed.add(origin);
        earlierScopeUncertain |= !questionAllowed;
        continue;
      }

      final paired = question;
      final answerClassroomBound =
          message.requestEvidence?.classroom != null ||
          message.classroomInput != null ||
          message.classroomManifest != null ||
          paired?.classroomEvidence != null;
      final authorized =
          paired != null &&
          questionAllowed &&
          inScope &&
          request.allowedWorkspaceIds.containsAll(
            message.projectCitations.map((item) => item.fileId),
          ) &&
          (answerClassroomBound
              ? classroomReply?.call(paired, message) == true
              : request.allowsReply(message)) &&
          (!earlierScopeUncertain || message.requestEvidence != null);
      earlierScopeUncertain |= !authorized;
      if (authorized &&
          message.status != MessageStatus.pending &&
          message.status != MessageStatus.streaming) {
        allowed.add(origin);
      }
      // One answer per question. Historical versions are not separate turns.
      question = null;
      questionAllowed = false;
    }

    return Set.unmodifiable(allowed);
  }
}
