/// Counts and time bounds are distinct from the original source excerpts.
class ClassroomReviewBucket {
  const ClassroomReviewBucket({
    required this.start,
    required this.end,
    required this.available,
    required this.included,
    required this.knownGaps,
  });

  final DateTime start, end;
  final int available, included, knownGaps;

  factory ClassroomReviewBucket.fromJson(Map json) => ClassroomReviewBucket(
    start: DateTime.parse(json['start'] as String),
    end: DateTime.parse(json['end'] as String),
    available: json['available'] as int,
    included: json['included'] as int,
    knownGaps: json['knownGaps'] as int,
  );

  Map<String, Object> toJson() => {
    'start': start.toUtc().toIso8601String(),
    'end': end.toUtc().toIso8601String(),
    'available': available,
    'included': included,
    'knownGaps': knownGaps,
  };
}

class ClassroomReviewCoverage {
  ClassroomReviewCoverage({
    required this.scope,
    required this.buckets,
    required this.boundaryOmitted,
    required this.knownGaps,
    this.availableFrom,
    this.availableThrough,
  });

  final String scope;
  final List<ClassroomReviewBucket> buckets;
  final int boundaryOmitted, knownGaps;
  final DateTime? availableFrom, availableThrough;

  int get available =>
      buckets.fold(0, (total, bucket) => total + bucket.available);
  int get included =>
      buckets.fold(0, (total, bucket) => total + bucket.included);
  int get emptyBuckets =>
      buckets.where((bucket) => bucket.available == 0).length;
  String get mode => available == 0
      ? 'unavailable'
      : included == available && boundaryOmitted == 0
      ? 'full_range_scanned'
      : 'sampled';

  factory ClassroomReviewCoverage.fromJson(Map json) => ClassroomReviewCoverage(
    scope: json['scope'] as String,
    buckets: List.unmodifiable(
      (json['buckets'] as List).cast<Map>().map(ClassroomReviewBucket.fromJson),
    ),
    boundaryOmitted: json['boundaryOmitted'] as int,
    knownGaps: json['knownGaps'] as int? ?? 0,
    availableFrom: DateTime.tryParse(json['availableFrom'] as String? ?? ''),
    availableThrough: DateTime.tryParse(
      json['availableThrough'] as String? ?? '',
    ),
  );

  Map<String, Object> toJson() => {
    'scope': scope,
    'mode': mode,
    'buckets': [for (final bucket in buckets) bucket.toJson()],
    'boundaryOmitted': boundaryOmitted,
    'knownGaps': knownGaps,
    if (availableFrom case final from?)
      'availableFrom': from.toUtc().toIso8601String(),
    if (availableThrough case final end?)
      'availableThrough': end.toUtc().toIso8601String(),
  };
}
