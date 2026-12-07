/// A locally resolvable locator, stored without duplicating source text.
class ProjectCitation {
  const ProjectCitation({
    required this.label,
    required this.fileId,
    required this.name,
    required this.passage,
  });

  final String label, fileId, name;
  final int passage;

  factory ProjectCitation.fromJson(Map json) => ProjectCitation(
    label: json['label'] as String,
    fileId: json['fileId'] as String,
    name: json['name'] as String,
    passage: json['passage'] as int,
  );

  Map<String, Object> toJson() => {
    'label': label,
    'fileId': fileId,
    'name': name,
    'passage': passage,
  };
}
