import '../models/chat_message.dart';

/// Conservative protection for legacy histories without per-source provenance.
/// A classroom turn taints later legacy history because older clients may
/// have sent it as context. A newly prepared ordinary turn can start a clean
/// branch without deleting or revealing the protected history.
List<ChatMessage> classroomSafeHistory(Iterable<ChatMessage> messages) {
  var protectedSeen = false;
  var currentSafe = false;
  final eligible = <ChatMessage>[];
  for (final message in messages) {
    if (message.isUser) {
      final classroom = message.classroomEvidence != null;
      protectedSeen |= classroom;
      currentSafe =
          !classroom && (!protectedSeen || message.isolatedFromClassroom);
    }
    if (currentSafe) eligible.add(message);
  }
  return eligible;
}

bool canReplayClassroomSafeTurn(
  List<ChatMessage> messages,
  int questionIndex,
) =>
    questionIndex >= 0 &&
    questionIndex < messages.length &&
    messages[questionIndex].isUser &&
    classroomSafeHistory(
      messages.take(questionIndex + 1),
    ).contains(messages[questionIndex]);
