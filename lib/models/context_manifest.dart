/// Numbers are conservative local estimates; usage from the provider remains
/// the authoritative record of actual tokens. Current input is never cut.
class ContextManifest {
  const ContextManifest({
    required this.inputLimit,
    required this.estimatedInput,
    required this.mandatoryInput,
    required this.historyOmitted,
    required this.imagesArchived,
    required this.documentsArchived,
  });

  final int inputLimit, estimatedInput, mandatoryInput;
  final int historyOmitted, imagesArchived, documentsArchived;

  factory ContextManifest.fromJson(Map json) => ContextManifest(
    inputLimit: json['inputLimit'] as int,
    estimatedInput: json['estimatedInput'] as int,
    mandatoryInput: json['mandatoryInput'] as int,
    historyOmitted: json['historyOmitted'] as int,
    imagesArchived: json['imagesArchived'] as int,
    documentsArchived: json['documentsArchived'] as int,
  );

  Map<String, int> toJson() => {
    'inputLimit': inputLimit,
    'estimatedInput': estimatedInput,
    'mandatoryInput': mandatoryInput,
    'historyOmitted': historyOmitted,
    'imagesArchived': imagesArchived,
    'documentsArchived': documentsArchived,
  };
}
