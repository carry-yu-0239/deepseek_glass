/// A local reading position in one immutable reply revision. The offset uses
/// the content engine's CRLF-normalized coordinates, not layout pixels.
class ReadingAnchor {
  const ReadingAnchor(this.messageId, this.revision, this.offset);

  final String messageId, revision;
  final int offset;

  static ReadingAnchor? fromJson(Object? value) {
    if (value is! Map ||
        value['message'] is! String ||
        value['revision'] is! String ||
        value['offset'] is! int ||
        (value['offset'] as int) < 0)
      return null;
    return ReadingAnchor(
      value['message'] as String,
      value['revision'] as String,
      value['offset'] as int,
    );
  }

  Map<String, Object> toJson() => {
    'message': messageId,
    'revision': revision,
    'offset': offset,
  };
}
