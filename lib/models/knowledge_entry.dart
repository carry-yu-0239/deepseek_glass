import 'message_quote.dart';

/// A versioned, encrypted derivative. This snapshot is not independently
/// authorized evidence: every reader must resolve the owner and live range.
class KnowledgeEntry {
  KnowledgeEntry({
    required this.id,
    required this.sourceChatId,
    required this.blockId,
    required this.quote,
    required String title,
    required this.savedAt,
    Iterable<String> tags = const [],
  }) : title = _line(title, 80),
       tags = List.unmodifiable(
         tags
             .map((tag) => _line(tag, 24))
             .where((tag) => tag.isNotEmpty)
             .toSet()
             .take(8),
       ) {
    if (!validId(id) ||
        sourceChatId.isEmpty ||
        sourceChatId.length > 160 ||
        blockId.isEmpty ||
        blockId.length > 96 ||
        this.title.isEmpty ||
        quote.text.trim().isEmpty ||
        quote.text.runes.length > MessageQuote.maxRunes ||
        quote.start < 0 ||
        quote.end <= quote.start ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(quote.hash)) {
      throw const FormatException('知识收藏记录无效');
    }
  }

  final String id, sourceChatId, blockId, title;
  final MessageQuote quote;
  final DateTime savedAt;
  final List<String> tags;

  static final _id = RegExp(r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$');
  static bool validId(String id) => _id.hasMatch(id);
  static String _line(String value, int limit) => String.fromCharCodes(
    value.replaceAll(RegExp(r'[\x00-\x1f]+'), ' ').trim().runes.take(limit),
  );

  factory KnowledgeEntry.fromJson(Map raw) {
    if (raw['v'] != 1) throw const FormatException('知识收藏版本无效');
    return KnowledgeEntry(
      id: raw['id'] as String,
      sourceChatId: raw['chat'] as String,
      blockId: raw['block'] as String,
      quote: MessageQuote.fromJson(raw['quote'] as Map),
      title: raw['title'] as String,
      savedAt: DateTime.parse(raw['savedAt'] as String),
      tags: (raw['tags'] as List).cast<String>(),
    );
  }

  Map<String, Object> toJson() => {
    'v': 1,
    'id': id,
    'chat': sourceChatId,
    'block': blockId,
    'quote': quote.toJson(),
    'title': title,
    'savedAt': savedAt.toUtc().toIso8601String(),
    'tags': tags,
  };
}
