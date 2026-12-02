class ChatMessage {
  ChatMessage({required this.role, required this.content, DateTime? createdAt})
      : createdAt = createdAt ?? DateTime.now();
  final String role;
  String content;
  final DateTime createdAt;
  bool get isUser => role == 'user';

  Map<String, dynamic> toJson() => {
    'role': role, 'content': content, 'createdAt': createdAt.toIso8601String(),
  };
  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
    role: json['role'] as String,
    content: json['content'] as String,
    createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
  );
}
