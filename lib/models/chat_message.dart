import 'package:uuid/uuid.dart';

import 'generation_settings.dart';
import 'sent_attachment.dart';
import 'usage.dart';

enum MessageStatus { pending, streaming, completed, interrupted, failed }

class ChatMessage {
  ChatMessage({
    required this.role,
    required this.content,
    DateTime? createdAt,
    this.status = MessageStatus.completed,
    List<Map<String, dynamic>>? blocks,
    this.stopReason,
    this.generation,
    this.usage,
    this.classroomEvidence,
    this.isolatedFromClassroom = false,
    Map<String, String>? attachmentImages,
    Map<String, SentAttachmentReference>? sentAttachments,
    List<String>? attachments,
    List<String>? attachmentBlockLabels,
  }) : createdAt = createdAt ?? DateTime.now(),
       blocks = blocks ?? [],
       attachments = attachments ?? [],
       attachmentBlockLabels = attachmentBlockLabels == null
           ? null
           : List.unmodifiable(attachmentBlockLabels),
       attachmentImages = attachmentImages ?? {},
       sentAttachments = Map.unmodifiable(sentAttachments ?? const {});
  final String role;
  String content;
  final DateTime createdAt;
  MessageStatus status;
  List<Map<String, dynamic>> blocks;
  String? stopReason;
  final GenerationSettings? generation;
  final List<String> attachments;
  final List<String>? attachmentBlockLabels;
  final Map<String, String> attachmentImages;
  final Map<String, SentAttachmentReference> sentAttachments;
  DeepSeekUsage? usage;
  final String? classroomEvidence;

  /// The client prepared this ordinary turn with a classroom-safe history.
  final bool isolatedFromClassroom;
  bool get canContinue =>
      status == MessageStatus.interrupted &&
      (stopReason == 'max_tokens' || stopReason == 'stopped') &&
      content.trim().isNotEmpty &&
      !blocks.any(
        (b) =>
            const {
              'tool_use',
              'server_tool_use',
              'web_search_tool_result',
              'web_fetch_tool_result',
            }.contains(b['type']) ||
            b['is_template'] == true ||
            b['isTemplate'] == true,
      );
  bool get isUser => role == 'user';
  bool get hasRequestInput => content.trim().isNotEmpty || blocks.isNotEmpty;

  Map<String, dynamic> toApiJson() => {
    'role': role,
    'content': blocks.isEmpty ? content : blocks,
  };

  Map<String, dynamic> toJson() => {
    'role': role,
    'content': content,
    'createdAt': createdAt.toIso8601String(),
    'status': status.name,
    'blocks': blocks,
    'stopReason': stopReason,
    if (generation != null) 'generation': generation!.toJson(),
    if (attachments.isNotEmpty) 'attachments': attachments,
    if (attachmentImages.isNotEmpty) 'attachmentImages': attachmentImages,
    if (attachmentBlockLabels case final labels?)
      'attachmentBlockLabels': labels,
    if (sentAttachments.isNotEmpty)
      'sentAttachments': {
        for (final item in sentAttachments.entries)
          item.key: item.value.toJson(),
      },
    if (usage != null) 'usage': usage!.toJson(),
    if (classroomEvidence != null) 'classroomEvidence': classroomEvidence,
    if (isolatedFromClassroom) 'isolatedFromClassroom': true,
  };
  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final role = json['role'] as String;
    final content = json['content'] as String;
    var status = MessageStatus.values.firstWhere(
      (s) => s.name == json['status'],
      orElse: () => role == 'assistant' && content.isEmpty
          ? MessageStatus.interrupted
          : MessageStatus.completed,
    );
    if (status == MessageStatus.pending || status == MessageStatus.streaming) {
      status = MessageStatus.interrupted;
    }
    return ChatMessage(
      role: role,
      content: content,
      classroomEvidence: json['classroomEvidence'] as String?,
      isolatedFromClassroom: json['isolatedFromClassroom'] == true,
      status: status,
      stopReason: json['stopReason'] as String?,
      generation: json['generation'] is Map<String, dynamic>
          ? GenerationSettings.fromJson(
              json['generation'] as Map<String, dynamic>,
            )
          : null,
      usage: json['usage'] is Map<String, dynamic>
          ? DeepSeekUsage.fromJson(json['usage'] as Map<String, dynamic>)
          : null,
      attachmentImages: (json['attachmentImages'] as Map?)?.map(
        (key, value) => MapEntry(key.toString(), value.toString()),
      ),
      sentAttachments: (json['sentAttachments'] as Map?)?.map(
        (key, value) => MapEntry(
          key as String,
          SentAttachmentReference.fromJson(value as Map),
        ),
      ),
      attachmentBlockLabels: (json['attachmentBlockLabels'] as List?)
          ?.cast<String>(),
      attachments: (json['attachments'] as List? ?? const [])
          .whereType<String>()
          .toList(),
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
      blocks: (json['blocks'] as List? ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList(),
    );
  }
}

class ChatSession {
  ChatSession({
    String? id,
    List<ChatMessage>? messages,
    this.name,
    this.parentId,
    this.projectId,
    this.pinned = false,
    this.favorite = false,
    this.archived = false,
    this.classroomMode = false,
    this.hasClassroomRecord = false,
  }) : id = id ?? const Uuid().v4(),
       messages = messages ?? [];
  final String id;
  final List<ChatMessage> messages;
  String? name;
  final String? parentId;
  String? projectId;
  bool pinned, favorite, archived, classroomMode, hasClassroomRecord;
  String get title {
    if (name case final title? when title.trim().isNotEmpty) return title;
    for (final m in messages) {
      if (m.isUser && m.content.trim().isNotEmpty) return m.content.trim();
      if (m.isUser && m.attachments.isNotEmpty) return m.attachments.first;
    }
    return '新对话';
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    if (name != null) 'name': name,
    if (parentId != null) 'parentId': parentId,
    if (projectId != null) 'projectId': projectId,
    if (pinned) 'pinned': true,
    if (favorite) 'favorite': true,
    if (archived) 'archived': true,
    if (classroomMode) 'classroomMode': true,
    if (hasClassroomRecord) 'hasClassroomRecord': true,
    'messages': messages.map((m) => m.toJson()).toList(),
  };
  factory ChatSession.fromJson(Map<String, dynamic> json) => ChatSession(
    id: json['id'] as String,
    name: json['name'] as String?,
    parentId: json['parentId'] as String?,
    projectId: json['projectId'] as String?,
    pinned: json['pinned'] == true,
    favorite: json['favorite'] == true,
    archived: json['archived'] == true,
    classroomMode: json['classroomMode'] == true,
    hasClassroomRecord: json['hasClassroomRecord'] == true,
    messages: (json['messages'] as List)
        .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList(),
  );
}
