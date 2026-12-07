/// A draft owns app-managed asset IDs, never a picker cache path.
class DraftAttachment {
  const DraftAttachment({
    required this.assetId,
    required this.name,
    required this.size,
  });

  factory DraftAttachment.fromJson(Map value) => DraftAttachment(
    assetId: value['id'] as String,
    name: value['name'] as String,
    size: value['size'] as int,
  );

  final String assetId, name;
  final int size;

  Map<String, Object?> toJson() => {'id': assetId, 'name': name, 'size': size};
}

/// A composer quote, separate from the source which must be revalidated on send.
class DraftClassroomQuote {
  const DraftClassroomQuote({
    required this.snippetId,
    required this.text,
    this.at,
  });

  factory DraftClassroomQuote.fromJson(Map value) => DraftClassroomQuote(
    snippetId: value['id'] as String,
    text: value['text'] as String,
    at: DateTime.tryParse(value['at'] as String? ?? ''),
  );

  final String snippetId, text;
  final DateTime? at;

  Map<String, Object?> toJson() => {
    'id': snippetId,
    'text': text,
    if (at != null) 'at': at!.toUtc().toIso8601String(),
  };
}

class DraftSnapshot {
  DraftSnapshot({
    this.text = '',
    Iterable<DraftAttachment> attachments = const [],
    Iterable<String> references = const [],
    this.quote,
    this.updatedAt,
  }) : attachments = List.unmodifiable(attachments),
       references = List.unmodifiable(references);

  factory DraftSnapshot.fromJson(Map value) {
    if (value['version'] != 1)
      throw const FormatException('Unknown draft schema');
    return DraftSnapshot(
      text: value['text'] as String? ?? '',
      attachments: (value['attachments'] as List? ?? const []).cast<Map>().map(
        DraftAttachment.fromJson,
      ),
      references: (value['references'] as List? ?? const []).cast<String>(),
      quote: value['quote'] is Map
          ? DraftClassroomQuote.fromJson(value['quote'] as Map)
          : null,
      updatedAt: DateTime.tryParse(value['updatedAt'] as String? ?? ''),
    );
  }

  final String text;
  final List<DraftAttachment> attachments;
  final List<String> references;
  final DraftClassroomQuote? quote;
  final DateTime? updatedAt;

  bool get isEmpty =>
      text.isEmpty &&
      attachments.isEmpty &&
      references.isEmpty &&
      quote == null;

  Map<String, Object?> toJson() => {
    'version': 1,
    if (text.isNotEmpty) 'text': text,
    if (attachments.isNotEmpty)
      'attachments': [for (final item in attachments) item.toJson()],
    if (references.isNotEmpty) 'references': references,
    if (quote != null) 'quote': quote!.toJson(),
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
  };
}
