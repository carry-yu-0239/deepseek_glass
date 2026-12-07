import '../models/chat_message.dart';
import '../models/knowledge_entry.dart';
import '../models/message_quote.dart';

typedef KnowledgeSource = ({ChatSession owner, ChatMessage message});

/// Authorization is evaluated against the current live repository, not the
/// fact that a copy happened to be saved before a source was removed.
class KnowledgeAccess {
  const KnowledgeAccess({required this.findSession, required this.allows});

  final ChatSession? Function(String id) findSession;
  final bool Function(ChatSession owner, MessageOrigin origin) allows;

  KnowledgeSource? resolve(KnowledgeEntry entry) {
    final owner = findSession(entry.sourceChatId);
    if (owner == null || !allows(owner, entry.quote.origin)) return null;
    final message = owner.messages
        .where(
          (message) =>
              !message.isUser &&
              message.status == MessageStatus.completed &&
              message.id == entry.quote.origin.id &&
              message.versionId == entry.quote.origin.revision &&
              !message.workspaceSourceRevoked &&
              entry.quote.matches(message.content),
        )
        .firstOrNull;
    return message == null ? null : (owner: owner, message: message);
  }

  /// Cross-chat reuse is more restrictive than reading a local card. The
  /// proof must be recorded and the destination independently able to use
  /// every workspace dependency. Classroom-derived text stays in its room.
  KnowledgeSource? reusable(
    KnowledgeEntry entry,
    ChatSession destination, {
    required Set<String> allowedWorkspaceIds,
  }) {
    final source = resolve(entry);
    final proof = source?.message.requestEvidence;
    if (source == null ||
        proof == null ||
        !allowedWorkspaceIds.containsAll(proof.workspaceIds) ||
        (source.owner.projectId != null &&
            source.owner.projectId != destination.projectId))
      return null;
    final classroom = proof.classroom;
    if (classroom != null &&
        (!destination.classroomMode ||
            destination.classroomResourceId != classroom.classroomId)) {
      return null;
    }
    return source;
  }
}
