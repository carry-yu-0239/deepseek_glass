import 'dart:convert';

import 'package:cryptography/dart.dart';

import 'document_location.dart';

/// A locally resolvable locator, stored without duplicating source text.
class ProjectCitation {
  const ProjectCitation({
    required this.label,
    required this.fileId,
    required this.name,
    required this.passage,
    this.location,
    this.rawHash,
  });

  final String label, fileId, name;
  final int passage;
  final DocumentLocation? location;
  final String? rawHash;

  static String hashOf(String text) => const DartSha256()
      .hashSync(utf8.encode(text))
      .bytes
      .map((value) => value.toRadixString(16).padLeft(2, '0'))
      .join();

  factory ProjectCitation.fromJson(Map json) => ProjectCitation(
    label: json['label'] as String,
    fileId: json['fileId'] as String,
    name: json['name'] as String,
    passage: json['passage'] as int,
    location: json['location'] is Map
        ? DocumentLocation.fromJson(json['location'] as Map)
        : null,
    rawHash: json['rawHash'] as String?,
  );

  Map<String, Object> toJson() => {
    'label': label,
    'fileId': fileId,
    'name': name,
    'passage': passage,
    if (location case final value?) 'location': value.toJson(),
    if (rawHash case final hash?) 'rawHash': hash,
  };
}
