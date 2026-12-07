import 'dart:convert';

import 'package:cryptography/dart.dart';

/// Snapshot of the actual provider envelope. Do not expose body in logs or
/// history export. Credentials and HTTP headers are never accepted here.
class PreparedWireRequest {
  PreparedWireRequest._(this.body);

  factory PreparedWireRequest.capture(Map<String, dynamic> payload) {
    final items = payload['messages'];
    if (items is! List || items.isEmpty || items.any((item) => item is! Map)) {
      throw const FormatException('Invalid messages envelope');
    }
    if (payload.keys.any(
      (key) => const {
        'authorization',
        'api_key',
        'key',
        'x-api-key',
        'headers',
      }.contains(key.toLowerCase()),
    )) {
      throw const FormatException('Credentials do not belong in the envelope');
    }
    return PreparedWireRequest._(jsonEncode(payload));
  }

  final String body;
  late final _decoded = jsonDecode(body) as Map<String, dynamic>;
  late final String profile = jsonEncode({
    for (final entry in _decoded.entries)
      if (entry.key != 'messages') entry.key: entry.value,
  });
  late final List<String> messages = List.unmodifiable(
    (_decoded['messages'] as List).map(jsonEncode),
  );

  int get byteCount => utf8.encode(body).length;
  late final String hash = sha256(body);

  static String sha256(String value) => const DartSha256()
      .hashSync(utf8.encode(value))
      .bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();

  bool extendsPrefix(String expectedProfile, List<String> prefix) =>
      profile == expectedProfile &&
      messages.length > prefix.length &&
      prefix.asMap().entries.every((part) => messages[part.key] == part.value);

  /// Conservative preview profile for continuous-mode trials. A normal
  /// Messages call may contain images, reasoning, or tools; this does not
  /// classify those calls as invalid, it just prevents unsafe reuse.
  bool get textOnlyUserTurn {
    final settings = jsonDecode(profile) as Map;
    if (settings.containsKey('tools') || messages.length.isEven) return false;
    for (final (index, raw) in messages.indexed) {
      final item = jsonDecode(raw) as Map;
      if (item.keys.any((key) => key != 'role' && key != 'content') ||
          item['role'] != (index.isEven ? 'user' : 'assistant') ||
          !permittedText(item['content']))
        return false;
    }
    return true;
  }

  static bool permittedText(Object? content) {
    if (content is String) return content.trim().isNotEmpty;
    return content is List &&
        content.isNotEmpty &&
        content.every(
          (item) =>
              item is Map &&
              item.length == 2 &&
              item['type'] == 'text' &&
              item['text'] is String &&
              (item['text'] as String).isNotEmpty,
        );
  }
}
