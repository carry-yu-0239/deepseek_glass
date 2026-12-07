import 'message_quote.dart';

/// Stable references only: neither source text nor credentials belong here.
class ClassroomEvidenceBinding {
  ClassroomEvidenceBinding({
    required this.classroomId,
    required Iterable<String> citations,
  }) : citations = Set.unmodifiable(citations) {
    if (classroomId.isEmpty ||
        classroomId.length > 160 ||
        this.citations.any((id) => !_id.hasMatch(id))) {
      throw const FormatException('Invalid classroom evidence binding');
    }
  }

  static final _id = RegExp(
    r'^(C[1-9][0-9]{0,8}|D[1-9][0-9]{0,8}\.[1-9][0-9]{0,8})$',
  );
  final String classroomId;
  final Set<String> citations;

  factory ClassroomEvidenceBinding.fromJson(Map json) =>
      ClassroomEvidenceBinding(
        classroomId: json['classroomId'] as String,
        citations: (json['citations'] as List).cast<String>(),
      );

  Map<String, Object?> toJson() => {
    'classroomId': classroomId,
    'citations': citations.toList(),
  };
}

class RequestEvidence {
  RequestEvidence({
    Iterable<String> workspaceIds = const [],
    Iterable<MessageOrigin> messageSources = const [],
    this.classroom,
  }) : workspaceIds = Set.unmodifiable(workspaceIds),
       messageSources = Set.unmodifiable(messageSources);

  final Set<String> workspaceIds;
  final Set<MessageOrigin> messageSources;
  final ClassroomEvidenceBinding? classroom;

  factory RequestEvidence.fromJson(Map json) => RequestEvidence(
    workspaceIds: (json['workspaceIds'] as List? ?? const []).cast<String>(),
    messageSources: (json['messageSources'] as List? ?? const [])
        .whereType<Map>()
        .map(MessageOrigin.fromJson),
    classroom: json['classroom'] is Map
        ? ClassroomEvidenceBinding.fromJson(json['classroom'] as Map)
        : null,
  );

  Map<String, Object?> toJson() => {
    if (workspaceIds.isNotEmpty) 'workspaceIds': workspaceIds.toList(),
    if (messageSources.isNotEmpty)
      'messageSources': messageSources
          .map((source) => source.toJson())
          .toList(),
    if (classroom case final binding?) 'classroom': binding.toJson(),
  };
}
