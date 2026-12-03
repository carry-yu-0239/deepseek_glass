import 'package:uuid/uuid.dart';

enum MessageStatus { pending, streaming, completed, interrupted, failed }

class ChatMessage {
  ChatMessage({
    required this.role,
    required this.content,
    DateTime? createdAt,
    this.status = MessageStatus.completed,
    List<Map<String, dynamic>>? blocks,
  }) : createdAt = createdAt ?? DateTime.now(), blocks = blocks ?? [];
  final String role;
  String content;
  final DateTime createdAt;
  MessageStatus status;
  List<Map<String, dynamic>> blocks;
  bool get isUser => role == 'user';

  Map<String, dynamic> toApiJson() => {
    'role': role, 'content': blocks.isEmpty ? content : blocks,
  };

  Map<String, dynamic> toJson() => {
    'role': role, 'content': content, 'createdAt': createdAt.toIso8601String(),
    'status': status.name, 'blocks': blocks,
  };
  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final role = json['role'] as String;
    final content = json['content'] as String;
    var status = MessageStatus.values.firstWhere(
      (s) => s.name == json['status'],
      orElse: () => role == 'assistant' && content.isEmpty
          ? MessageStatus.interrupted : MessageStatus.completed,
    );
    if (status == MessageStatus.pending || status == MessageStatus.streaming) {
      status = MessageStatus.interrupted;
    }
    return ChatMessage(
      role: role, content: content, status: status,
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
      blocks: (json['blocks'] as List? ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map)).toList(),
    );
  }
}

class ChatSession {
  ChatSession({String? id, List<ChatMessage>? messages})
      : id = id ?? const Uuid().v4(), messages = messages ?? [];
  final String id;
  final List<ChatMessage> messages;
  String get title {
    for (final m in messages) {
      if (m.isUser && m.content.trim().isNotEmpty) return m.content.trim();
    }
    return '新对话';
  }
  Map<String, dynamic> toJson() => {
    'id': id, 'messages': messages.map((m) => m.toJson()).toList(),
  };
  factory ChatSession.fromJson(Map<String, dynamic> json) => ChatSession(
    id: json['id'] as String,
    messages: (json['messages'] as List).map(
      (e) => ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)),
    ).toList(),
  );
}
