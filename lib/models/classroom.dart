import 'classroom_audio_job.dart';

/// A visible, timestamped fragment of a classroom recording.
class ClassroomSegment {
  const ClassroomSegment({
    required this.id,
    required this.text,
    required this.startedAt,
    required this.endedAt,
  });
  final String id, text;
  final DateTime startedAt, endedAt;

  factory ClassroomSegment.fromJson(Map<String, dynamic> value) =>
      ClassroomSegment(
        id: value['id'] as String,
        text: value['text'] as String,
        startedAt: DateTime.parse(value['startedAt'] as String),
        endedAt: DateTime.parse(value['endedAt'] as String),
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'endedAt': endedAt.toUtc().toIso8601String(),
  };
}

/// Locally extracted readable document content. Source bytes are never sent
/// automatically; the assistant gets only ranked excerpts at question time.
class ClassroomDocument {
  const ClassroomDocument({
    required this.id,
    required this.name,
    required this.addedAt,
    required this.chunks,
  });
  final String id, name;
  final DateTime addedAt;
  final List<String> chunks;

  String citation(int zeroBasedIndex) => '$id.${zeroBasedIndex + 1}';

  factory ClassroomDocument.fromJson(Map<String, dynamic> value) =>
      ClassroomDocument(
        id: value['id'] as String,
        name: value['name'] as String,
        addedAt: DateTime.parse(value['addedAt'] as String),
        chunks: List<String>.unmodifiable(
          (value['chunks'] as List).cast<String>(),
        ),
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'addedAt': addedAt.toUtc().toIso8601String(),
    'chunks': chunks,
  };
}

/// Durable source identity and capture bounds, independent of subtitle splits.
class ClassroomAudioReceipt {
  ClassroomAudioReceipt({
    required this.chunkId,
    required this.captureEpoch,
    required this.captureSeq,
    required this.sampleStart,
    required this.sampleEnd,
    required this.startedAt,
    required this.endedAt,
    required Iterable<String> segmentIds,
    this.rawText,
    this.gapReason,
  }) : segmentIds = List.unmodifiable(segmentIds) {
    if (chunkId.isEmpty ||
        chunkId.length > 160 ||
        captureEpoch.isEmpty ||
        captureEpoch.length > 128 ||
        captureSeq < 0 ||
        sampleStart < 0 ||
        sampleEnd <= sampleStart ||
        endedAt.isBefore(startedAt) ||
        (rawText == null) == (gapReason == null)) {
      throw const FormatException('Invalid classroom audio receipt');
    }
  }

  final String chunkId, captureEpoch;
  final int captureSeq, sampleStart, sampleEnd;
  final DateTime startedAt, endedAt;
  final List<String> segmentIds;
  final String? rawText;
  final AudioGapReason? gapReason;

  factory ClassroomAudioReceipt.fromJson(Map<String, dynamic> json) =>
      ClassroomAudioReceipt(
        chunkId: json['chunk'] as String,
        captureEpoch: json['epoch'] as String,
        captureSeq: json['seq'] as int,
        sampleStart: json['first'] as int,
        sampleEnd: json['last'] as int,
        startedAt: DateTime.parse(json['started'] as String),
        endedAt: DateTime.parse(json['ended'] as String),
        segmentIds: (json['segments'] as List).cast<String>(),
        rawText: json['raw'] as String?,
        gapReason: json['gap'] == null
            ? null
            : AudioGapReason.values.byName(json['gap'] as String),
      );

  Map<String, Object?> toJson() => {
    'chunk': chunkId,
    'epoch': captureEpoch,
    'seq': captureSeq,
    'first': sampleStart,
    'last': sampleEnd,
    'started': startedAt.toUtc().toIso8601String(),
    'ended': endedAt.toUtc().toIso8601String(),
    'segments': segmentIds,
    if (rawText != null) 'raw': rawText,
    if (gapReason != null) 'gap': gapReason!.name,
  };
}

class ClassroomSnapshot {
  const ClassroomSnapshot({
    this.segments = const [],
    this.documents = const [],
    this.audioReceipts = const [],
    this.nextSegment = 1,
    this.nextDocument = 1,
  });
  final List<ClassroomSegment> segments;
  final List<ClassroomDocument> documents;
  final List<ClassroomAudioReceipt> audioReceipts;

  // Persist monotonic counters even after deleting a document so an archived
  // answer never cites a newly imported document by the same ID.
  final int nextSegment, nextDocument;
}
