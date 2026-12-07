import 'chat_message.dart';

enum HistoryField { pin, favorite, archive, title }

/// A single explicit metadata operation, independent of the mutable live
/// conversation and safe to stage before publishing its UI state.
class HistoryMutation {
  const HistoryMutation.pin(bool value)
    : field = HistoryField.pin,
      _value = value;
  const HistoryMutation.favorite(bool value)
    : field = HistoryField.favorite,
      _value = value;
  const HistoryMutation.archive(bool value)
    : field = HistoryField.archive,
      _value = value;
  const HistoryMutation.title(String value)
    : field = HistoryField.title,
      _value = value;

  final HistoryField field;
  final Object _value;

  ChatSession preview(ChatSession original) {
    final snapshot = ChatSession(
      id: original.id,
      parentId: original.parentId,
      messages: original.messages,
      name: original.name,
      projectId: original.projectId,
      pinned: original.pinned,
      favorite: original.favorite,
      archived: original.archived,
      classroomMode: original.classroomMode,
      hasClassroomRecord: original.hasClassroomRecord,
    );
    apply(snapshot);
    return snapshot;
  }

  void apply(ChatSession session) {
    switch (field) {
      case HistoryField.pin:
        session.pinned = _value as bool;
      case HistoryField.favorite:
        session.favorite = _value as bool;
      case HistoryField.archive:
        session.archived = _value as bool;
      case HistoryField.title:
        session.name = _value as String;
    }
  }
}
