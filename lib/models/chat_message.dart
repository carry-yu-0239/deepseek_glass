import 'dart:convert';

import 'package:uuid/uuid.dart';

import 'classroom.dart';
import 'lesson_note.dart';
import 'classroom_coverage.dart';
import 'classroom_turn_manifest.dart';
import 'context_manifest.dart';
import 'context_selection.dart';
import 'draft_snapshot.dart';
import 'generation_settings.dart';
import 'generation_overrides.dart';
import 'message_quote.dart';
import 'project_citation.dart';
import 'reply_failure.dart';
import 'request_evidence.dart';
import 'sent_attachment.dart';
import 'usage.dart';
import 'web_reply_citation.dart';

enum MessageStatus { pending, streaming, completed, interrupted, failed }

class ChatMessage {
  ChatMessage({
    required this.role,
    required this.content,
    String? id,
    String? versionId,
    Iterable<ReplyVersion> previousReplies = const [],
    DateTime? createdAt,
    this.status = MessageStatus.completed,
    List<Map<String, dynamic>>? blocks,
    this.stopReason,
    this.failure,
    this.generation,
    this.effectiveGeneration,
    this.generationProjectId,
    this.generationScopeRecorded = false,
    this.usage,
    this.firstResponseMs,
    Iterable<WebReplyCitation> webCitations = const [],
    this.classroomEvidence,
    this.requestEvidence,
    this.contextManifest,
    Iterable<ContextSource> excludedContext = const [],
    Iterable<ProjectCitation> projectCitations = const [],
    this.classroomInput,
    Iterable<DraftClassroomQuote> classroomQuotes = const [],
    this.classroomCoverage,
    Iterable<MessageQuote> messageQuotes = const [],
    this.classroomManifest,
    this.workspaceSourceRevoked = false,
    this.isolatedFromClassroom = false,
    Map<String, String>? attachmentImages,
    Map<String, SentAttachmentReference>? sentAttachments,
    List<String>? attachments,
    List<String>? attachmentBlockLabels,
  }) : id = id ?? const Uuid().v4(),
       versionId = versionId ?? const Uuid().v4(),
       previousReplies = List.unmodifiable(previousReplies),
       projectCitations = List.unmodifiable(projectCitations),
       excludedContext = Set.unmodifiable(excludedContext),
       classroomQuotes = List.unmodifiable(classroomQuotes),
       messageQuotes = List.unmodifiable(messageQuotes.take(5)),
       webCitations = List.unmodifiable(webCitations.take(32)),
       createdAt = createdAt ?? DateTime.now(),
       blocks = blocks ?? [],
       attachments = attachments ?? [],
       attachmentBlockLabels = attachmentBlockLabels == null
           ? null
           : List.unmodifiable(attachmentBlockLabels),
       attachmentImages = attachmentImages ?? {},
       sentAttachments = Map.unmodifiable(sentAttachments ?? const {});
  final String role, id, versionId;
  final List<ReplyVersion> previousReplies;
  String content;
  final DateTime createdAt;
  MessageStatus status;
  List<Map<String, dynamic>> blocks;
  String? stopReason;
  ReplyFailure? failure;
  final GenerationSettings? generation;
  GenerationSettings? effectiveGeneration;
  final String? generationProjectId;
  final bool generationScopeRecorded;
  final List<String> attachments;
  final List<String>? attachmentBlockLabels;
  final Map<String, String> attachmentImages;
  final Map<String, SentAttachmentReference> sentAttachments;
  DeepSeekUsage? usage;
  int? firstResponseMs;
  List<WebReplyCitation> webCitations;
  final String? classroomEvidence;
  final RequestEvidence? requestEvidence;
  final ContextManifest? contextManifest;
  final Set<ContextSource> excludedContext;
  final List<ProjectCitation> projectCitations;
  final ClassroomEvidenceBinding? classroomInput;
  final List<DraftClassroomQuote> classroomQuotes;
  final List<MessageQuote> messageQuotes;
  final ClassroomCoverage? classroomCoverage;
  final ClassroomTurnManifest? classroomManifest;
  final bool workspaceSourceRevoked;

  /// The client prepared this ordinary turn with a classroom-safe history.
  final bool isolatedFromClassroom;
  bool get canContinue =>
      status == MessageStatus.interrupted &&
      (stopReason == 'max_tokens' ||
          stopReason == 'stopped' ||
          ((stopReason == 'process_restarted' ||
                  stopReason == 'network_interrupted') &&
              blocks.every((block) => block['type'] == 'text'))) &&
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

  Map<String, dynamic> toJson({bool includeVersions = true}) => {
    'id': id,
    'versionId': versionId,
    if (includeVersions && previousReplies.isNotEmpty)
      'previousReplies': [for (final reply in previousReplies) reply.toJson()],
    'role': role,
    'content': content,
    'createdAt': createdAt.toIso8601String(),
    'status': status.name,
    'blocks': blocks,
    'stopReason': stopReason,
    if (failure case final value?) 'failure': value.toJson(),
    if (generation != null) 'generation': generation!.toJson(),
    if (effectiveGeneration case final value?)
      'effectiveGeneration': value.toJson(),
    if (generationScopeRecorded)
      'generationScope': {'projectId': generationProjectId},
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
    if (firstResponseMs != null) 'firstResponseMs': firstResponseMs,
    if (webCitations.isNotEmpty)
      'webCitations': [for (final cite in webCitations) cite.toJson()],
    if (classroomEvidence != null) 'classroomEvidence': classroomEvidence,
    if (requestEvidence case final proof?) 'requestEvidence': proof.toJson(),
    if (projectCitations.isNotEmpty)
      'projectCitations': [for (final cite in projectCitations) cite.toJson()],
    if (contextManifest case final manifest?)
      'contextManifest': manifest.toJson(),
    if (excludedContext.isNotEmpty)
      'excludedContext': excludedContext.map((source) => source.name).toList(),
    if (classroomInput case final input?) 'classroomInput': input.toJson(),
    if (classroomQuotes.isNotEmpty)
      'classroomQuotes': [for (final quote in classroomQuotes) quote.toJson()],
    if (messageQuotes.isNotEmpty)
      'messageQuotes': [for (final quote in messageQuotes) quote.toJson()],
    if (classroomManifest case final value?)
      'classroomManifest': value.toJson(),
    if (classroomCoverage case final value?)
      'classroomCoverage': value.toJson(),
    if (workspaceSourceRevoked) 'workspaceSourceRevoked': true,
    if (isolatedFromClassroom) 'isolatedFromClassroom': true,
  };
  factory ChatMessage.fromJson(Map<String, dynamic> json, {String? legacyId}) {
    final role = json['role'] as String;
    final content = json['content'] as String;
    var status = MessageStatus.values.firstWhere(
      (s) => s.name == json['status'],
      orElse: () => role == 'assistant' && content.isEmpty
          ? MessageStatus.interrupted
          : MessageStatus.completed,
    );
    var stopReason = json['stopReason'] as String?;
    if (status == MessageStatus.pending || status == MessageStatus.streaming) {
      status = MessageStatus.interrupted;
      stopReason ??= 'process_restarted';
    }
    final id = json['id'] as String? ?? legacyId ?? const Uuid().v4();
    return ChatMessage(
      id: id,
      versionId: json['versionId'] as String? ?? id,
      previousReplies: (json['previousReplies'] as List? ?? const []).map(
        (entry) =>
            ReplyVersion.fromJson(Map<String, dynamic>.from(entry as Map)),
      ),
      role: role,
      content: content,
      classroomEvidence: json['classroomEvidence'] as String?,
      webCitations: (json['webCitations'] as List? ?? const [])
          .whereType<Map>()
          .map(WebReplyCitation.fromJson)
          .nonNulls
          .take(32),
      messageQuotes: (json['messageQuotes'] as List? ?? const [])
          .whereType<Map>()
          .map(MessageQuote.fromJson),
      classroomQuotes: (json['classroomQuotes'] as List? ?? const [])
          .cast<Map>()
          .map(DraftClassroomQuote.fromJson),
      projectCitations: (json['projectCitations'] as List? ?? const []).map(
        (entry) => ProjectCitation.fromJson(entry as Map),
      ),
      excludedContext: ContextSource.values.where(
        (source) =>
            (json['excludedContext'] as List?)?.contains(source.name) == true,
      ),
      contextManifest: json['contextManifest'] is Map
          ? ContextManifest.fromJson(json['contextManifest'] as Map)
          : null,
      requestEvidence: json['requestEvidence'] is Map
          ? RequestEvidence.fromJson(json['requestEvidence'] as Map)
          : null,
      classroomManifest: json['classroomManifest'] is Map
          ? ClassroomTurnManifest.fromJson(json['classroomManifest'] as Map)
          : null,
      classroomCoverage: json['classroomCoverage'] is Map
          ? ClassroomCoverage.fromJson(json['classroomCoverage'] as Map)
          : null,
      classroomInput: json['classroomInput'] is Map
          ? ClassroomEvidenceBinding.fromJson(json['classroomInput'] as Map)
          : null,
      workspaceSourceRevoked: json['workspaceSourceRevoked'] == true,
      isolatedFromClassroom: json['isolatedFromClassroom'] == true,
      status: status,
      stopReason: stopReason,
      failure: json['failure'] is Map
          ? ReplyFailure.fromJson(json['failure'] as Map)
          : null,
      generation: json['generation'] is Map<String, dynamic>
          ? GenerationSettings.fromJson(
              json['generation'] as Map<String, dynamic>,
            )
          : null,
      effectiveGeneration: json['effectiveGeneration'] is Map<String, dynamic>
          ? GenerationSettings.fromJson(
              json['effectiveGeneration'] as Map<String, dynamic>,
            )
          : null,
      generationProjectId:
          (json['generationScope'] as Map?)?['projectId'] as String?,
      generationScopeRecorded: json['generationScope'] is Map,
      firstResponseMs: switch (json['firstResponseMs']) {
        final int milliseconds
            when milliseconds >= 0 && milliseconds <= 3600000 =>
          milliseconds,
        _ => null,
      },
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

/// A previous immutable answer to the same stable message slot. It is never
/// inserted into linear request history just because it is being inspected.
class ReplyVersion {
  ReplyVersion._(this.versionId, this._encoded);

  factory ReplyVersion.freeze(ChatMessage reply) => ReplyVersion._(
    reply.versionId,
    jsonEncode(reply.toJson(includeVersions: false)),
  );

  factory ReplyVersion.fromJson(Map<String, dynamic> snapshot) {
    if (snapshot['role'] != 'assistant' ||
        snapshot['versionId'] is! String ||
        snapshot.containsKey('previousReplies')) {
      throw const FormatException('Invalid reply version');
    }
    return ReplyVersion._(
      snapshot['versionId'] as String,
      jsonEncode(snapshot),
    );
  }

  final String versionId;
  final String _encoded;

  ChatMessage restore() => ChatMessage.fromJson(toJson());
  Map<String, dynamic> toJson() => jsonDecode(_encoded) as Map<String, dynamic>;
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
    this.lessonEnded = false,
    this.lessonAt,
    this.course,
    this.notes = const [],
    this.hasClassroomRecord = false,
    this.classroomBinding,
    this.overrides = const GenerationOverrides(),
  }) : id = id ?? const Uuid().v4(),
       messages = messages ?? [];
  final String id;
  final List<ChatMessage> messages;
  String? name;
  final String? parentId;
  String? projectId;
  bool pinned, favorite, archived, classroomMode, hasClassroomRecord;
  ClassroomBinding? classroomBinding;
  DateTime? lessonAt;
  bool lessonEnded;
  String? course;
  List<LessonNote> notes;
  DateTime? get lastActivity {
    final last = messages.lastOrNull?.createdAt;
    final lesson = lessonAt;
    return lesson != null && (last == null || lesson.isAfter(last))
        ? lesson
        : last;
  }

  String get lessonLabel => [
    if (course != null) course!,
    lessonEnded ? '已下课' : '课堂',
    title,
  ].join(' · ');
  GenerationOverrides overrides;
  // Legacy recordings keep their existing encrypted resource key.
  String get classroomResourceId => classroomBinding?.classroomId ?? id;
  ChatSession historySnapshot({
    List<ChatMessage>? messages,
    GenerationOverrides? overrides,
  }) => ChatSession(
    id: id,
    parentId: parentId,
    messages: messages ?? this.messages,
    name: name,
    projectId: projectId,
    pinned: pinned,
    favorite: favorite,
    archived: archived,
    classroomMode: classroomMode,
    lessonEnded: lessonEnded,
    lessonAt: lessonAt,
    course: course,
    notes: notes,
    hasClassroomRecord: hasClassroomRecord,
    classroomBinding: classroomBinding,
    overrides: overrides ?? this.overrides,
  );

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
    if (lessonEnded) 'lessonEnded': true,
    if (course != null) 'course': course,
    if (lessonAt != null) 'lessonAt': lessonAt!.toUtc().toIso8601String(),
    if (notes.isNotEmpty) 'notes': [for (final n in notes) n.toJson()],
    if (hasClassroomRecord) 'hasClassroomRecord': true,
    if (classroomBinding case final binding?)
      'classroomBinding': binding.toJson(),
    if (!overrides.isEmpty) 'overrides': overrides.toJson(),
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
    lessonEnded: json['lessonEnded'] == true,
    course: json['course'] as String?,
    lessonAt: DateTime.tryParse(json['lessonAt'] as String? ?? ''),
    notes: [
      for (final n in (json['notes'] as List? ?? const []))
        LessonNote.fromJson(n as Map),
    ],
    hasClassroomRecord: json['hasClassroomRecord'] == true,
    classroomBinding: switch (json['classroomBinding']) {
      final Map binding => ClassroomBinding.fromJson(binding),
      _ => null,
    },
    overrides: json['overrides'] is Map
        ? GenerationOverrides.fromJson(json['overrides'] as Map)
        : const GenerationOverrides(),
    messages: [
      for (final (index, entry) in (json['messages'] as List).indexed)
        ChatMessage.fromJson(
          Map<String, dynamic>.from(entry as Map),
          legacyId: entry['id'] == null
              ? const Uuid().v5(
                  Namespace.url.value,
                  'glassseek/chat/${json['id']}/message/$index',
                )
              : null,
        ),
    ],
  );
}
