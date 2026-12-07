import 'generation_overrides.dart';

class ChatProject {
  const ChatProject({
    required this.id,
    required this.name,
    this.systemPrompt = '',
    this.overrides = const GenerationOverrides(),
  });

  final String id;
  final String name;
  final String systemPrompt;
  final GenerationOverrides overrides;

  factory ChatProject.fromJson(Map<String, dynamic> value) => ChatProject(
    id: value['id'] as String,
    name: value['name'] as String,
    systemPrompt: value['systemPrompt'] as String? ?? '',
    overrides: value['overrides'] is Map
        ? GenerationOverrides.fromJson(value['overrides'] as Map)
        : const GenerationOverrides(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'systemPrompt': systemPrompt,
    if (!overrides.isEmpty) 'overrides': overrides.toJson(),
  };
}

class WorkspaceFile {
  const WorkspaceFile({
    required this.id,
    required this.name,
    required this.size,
    required this.addedAt,
    this.projectId,
  });

  final String id;
  final String name;
  final int size;
  final DateTime addedAt;
  final String? projectId;

  String get extension {
    final end = name.lastIndexOf('.');
    return end < 0 ? '' : name.substring(end + 1).toLowerCase();
  }

  factory WorkspaceFile.fromJson(Map<String, dynamic> value) => WorkspaceFile(
    id: value['id'] as String,
    name: value['name'] as String,
    size: value['size'] as int,
    addedAt: DateTime.parse(value['addedAt'] as String),
    projectId: value['projectId'] as String?,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'size': size,
    'addedAt': addedAt.toUtc().toIso8601String(),
    if (projectId != null) 'projectId': projectId,
  };
}

class WorkspaceSnapshot {
  const WorkspaceSnapshot({
    this.projects = const [],
    this.files = const [],
    this.pendingDeletions = const {},
  });

  final List<ChatProject> projects;
  final List<WorkspaceFile> files;

  /// Durable deletion receipts: project ID -> removed project-owned file IDs.
  final Map<String, Set<String>> pendingDeletions;

  ChatProject? project(String? id) {
    if (id == null) return null;
    for (final entry in projects) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  List<WorkspaceFile> filesFor(
    String? projectId, {
    bool includeGlobal = true,
  }) => List.unmodifiable(
    files.where(
      (file) =>
          file.projectId == projectId ||
          (includeGlobal && file.projectId == null),
    ),
  );
}
