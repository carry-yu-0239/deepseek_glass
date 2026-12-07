/// Numbers are conservative local estimates; usage from the provider remains
/// the authoritative record of actual tokens. Current input is never cut.
enum ContextPart {
  history('历史对话'),
  project('项目摘录'),
  transcript('课堂转录'),
  classroomFiles('课堂资料'),
  quote('手动引用'),
  attachments('当前附件'),
  system('系统指令'),
  turn('提问及请求结构'),
  continuation('续写前文');

  const ContextPart(this.label);
  final String label;
}

class ContextManifest {
  const ContextManifest({
    required this.inputLimit,
    required this.estimatedInput,
    required this.mandatoryInput,
    required this.historyOmitted,
    required this.imagesArchived,
    required this.documentsArchived,
    this.parts = const {},
  });

  final int inputLimit, estimatedInput, mandatoryInput;
  final int historyOmitted, imagesArchived, documentsArchived;
  final Map<ContextPart, int> parts;

  factory ContextManifest.fromJson(Map json) => ContextManifest(
    inputLimit: json['inputLimit'] as int,
    estimatedInput: json['estimatedInput'] as int,
    mandatoryInput: json['mandatoryInput'] as int,
    historyOmitted: json['historyOmitted'] as int,
    imagesArchived: json['imagesArchived'] as int,
    documentsArchived: json['documentsArchived'] as int,
    parts: Map.unmodifiable({
      if (json['parts'] case final Map parts)
        for (final part in ContextPart.values)
          if (parts[part.name] case final int tokens when tokens > 0)
            part: tokens,
    }),
  );

  Map<String, Object> toJson() => {
    'inputLimit': inputLimit,
    'estimatedInput': estimatedInput,
    'mandatoryInput': mandatoryInput,
    'historyOmitted': historyOmitted,
    'imagesArchived': imagesArchived,
    'documentsArchived': documentsArchived,
    if (parts.isNotEmpty)
      'parts': {for (final item in parts.entries) item.key.name: item.value},
  };
}
