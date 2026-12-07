enum AudioGapReason { expired, overflow, invalid, network, missing }

/// A sealed capture is owned by a single classroom and recording epoch.
class AudioJob {
  AudioJob({
    required this.classroomId,
    required this.captureEpoch,
    required this.captureSeq,
    required this.chunkId,
    required this.sampleStart,
    required this.sampleEnd,
    required this.startedAt,
    required this.endedAt,
    required this.byteLength,
    required this.expiresAt,
    this.authRevision = 0,
    this.attempts = 0,
    this.retryAt,
    this.transcript,
    this.providerRequestId,
    this.gapReason,
  }) {
    if (classroomId.isEmpty ||
        classroomId.length > 160 ||
        captureEpoch.isEmpty ||
        captureEpoch.length > 128 ||
        chunkId.isEmpty ||
        chunkId.length > 160 ||
        captureSeq < 0 ||
        sampleStart < 0 ||
        sampleEnd <= sampleStart ||
        endedAt.isBefore(startedAt) ||
        byteLength != 44 + 2 * (sampleEnd - sampleStart) ||
        byteLength > maxWavBytes ||
        authRevision < 0 ||
        attempts < 0 ||
        (transcript != null && gapReason != null)) {
      throw const FormatException('Invalid audio job');
    }
  }

  static const maxWavBytes = 650000;

  final String classroomId, captureEpoch, chunkId;
  final int captureSeq,
      sampleStart,
      sampleEnd,
      byteLength,
      authRevision,
      attempts;
  final DateTime startedAt, endedAt, expiresAt;
  final DateTime? retryAt;

  /// Null until ASR has returned. Empty is a valid completed recognition.
  final String? transcript, providerRequestId;
  final AudioGapReason? gapReason;

  bool sameCapture(AudioJob other) =>
      classroomId == other.classroomId &&
      captureEpoch == other.captureEpoch &&
      captureSeq == other.captureSeq &&
      chunkId == other.chunkId &&
      sampleStart == other.sampleStart &&
      sampleEnd == other.sampleEnd &&
      startedAt.millisecondsSinceEpoch ==
          other.startedAt.millisecondsSinceEpoch &&
      endedAt.millisecondsSinceEpoch == other.endedAt.millisecondsSinceEpoch &&
      byteLength == other.byteLength &&
      authRevision == other.authRevision;

  AudioJob progress({
    required int attempts,
    DateTime? retryAt,
    String? transcript,
    String? providerRequestId,
    AudioGapReason? gapReason,
  }) => AudioJob(
    classroomId: classroomId,
    captureEpoch: captureEpoch,
    captureSeq: captureSeq,
    chunkId: chunkId,
    sampleStart: sampleStart,
    sampleEnd: sampleEnd,
    startedAt: startedAt,
    endedAt: endedAt,
    byteLength: byteLength,
    expiresAt: expiresAt,
    authRevision: authRevision,
    attempts: attempts,
    retryAt: retryAt,
    transcript: transcript,
    providerRequestId: providerRequestId,
    gapReason: gapReason,
  );

  factory AudioJob.fromJson(Map<String, dynamic> json) {
    DateTime date(String key) =>
        DateTime.fromMillisecondsSinceEpoch(json[key] as int, isUtc: true);
    if (json['version'] != 1)
      throw const FormatException('Unknown audio job schema');
    return AudioJob(
      classroomId: json['classroom'] as String,
      captureEpoch: json['epoch'] as String,
      captureSeq: json['seq'] as int,
      chunkId: json['chunk'] as String,
      sampleStart: json['first'] as int,
      sampleEnd: json['last'] as int,
      startedAt: date('started'),
      endedAt: date('ended'),
      byteLength: json['bytes'] as int,
      expiresAt: date('expires'),
      authRevision: json['auth'] as int,
      attempts: json['attempts'] as int,
      retryAt: json['retry'] == null ? null : date('retry'),
      transcript: json['text'] as String?,
      providerRequestId: json['request'] as String?,
      gapReason: json['gap'] == null
          ? null
          : AudioGapReason.values.byName(json['gap'] as String),
    );
  }

  Map<String, Object?> toJson() => {
    'version': 1,
    'classroom': classroomId,
    'epoch': captureEpoch,
    'seq': captureSeq,
    'chunk': chunkId,
    'first': sampleStart,
    'last': sampleEnd,
    'started': startedAt.millisecondsSinceEpoch,
    'ended': endedAt.millisecondsSinceEpoch,
    'bytes': byteLength,
    'expires': expiresAt.millisecondsSinceEpoch,
    'auth': authRevision,
    'attempts': attempts,
    if (retryAt != null) 'retry': retryAt!.millisecondsSinceEpoch,
    if (transcript != null) 'text': transcript,
    if (providerRequestId != null) 'request': providerRequestId,
    if (gapReason != null) 'gap': gapReason!.name,
  };
}
