/// Provider citation observed after [offset] UTF-16 units in the answer
/// stream. This is presentation metadata, not sent back as a provider field.
class WebReplyCitation {
  const WebReplyCitation._(this.offset, this.url, this.title);
  final int offset;
  final String url, title;

  static WebReplyCitation? fromProvider(Map raw, int offset) {
    final url = raw['url'];
    if (url is! String || url.length > 2048 || offset < 1) return null;
    final parsed = Uri.tryParse(url);
    if (parsed == null ||
        !const {'http', 'https'}.contains(parsed.scheme) ||
        !parsed.hasAuthority ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty)
      return null;
    final rawTitle = raw['title'];
    final title = rawTitle is String && rawTitle.trim().isNotEmpty
        ? String.fromCharCodes(
            rawTitle.trim().runes.take(120),
          ).replaceAll(RegExp(r'\s+'), ' ')
        : parsed.host;
    return WebReplyCitation._(offset, parsed.toString(), title);
  }

  static WebReplyCitation? fromJson(Map raw) {
    final offset = raw['offset'];
    return offset is int ? fromProvider(raw, offset) : null;
  }

  WebReplyCitation shifted(int amount) =>
      WebReplyCitation._(offset + amount, url, title);
  Map<String, Object> toJson() => {
    'offset': offset,
    'url': url,
    'title': title,
  };
}
