enum SamplingMode { automatic, temperature, topP }

class GenerationSettings {
  const GenerationSettings({
    this.model = 'deepseek-flash',
    this.maxTokens,
    this.effort = 'high',
    this.sampling = SamplingMode.automatic,
    this.temperature = 1,
    this.topP = 1,
    this.system = '',
    this.thinking = true,
    this.search = false,
    this.readLinks = true,
    this.predictions = false,
    this.predictionDisclosureVersion = 0,
  });

  final String model;
  final int? maxTokens;
  final String effort;
  final SamplingMode sampling;
  final double temperature;
  final double topP;
  final String system;
  final bool thinking, search, readLinks, predictions;
  final int predictionDisclosureVersion;
  static const currentPredictionDisclosure = 1;
  bool get remotePredictionsEnabled =>
      predictions && predictionDisclosureVersion == currentPredictionDisclosure;

  bool get isPro => model == 'deepseek-v4-pro';

  Map<String, dynamic> toJson() => {
    'model': model,
    'maxTokens': maxTokens,
    'effort': effort,
    'sampling': sampling.name,
    'temperature': temperature,
    'topP': topP,
    'system': system,
    'thinking': thinking,
    'search': search,
    'readLinks': readLinks,
    if (remotePredictionsEnabled) ...{
      'predictions': true,
      'predictionDisclosure': predictionDisclosureVersion,
    },
  };

  factory GenerationSettings.fromJson(Map<String, dynamic> json) {
    final tokens = json['maxTokens'];
    double number(String name, double min, double max) {
      final value = json[name];
      return value is num && value.isFinite
          ? value.clamp(min, max).toDouble()
          : 1;
    }

    return GenerationSettings(
      model: json['model'] == 'deepseek-v4-pro'
          ? 'deepseek-v4-pro'
          : 'deepseek-flash',
      maxTokens: tokens is int && tokens >= 1 && tokens <= 384000
          ? tokens
          : null,
      effort: const ['low', 'max'].contains(json['effort'])
          ? json['effort'] as String
          : 'high',
      sampling: SamplingMode.values.firstWhere(
        (value) => value.name == json['sampling'],
        orElse: () => SamplingMode.automatic,
      ),
      temperature: number('temperature', 0, 2),
      topP: number('topP', .01, 1),
      system: json['system'] is String ? json['system'] as String : '',
      thinking: json['thinking'] != false,
      search: json['search'] == true,
      readLinks: json['readLinks'] != false,
      predictions:
          json['predictions'] == true &&
          json['predictionDisclosure'] == currentPredictionDisclosure,
      predictionDisclosureVersion:
          json['predictionDisclosure'] == currentPredictionDisclosure
          ? currentPredictionDisclosure
          : 0,
    );
  }

  GenerationSettings withTools({
    bool? thinking,
    bool? search,
    bool? readLinks,
  }) => GenerationSettings.fromJson({
    ...toJson(),
    'thinking': thinking ?? this.thinking,
    'search': search ?? this.search,
    'readLinks': readLinks ?? this.readLinks,
  });
}
