import 'chat_message.dart';

/// Opaque device-local navigation only. Links carry no message content and
/// cannot download, transmit, modify or recreate a missing reply.
class MessageLocationLink {
  const MessageLocationLink(
    this.sessionId,
    this.messageId,
    this.revision, {
    this.offset = 0,
  });

  final String sessionId, messageId, revision;
  final int offset;
  static final _id = RegExp(r'^[A-Za-z0-9_-]{1,120}$');

  Uri get uri => Uri(
    scheme: 'glassseek',
    host: 'message',
    pathSegments: [sessionId, messageId],
    queryParameters: {'v': revision, if (offset != 0) 'p': '$offset'},
  );

  static MessageLocationLink? parse(String raw) {
    if (raw.length > 512) return null;
    try {
      final uri = Uri.tryParse(raw.trim());
      if (uri == null ||
          uri.scheme != 'glassseek' ||
          uri.host != 'message' ||
          uri.hasPort ||
          uri.userInfo.isNotEmpty ||
          uri.hasFragment ||
          uri.pathSegments.length != 2 ||
          uri.queryParametersAll.keys.any((key) => key != 'v' && key != 'p') ||
          uri.queryParametersAll.values.any((entry) => entry.length != 1))
        return null;
      final revision = uri.queryParameters['v'];
      final offset = int.tryParse(uri.queryParameters['p'] ?? '0');
      if (revision == null ||
          offset == null ||
          offset < 0 ||
          offset > 2000000 ||
          !_id.hasMatch(revision) ||
          !uri.pathSegments.every(_id.hasMatch))
        return null;
      return MessageLocationLink(
        uri.pathSegments[0],
        uri.pathSegments[1],
        revision,
        offset: offset,
      );
    } on FormatException {
      return null;
    }
  }

  ChatMessage? resolve(ChatSession session) {
    if (session.id != sessionId) return null;
    return session.messages
        .where(
          (message) =>
              message.id == messageId &&
              message.versionId == revision &&
              (offset == 0 ||
                  offset < message.content.length &&
                      (message.content.codeUnitAt(offset) & 0xFC00) != 0xDC00),
        )
        .firstOrNull;
  }
}
