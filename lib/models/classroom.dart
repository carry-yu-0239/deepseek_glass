import 'classroom_audio_job.dart';
import 'document_location.dart';

enum ClassroomPhase { idle, starting, recording, paused, stopping }

enum ClassroomTimePrecision {
  legacyInterpolated('legacy_interpolated'),
  capturedChunk('captured_chunk');

  const ClassroomTimePrecision(this.key);
  final String key;
}

/// A visible, timestamped fragment of a classroom recording.
class ClassroomSegment {
  const ClassroomSegment({
    required this.id,
    required this.text,
    required this.startedAt,
    required this.endedAt,
    this.timePrecision = ClassroomTimePrecision.legacyInterpolated,
  });
  final String id, text;
  final DateTime startedAt, endedAt;
  final ClassroomTimePrecision timePrecision;

  factory ClassroomSegment.fromJson(Map<String, dynamic> value) =>
      ClassroomSegment(
        id: value['id'] as String,
        text: value['text'] as String,
        startedAt: DateTime.parse(value['startedAt'] as String),
        endedAt: DateTime.parse(value['endedAt'] as String),
        timePrecision:
            value['timePrecision'] == ClassroomTimePrecision.capturedChunk.key
            ? ClassroomTimePrecision.capturedChunk
            : ClassroomTimePrecision.legacyInterpolated,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'endedAt': endedAt.toUtc().toIso8601String(),
    'timePrecision': timePrecision.key,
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
    this.locations = const [],
    this.unavailablePages = const [],
    this.paginationPartial = false,
  });
  final String id, name;
  final DateTime addedAt;
  final List<String> chunks;
  final List<DocumentLocation> locations;
  final List<int> unavailablePages;
  final bool paginationPartial;

  DocumentLocation? location(int index) =>
      index >= 0 && index < locations.length ? locations[index] : null;

  String citation(int zeroBasedIndex) => '$id.${zeroBasedIndex + 1}';

  factory ClassroomDocument.fromJson(Map<String, dynamic> value) =>
      ClassroomDocument(
        id: value['id'] as String,
        name: value['name'] as String,
        addedAt: DateTime.parse(value['addedAt'] as String),
        chunks: List<String>.unmodifiable(
          (value['chunks'] as List).cast<String>(),
        ),
        locations: List.unmodifiable(
          (value['locations'] as List? ?? const []).cast<Map>().map(
            DocumentLocation.fromJson,
          ),
        ),
        unavailablePages: List.unmodifiable(
          (value['unavailablePages'] as List? ?? const []).cast<int>(),
        ),
        paginationPartial: value['paginationPartial'] == true,
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'addedAt': addedAt.toUtc().toIso8601String(),
    'chunks': chunks,
    if (locations.isNotEmpty)
      'locations': [for (final item in locations) item.toJson()],
    if (unavailablePages.isNotEmpty) 'unavailablePages': unavailablePages,
    if (paginationPartial) 'paginationPartial': true,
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
    this.storageBytes,
    this.storageCapBytes,
  });
  final List<ClassroomSegment> segments;
  final List<ClassroomDocument> documents;
  final List<ClassroomAudioReceipt> audioReceipts;
  final int? storageBytes, storageCapBytes;

  ClassroomSnapshot withStorage(int bytes, int cap) => ClassroomSnapshot(
    segments: segments,
    documents: documents,
    audioReceipts: audioReceipts,
    nextSegment: nextSegment,
    nextDocument: nextDocument,
    storageBytes: bytes,
    storageCapBytes: cap,
  );

  // Persist monotonic counters even after deleting a document so an archived
  // answer never cites a newly imported document by the same ID.
  final int nextSegment, nextDocument;
}

/// A conversation's authorization to the source classroom. Live bindings have
/// no ceilings; descendants inherit only the evidence committed at the fork.
class ClassroomBinding {
  const ClassroomBinding.live(this.classroomId)
    : segmentLimit = null,
      documentLimit = null;

  const ClassroomBinding._(
    this.classroomId,
    this.segmentLimit,
    this.documentLimit,
  );

  final String classroomId;
  final int? segmentLimit, documentLimit;
  bool get isPinned => segmentLimit != null;

  factory ClassroomBinding.fromJson(Map json) {
    final id = json['id'] as String;
    final segment = json['segments'] as int?;
    final document = json['documents'] as int?;
    if (id.isEmpty ||
        id.length > 128 ||
        (segment == null) != (document == null) ||
        (segment != null && (segment < 1 || document! < 1))) {
      throw const FormatException('Invalid classroom binding');
    }
    return ClassroomBinding._(id, segment, document);
  }

  Map<String, Object?> toJson() => {
    'id': classroomId,
    if (segmentLimit case final value?) 'segments': value,
    if (documentLimit case final value?) 'documents': value,
  };

  ClassroomBinding inherit(ClassroomSnapshot snapshot) => isPinned
      ? this
      : ClassroomBinding._(
          classroomId,
          snapshot.nextSegment,
          snapshot.nextDocument,
        );

  ClassroomSnapshot viewOf(ClassroomSnapshot source) {
    final segmentsUpTo = segmentLimit;
    final documentsUpTo = documentLimit;
    if (segmentsUpTo == null || documentsUpTo == null) return source;
    bool within(String id, String prefix, int ceiling) {
      if (!id.startsWith(prefix)) return false;
      final value = int.tryParse(id.substring(prefix.length));
      return value != null && value > 0 && value < ceiling;
    }

    final segments = source.segments
        .where((segment) => within(segment.id, 'C', segmentsUpTo))
        .toList(growable: false);
    final segmentIds = segments.map((item) => item.id).toSet();
    return ClassroomSnapshot(
      segments: segments,
      documents: source.documents
          .where((document) => within(document.id, 'D', documentsUpTo))
          .toList(growable: false),
      // Unattributed gaps cannot be proven to have existed at the fork.
      audioReceipts: source.audioReceipts
          .where(
            (receipt) =>
                receipt.segmentIds.isNotEmpty &&
                receipt.segmentIds.every(segmentIds.contains),
          )
          .toList(growable: false),
      nextSegment: segmentsUpTo,
      nextDocument: documentsUpTo,
    );
  }
}
