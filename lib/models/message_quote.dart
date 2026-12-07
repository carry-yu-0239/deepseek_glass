import 'dart:convert';
import 'package:cryptography/dart.dart';

/// Local source identity; safe to persist in dependency receipts.
class MessageOrigin {
  const MessageOrigin(this.id, this.revision, {this.ownerId, this.knowledgeId});
  final String id, revision;
  final String? ownerId, knowledgeId;

  factory MessageOrigin.fromJson(Map json) => MessageOrigin(
    json['message'] as String,
    json['revision'] as String,
    ownerId: json['owner'] as String?,
    knowledgeId: json['knowledge'] as String?,
  );

  Map<String, String> toJson() => {
    'message': id,
    'revision': revision,
    if (ownerId != null) 'owner': ownerId!,
    if (knowledgeId != null) 'knowledge': knowledgeId!,
  };

  @override
  bool operator ==(Object other) =>
      other is MessageOrigin &&
      other.id == id &&
      other.revision == revision &&
      other.ownerId == ownerId &&
      other.knowledgeId == knowledgeId;
  @override
  int get hashCode => Object.hash(id, revision, ownerId, knowledgeId);
}

/// Explicit snapshot of a source range. Offsets are UTF-16 code units and
/// may not bisect an emoji surrogate pair.
class MessageQuote {
  const MessageQuote._(this.origin, this.start, this.end, this.text, this.hash);

  static const maxRunes = 1600;
  final MessageOrigin origin;
  final int start, end;
  final String text, hash;

  static bool _range(String source, int start, int end) {
    bool boundary(int i) =>
        i == 0 ||
        i == source.length ||
        (source.codeUnitAt(i) & 0xFC00) != 0xDC00;
    return start >= 0 &&
        end > start &&
        end <= source.length &&
        boundary(start) &&
        boundary(end);
  }

  static String _hash(String source) => const DartSha256()
      .hashSync(utf8.encode(source))
      .bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();

  factory MessageQuote.capture(
    MessageOrigin origin,
    String source,
    int start,
    int end,
  ) {
    if (!_range(source, start, end)) throw const FormatException('引用范围无效');
    final selected = source.substring(start, end);
    if (selected.trim().isEmpty || selected.runes.length > maxRunes) {
      throw const FormatException('请选择 1 至 1600 字的内容');
    }
    return MessageQuote._(origin, start, end, selected, _hash(source));
  }

  bool matches(String source) =>
      _range(source, start, end) &&
      text.isNotEmpty &&
      text.runes.length <= maxRunes &&
      source.substring(start, end) == text &&
      hash == _hash(source);

  factory MessageQuote.fromJson(Map json) => MessageQuote._(
    MessageOrigin.fromJson(json['origin'] as Map),
    json['start'] as int,
    json['end'] as int,
    json['text'] as String,
    json['hash'] as String,
  );

  Map<String, Object> toJson() => {
    'origin': origin.toJson(),
    'start': start,
    'end': end,
    'text': text,
    'hash': hash,
  };

  bool sameSelection(MessageQuote other) =>
      origin == other.origin &&
      start == other.start &&
      end == other.end &&
      hash == other.hash;
}
