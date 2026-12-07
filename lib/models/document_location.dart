/// Location in the parsed source, independent of citation IDs and subject to
/// the source parser's actual capabilities. Never invent a paginated number.
class DocumentLocation {
  const DocumentLocation({
    this.page,
    this.lineFrom,
    this.lineThrough,
    this.paragraph,
    this.heading,
    this.kind,
    this.timeFrom,
    this.timeThrough,
  });

  final int? page, lineFrom, lineThrough, paragraph;
  final String? heading, kind;
  final String? timeFrom, timeThrough;

  String? get label {
    final position = switch ((page, lineFrom, lineThrough, paragraph)) {
      (final p?, _, _, _) => '第 $p 页',
      (_, final a?, final b?, _) when a != b => '第 $a–$b 行',
      (_, final a?, _, _) => '第 $a 行',
      (_, _, _, final n?) => '第 $n 段',
      _ => null,
    };
    final time = timeFrom != null && timeThrough != null
        ? '$timeFrom–$timeThrough'
        : null;
    final pieces = [
      position,
      time,
      heading,
      if (kind == 'note') '备注',
    ].nonNulls.where((item) => item.isNotEmpty).toList();
    return pieces.isEmpty ? null : pieces.join(' · ');
  }

  factory DocumentLocation.fromJson(Map json) => DocumentLocation(
    page: json['page'] as int?,
    lineFrom: json['lineFrom'] as int?,
    lineThrough: json['lineThrough'] as int?,
    paragraph: json['paragraph'] as int?,
    heading: json['heading'] as String?,
    kind: json['kind'] as String?,
    timeFrom: json['timeFrom'] as String?,
    timeThrough: json['timeThrough'] as String?,
  );

  Map<String, Object> toJson() => {
    if (page != null) 'page': page!,
    if (lineFrom != null) 'lineFrom': lineFrom!,
    if (lineThrough != null) 'lineThrough': lineThrough!,
    if (paragraph != null) 'paragraph': paragraph!,
    if (heading != null) 'heading': heading!,
    if (kind != null) 'kind': kind!,
    if (timeFrom != null) 'timeFrom': timeFrom!,
    if (timeThrough != null) 'timeThrough': timeThrough!,
  };
}

class ParsedDocument {
  const ParsedDocument({
    required this.name,
    required this.chunks,
    required this.locations,
    this.unavailablePages = const [],
    this.paginationPartial = false,
  });

  final String name;
  final List<String> chunks;
  final List<DocumentLocation> locations;
  final List<int> unavailablePages;
  final bool paginationPartial;
}
