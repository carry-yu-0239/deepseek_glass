import 'dart:convert';

import 'package:cryptography/dart.dart';

import 'reading_anchor.dart';
import 'message_quote.dart';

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

/// Immutable disambiguated code-point range. Stored with its source hash so an
/// edited/replaced source cannot silently stand in for the selected original.
class DraftClassroomQuote {
  const DraftClassroomQuote({
    required this.snippetId,
    required this.text,
    this.at,
    this.start,
    this.end,
    this.sourceHash,
  });

  static const limit = 5;

  factory DraftClassroomQuote.capture({
    required String snippetId,
    required String source,
    required int codeUnitStart,
    required int codeUnitEnd,
    DateTime? at,
  }) {
    bool boundary(int i) =>
        i == 0 ||
        i == source.length ||
        (source.codeUnitAt(i) & 0xFC00) != 0xDC00;
    if (codeUnitStart < 0 ||
        codeUnitEnd > source.length ||
        codeUnitEnd <= codeUnitStart ||
        !boundary(codeUnitStart) ||
        !boundary(codeUnitEnd)) {
      throw const FormatException('Invalid classroom selection range');
    }
    final selected = source.substring(codeUnitStart, codeUnitEnd);
    if (selected.trim().isEmpty) {
      throw const FormatException('Empty classroom selection');
    }
    final start = source.substring(0, codeUnitStart).runes.length;
    return DraftClassroomQuote(
      snippetId: snippetId,
      text: selected,
      at: at,
      start: start,
      end: start + selected.runes.length,
      sourceHash: _hash(source),
    );
  }

  factory DraftClassroomQuote.fromJson(Map value) {
    final start = value['start'] as int?;
    final end = value['end'] as int?;
    final hash = value['sourceHash'] as String?;
    if (start != null || end != null || hash != null) {
      if (start == null ||
          end == null ||
          start < 0 ||
          end <= start ||
          hash == null ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
        throw const FormatException('Invalid classroom quote metadata');
      }
    }
    return DraftClassroomQuote(
      snippetId: value['id'] as String,
      text: value['text'] as String,
      at: DateTime.tryParse(value['at'] as String? ?? ''),
      start: start,
      end: end,
      sourceHash: hash,
    );
  }

  final String snippetId, text;
  final DateTime? at;
  final int? start, end;
  final String? sourceHash;

  bool matches(String raw) {
    if (text.trim().isEmpty) return false;
    if (sourceHash == null && start == null && end == null) {
      // A legacy draft has no offset: accept an exact, unambiguous occurrence
      // in its original ID only. Never remap it to another source.
      final index = raw.indexOf(text);
      return index >= 0 && raw.indexOf(text, index + 1) < 0;
    }
    final runes = raw.runes.toList(growable: false);
    if (start == null ||
        end == null ||
        start! < 0 ||
        end! <= start! ||
        end! > runes.length ||
        sourceHash != _hash(raw))
      return false;
    return String.fromCharCodes(runes.getRange(start!, end!)) == text;
  }

  bool sameSelection(DraftClassroomQuote other) =>
      snippetId == other.snippetId &&
      start == other.start &&
      end == other.end &&
      sourceHash == other.sourceHash &&
      text == other.text;

  static String _hash(String value) => const DartSha256()
      .hashSync(utf8.encode(value))
      .bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();

  Map<String, Object?> toJson() => {
    'id': snippetId,
    'text': text,
    if (at != null) 'at': at!.toUtc().toIso8601String(),
    if (start != null) 'start': start,
    if (end != null) 'end': end,
    if (sourceHash != null) 'sourceHash': sourceHash,
  };
}

class DraftSnapshot {
  DraftSnapshot({
    this.text = '',
    Iterable<DraftAttachment> attachments = const [],
    Iterable<String> references = const [],
    DraftClassroomQuote? quote,
    Iterable<DraftClassroomQuote> quotes = const [],
    this.updatedAt,
    this.readingAnchor,
    Iterable<MessageQuote> messageQuotes = const [],
  }) : attachments = List.unmodifiable(attachments),
       references = List.unmodifiable(references),
       quotes = List.unmodifiable([if (quote != null) quote, ...quotes]),
       messageQuotes = List.unmodifiable(messageQuotes.take(5));

  factory DraftSnapshot.fromJson(Map value) {
    if (value['version'] != 1 && value['version'] != 2)
      throw const FormatException('Unknown draft schema');
    return DraftSnapshot(
      text: value['text'] as String? ?? '',
      attachments: (value['attachments'] as List? ?? const []).cast<Map>().map(
        DraftAttachment.fromJson,
      ),
      references: (value['references'] as List? ?? const []).cast<String>(),
      quotes: value['version'] == 1
          ? [
              if (value['quote'] is Map)
                DraftClassroomQuote.fromJson(value['quote'] as Map),
            ]
          : (value['quotes'] as List? ?? const []).cast<Map>().map(
              DraftClassroomQuote.fromJson,
            ),
      updatedAt: DateTime.tryParse(value['updatedAt'] as String? ?? ''),
      readingAnchor: ReadingAnchor.fromJson(value['readingAnchor']),
      messageQuotes: (value['messageQuotes'] as List? ?? const [])
          .whereType<Map>()
          .map(MessageQuote.fromJson),
    );
  }

  final String text;
  final List<DraftAttachment> attachments;
  final List<String> references;
  final List<DraftClassroomQuote> quotes;
  final DateTime? updatedAt;
  final ReadingAnchor? readingAnchor;
  final List<MessageQuote> messageQuotes;

  bool get isEmpty =>
      text.isEmpty &&
      attachments.isEmpty &&
      references.isEmpty &&
      quotes.isEmpty &&
      readingAnchor == null &&
      messageQuotes.isEmpty;

  Map<String, Object?> toJson() => {
    'version': 2,
    if (text.isNotEmpty) 'text': text,
    if (attachments.isNotEmpty)
      'attachments': [for (final item in attachments) item.toJson()],
    if (references.isNotEmpty) 'references': references,
    if (quotes.isNotEmpty) 'quotes': [for (final item in quotes) item.toJson()],
    if (updatedAt != null) 'updatedAt': updatedAt!.toUtc().toIso8601String(),
    if (readingAnchor != null) 'readingAnchor': readingAnchor!.toJson(),
    if (messageQuotes.isNotEmpty)
      'messageQuotes': messageQuotes.map((quote) => quote.toJson()).toList(),
  };
}
