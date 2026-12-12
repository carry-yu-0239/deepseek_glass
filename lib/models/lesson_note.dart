import 'classroom_turn_manifest.dart';

/// Local to the owning encrypted chat. Never part of provider history.
class LessonNote {
  const LessonNote({
    required this.version,
    required this.question,
    required this.answer,
    required this.savedAt,
    this.sent,
    this.later = false,
  });
  final String version, question, answer;
  final DateTime savedAt;
  final ClassroomTurnManifest? sent;
  final bool later;

  LessonNote toggle() => LessonNote(
    version: version,
    question: question,
    answer: answer,
    sent: sent,
    savedAt: savedAt,
    later: !later,
  );

  Map<String, Object> toJson() => {
    'version': version,
    'question': question,
    'answer': answer,
    'savedAt': savedAt.toUtc().toIso8601String(),
    if (sent != null) 'sent': sent!.toJson(),
    'later': later,
  };

  factory LessonNote.fromJson(Map json) => LessonNote(
    version: json['version'] as String,
    question: json['question'] as String,
    answer: json['answer'] as String,
    savedAt: DateTime.parse(json['savedAt'] as String),
    sent: json['sent'] == null
        ? null
        : ClassroomTurnManifest.fromJson(json['sent'] as Map),
    later: json['later'] == true,
  );
}
