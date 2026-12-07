/// Describes the frozen evidence boundary, not the clock when a later upload
/// completed. The queue count describes all outstanding work, not older audio.
class ClassroomCoverage {
  const ClassroomCoverage({
    required this.askedAt,
    this.latestSuccessfulAt,
    this.capturedSample,
    this.sealedSample,
    this.acceptedThrough,
    this.resolvedThrough,
    this.pendingBeforeCutoff = 0,
    this.queuePending,
    this.terminalGaps = 0,
    this.latestMayBeIncomplete = false,
  });

  final DateTime askedAt;
  final DateTime? latestSuccessfulAt;
  final int? capturedSample,
      sealedSample,
      acceptedThrough,
      resolvedThrough,
      queuePending;
  final int pendingBeforeCutoff, terminalGaps;
  final bool latestMayBeIncomplete;

  factory ClassroomCoverage.fromJson(Map json) => ClassroomCoverage(
    askedAt: DateTime.parse(json['askedAt'] as String),
    latestSuccessfulAt: DateTime.tryParse(
      json['latestSuccessfulAt'] as String? ?? '',
    ),
    capturedSample: json['capturedSample'] as int?,
    sealedSample: json['sealedSample'] as int?,
    acceptedThrough: json['acceptedThrough'] as int?,
    resolvedThrough: json['resolvedThrough'] as int?,
    pendingBeforeCutoff: json['pendingBeforeCutoff'] as int? ?? 0,
    queuePending: json['queuePending'] as int?,
    terminalGaps: json['terminalGaps'] as int? ?? 0,
    latestMayBeIncomplete: json['latestMayBeIncomplete'] == true,
  );

  Map<String, Object?> toJson() => {
    'askedAt': askedAt.toUtc().toIso8601String(),
    if (latestSuccessfulAt case final time?)
      'latestSuccessfulAt': time.toUtc().toIso8601String(),
    if (capturedSample case final n?) 'capturedSample': n,
    if (sealedSample case final n?) 'sealedSample': n,
    if (acceptedThrough case final n?) 'acceptedThrough': n,
    if (resolvedThrough case final n?) 'resolvedThrough': n,
    if (pendingBeforeCutoff > 0) 'pendingBeforeCutoff': pendingBeforeCutoff,
    if (queuePending case final n?) 'queuePending': n,
    if (terminalGaps > 0) 'terminalGaps': terminalGaps,
    if (latestMayBeIncomplete) 'latestMayBeIncomplete': true,
  };

  String get evidenceNote => [
    '[课堂转录状态]',
    '提问截止：${askedAt.toUtc().toIso8601String()}。',
    if (latestSuccessfulAt case final time?)
      '冻结范围内最新转写结束于 ${time.toUtc().toIso8601String()}。'
    else
      '冻结范围内没有可用转写。',
    if (pendingBeforeCutoff > 0) '已知有 $pendingBeforeCutoff 段截止前录音尚未完成。',
    if (terminalGaps > 0) '证据范围内有 $terminalGaps 段明确缺口。',
    if (latestMayBeIncomplete) '截至提问时可能还有未转录音频。仅依据已就绪的片段，不要把旧片段当作老师刚说的话。',
  ].join(' ');
}
