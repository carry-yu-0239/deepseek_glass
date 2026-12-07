import 'dart:convert';

import 'classroom.dart';
import 'classroom_review.dart';
import 'draft_snapshot.dart';

/// Local encrypted record of the exact ranges included in a provider request.
/// Source IDs resolve only within the bound classroom and an authorized view.
class ClassroomTurnExcerpt {
  const ClassroomTurnExcerpt({
    required this.range,
    required this.label,
    required this.explicit,
  });

  final DraftClassroomQuote range;
  final String label;
  final bool explicit;

  factory ClassroomTurnExcerpt.fromJson(Map json) => ClassroomTurnExcerpt(
    range: DraftClassroomQuote.fromJson(json['range'] as Map),
    label: json['label'] as String,
    explicit: json['explicit'] == true,
  );

  Map<String, Object?> toJson() => {
    'range': range.toJson(),
    'label': label,
    'explicit': explicit,
  };
}

class ClassroomTurnManifest {
  ClassroomTurnManifest({
    required this.roomId,
    required this.promptVersion,
    required this.taskPreset,
    this.review,
    required Iterable<ClassroomTurnExcerpt> excerpts,
  }) : excerpts = List.unmodifiable(excerpts);

  final String roomId, taskPreset;
  final int promptVersion;
  final ClassroomReviewCoverage? review;
  final List<ClassroomTurnExcerpt> excerpts;

  late final Set<String> citations = Set.unmodifiable(
    excerpts.map((excerpt) => excerpt.range.snippetId),
  );

  /// Check against an already authorization-filtered snapshot. A matching
  /// citation ID alone does not prove that the same raw range still exists.
  bool matchesSnapshot(ClassroomSnapshot snapshot) {
    final keys = citations;
    final raw = <String, String>{
      for (final cue in snapshot.segments)
        if (keys.contains(cue.id)) cue.id: cue.text,
      for (final doc in snapshot.documents)
        for (var i = 0; i < doc.chunks.length; i++)
          if (keys.contains(doc.citation(i))) doc.citation(i): doc.chunks[i],
    };
    return excerpts.every((entry) {
      final ref = entry.range;
      final text = raw[ref.snippetId];
      return text != null &&
          ref.sourceHash != null &&
          ref.start != null &&
          ref.end != null &&
          ref.matches(text);
    });
  }

  String contextBlock() {
    if (excerpts.isEmpty && review == null) return '';
    final payload =
        jsonEncode({
              'promptVersion': promptVersion,
              'taskPreset': taskPreset,
              if (review case final value?) 'reviewCoverage': value.toJson(),
              'excerpts': [
                for (final entry in excerpts)
                  {
                    'citation': entry.range.snippetId,
                    'label': entry.label,
                    'text': entry.range.text,
                    if (entry.explicit) 'selected': true,
                    if (entry.range.start != null) 'start': entry.range.start,
                    if (entry.range.end != null) 'end': entry.range.end,
                  },
              ],
            })
            .replaceAll('<', r'\u003c')
            .replaceAll('>', r'\u003e')
            .replaceAll('&', r'\u0026');
    return '<课堂资料>\n$payload\n</课堂资料>';
  }

  factory ClassroomTurnManifest.fromJson(Map json) {
    if (json['schema'] != 1) {
      throw const FormatException('Unknown classroom manifest schema');
    }
    return ClassroomTurnManifest(
      roomId: json['roomId'] as String,
      promptVersion: json['promptVersion'] as int,
      taskPreset: json['taskPreset'] as String,
      review: json['review'] is Map
          ? ClassroomReviewCoverage.fromJson(json['review'] as Map)
          : null,
      excerpts: (json['excerpts'] as List).cast<Map>().map(
        ClassroomTurnExcerpt.fromJson,
      ),
    );
  }

  Map<String, Object?> toJson() => {
    'schema': 1,
    'roomId': roomId,
    'promptVersion': promptVersion,
    'taskPreset': taskPreset,
    if (review case final value?) 'review': value.toJson(),
    'excerpts': [for (final item in excerpts) item.toJson()],
  };
}
