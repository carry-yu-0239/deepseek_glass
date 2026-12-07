import 'chat_message.dart';

/// Raw UTF-16 offsets are independent of display typography and Markdown.
class ContentAnchor {
  const ContentAnchor({
    required this.messageId,
    required this.revision,
    required this.start,
    required this.end,
    this.attachment,
  });

  final String messageId, revision;
  final int start, end;
  final String? attachment;

  bool matches(ChatMessage message) =>
      message.id == messageId &&
      message.versionId == revision &&
      (attachment == null
          ? start >= 0 && end > start && end <= message.content.length
          : message.attachments.contains(attachment));
}

/// A local-only search hit with original casing preserved in the preview.
class HistoryHit {
  const HistoryHit(this.anchor, this.leading, this.match, this.trailing);
  final ContentAnchor anchor;
  final String leading, match, trailing;

  static Iterable<HistoryHit> inMessage(
    ChatMessage message,
    RegExp pattern, {
    int limit = 40,
  }) sync* {
    var count = 0;
    for (final (text, attachment) in [
      (message.content, null),
      for (final name in message.attachments) (name, name),
    ]) {
      for (final match in pattern.allMatches(text)) {
        if (count++ >= limit) return;
        int edge(int index, {bool right = false}) {
          if (index <= 0) return 0;
          if (index >= text.length) return text.length;
          final unit = text.codeUnitAt(index);
          return unit >= 0xdc00 && unit <= 0xdfff
              ? (right ? index + 1 : index - 1)
              : index;
        }

        final lo = edge(match.start - 34);
        final hi = edge(match.end + 44, right: true);
        String clean(String input) => input.replaceAll(RegExp(r'\s+'), ' ');
        yield HistoryHit(
          ContentAnchor(
            messageId: message.id,
            revision: message.versionId,
            start: match.start,
            end: match.end,
            attachment: attachment,
          ),
          '${lo > 0 ? '…' : ''}${clean(text.substring(lo, match.start))}',
          clean(match[0]!),
          '${clean(text.substring(match.end, hi))}${hi < text.length ? '…' : ''}',
        );
      }
    }
  }

  static List<HistoryHit> inSession(ChatSession session, String query) {
    final clean = query.trim();
    if (clean.isEmpty) return const [];
    final pattern = RegExp(RegExp.escape(clean), caseSensitive: false);
    return [
      for (final message in session.messages)
        ...HistoryHit.inMessage(message, pattern),
    ];
  }
}
