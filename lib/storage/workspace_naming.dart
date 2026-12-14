/// A local-only, editable label suggestion. The extension is never changed.
String suggestWorkspaceStem({
  required String fileName,
  required DateTime addedAt,
  String? plainText,
}) {
  String clean(String value) => String.fromCharCodes(
    value
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]'), ' ')
        .replaceAll(RegExp(r'[_\s]+'), ' ')
        .trim()
        .runes
        .take(80),
  ).trim();

  final dot = fileName.lastIndexOf('.');
  final stem = clean(dot > 0 ? fileName.substring(0, dot) : fileName);
  final generic = RegExp(
    r'^(?:img|pxl|dsc|scan|screenshot|document|file|untitled|微信图片|截图|扫描|新建文档)[\s0-9()_-]*$|^[0-9 -]+$',
    caseSensitive: false,
  );
  if (stem.isNotEmpty && !generic.hasMatch(stem)) return stem;
  if (plainText != null) {
    final candidates = plainText.split(RegExp(r'[\r\n]+')).take(18);
    for (final candidate in candidates) {
      final match = RegExp(r'^\s*#{1,6}\s+(\S.*)').firstMatch(candidate);
      if (match != null) {
        final heading = clean(match[1]!.replaceAll(RegExp(r'[*#`]+'), ''));
        if (heading.runes.length >= 3) return heading;
      }
    }
    for (final candidate in candidates.take(6)) {
      final line = candidate.trim();
      if (RegExp(
        r'^[\p{L}\p{N}][\p{L}\p{N} ··、（）()—-]{3,49}$',
        unicode: true,
      ).hasMatch(line))
        return clean(line);
    }
  }
  final day = addedAt.toLocal().toIso8601String().substring(0, 10);
  final extension = dot >= 0 ? fileName.substring(dot + 1).toLowerCase() : '';
  final kind = switch (extension) {
    'jpg' || 'jpeg' || 'png' || 'gif' || 'webp' => '图片',
    'pdf' => 'PDF 文档',
    'ppt' || 'pptx' => '课件',
    _ => '资料',
  };
  return '$kind $day';
}
