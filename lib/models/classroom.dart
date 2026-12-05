/// A visible, timestamped fragment of a classroom recording.
class ClassroomSegment {
  const ClassroomSegment({
    required this.id,
    required this.text,
    required this.startedAt,
    required this.endedAt,
  });
  final String id, text;
  final DateTime startedAt, endedAt;

  factory ClassroomSegment.fromJson(Map<String, dynamic> value) =>
      ClassroomSegment(
        id: value['id'] as String,
        text: value['text'] as String,
        startedAt: DateTime.parse(value['startedAt'] as String),
        endedAt: DateTime.parse(value['endedAt'] as String),
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'endedAt': endedAt.toUtc().toIso8601String(),
  };
}

/// Locally extracted readable document content. Source bytes are never sent
/// automatically; the assistant gets only ranked excerpts at question time.
class ClassroomDocument {
  const ClassroomDocument({
    required this.id,
    required this.name,
    required this.addedAt,
    required this.chunks,
  });
  final String id, name;
  final DateTime addedAt;
  final List<String> chunks;

  String citation(int zeroBasedIndex) => '$id.${zeroBasedIndex + 1}';

  factory ClassroomDocument.fromJson(Map<String, dynamic> value) =>
      ClassroomDocument(
        id: value['id'] as String,
        name: value['name'] as String,
        addedAt: DateTime.parse(value['addedAt'] as String),
        chunks: List<String>.unmodifiable(
          (value['chunks'] as List).cast<String>(),
        ),
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'addedAt': addedAt.toUtc().toIso8601String(),
    'chunks': chunks,
  };
}

class ClassroomSnapshot {
  const ClassroomSnapshot({
    this.segments = const [],
    this.documents = const [],
    this.nextSegment = 1,
    this.nextDocument = 1,
  });
  final List<ClassroomSegment> segments;
  final List<ClassroomDocument> documents;

  // Persist monotonic counters even after deleting a document so an archived
  // answer never cites a newly imported document by the same ID.
  final int nextSegment, nextDocument;
}
