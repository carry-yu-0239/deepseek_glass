import 'generation_settings.dart';

/// Null inherits this one field. No project/chat override contains a key or
/// a remote prediction consent flag.
class GenerationOverrides {
  const GenerationOverrides({
    this.model,
    this.effort,
    this.thinking,
    this.search,
    this.readLinks,
    this.undoSend,
  });

  final String? model, effort;
  final bool? thinking, search, readLinks, undoSend;

  bool get isEmpty =>
      model == null &&
      effort == null &&
      thinking == null &&
      search == null &&
      readLinks == null &&
      undoSend == null;

  factory GenerationOverrides.fromJson(Map json) => GenerationOverrides(
    model: const {'deepseek-flash', 'deepseek-v4-pro'}.contains(json['model'])
        ? json['model'] as String
        : null,
    effort: const {'low', 'high', 'max'}.contains(json['effort'])
        ? json['effort'] as String
        : null,
    thinking: json['thinking'] is bool ? json['thinking'] as bool : null,
    search: json['search'] is bool ? json['search'] as bool : null,
    readLinks: json['readLinks'] is bool ? json['readLinks'] as bool : null,
    undoSend: json['undoSend'] is bool ? json['undoSend'] as bool : null,
  );

  Map<String, Object> toJson() => {
    if (model case final value?) 'model': value,
    if (effort case final value?) 'effort': value,
    if (thinking case final value?) 'thinking': value,
    if (search case final value?) 'search': value,
    if (readLinks case final value?) 'readLinks': value,
    if (undoSend case final value?) 'undoSend': value,
  };

  GenerationOverrides set(String key, Object? value) =>
      GenerationOverrides.fromJson({...toJson(), key: value});

  static GenerationSettings resolve({
    required GenerationSettings global,
    GenerationOverrides project = const GenerationOverrides(),
    GenerationOverrides chat = const GenerationOverrides(),
    bool classroom = false,
    bool? turnThinking,
    bool? turnSearch,
  }) {
    final thinking =
        turnThinking ?? chat.thinking ?? project.thinking ?? global.thinking;
    // Opening a classroom keeps the initial offline default. Only a
    // classroom conversation setting or explicit send can broaden it.
    final search =
        turnSearch ??
        chat.search ??
        (classroom ? false : project.search ?? global.search);
    final readLinks =
        search && (chat.readLinks ?? project.readLinks ?? global.readLinks);
    return GenerationSettings.fromJson({
      ...global.toJson(),
      'model': chat.model ?? project.model ?? global.model,
      'effort': chat.effort ?? project.effort ?? global.effort,
      'thinking': thinking,
      'search': search,
      'readLinks': readLinks,
    });
  }

  @override
  bool operator ==(Object other) =>
      other is GenerationOverrides &&
      other.model == model &&
      other.effort == effort &&
      other.thinking == thinking &&
      other.search == search &&
      other.readLinks == readLinks &&
      other.undoSend == undoSend;

  @override
  int get hashCode =>
      Object.hash(model, effort, thinking, search, readLinks, undoSend);
}
