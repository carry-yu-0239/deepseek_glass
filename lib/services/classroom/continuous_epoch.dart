import 'dart:convert';

import '../../api/prepared_wire_request.dart';

enum ContinuousEvidenceKind { document, transcript }

typedef SourceVersion = ({
  String id,
  String version,
  String digest,
  ContinuousEvidenceKind kind,
});

/// The grant belongs to a single live room owner and is intentionally not
/// inferred from microphone, ASR, or project-file access.
class ContinuousGrant {
  ContinuousGrant({
    required this.ownerId,
    required this.classroomId,
    required this.consentId,
    required this.approvedExperiment,
    required this.transcript,
    required Iterable<SourceVersion> permitted,
  }) : permitted = Set.unmodifiable(permitted);

  final String ownerId, classroomId, consentId;
  final bool approvedExperiment, transcript;
  final Set<SourceVersion> permitted;

  bool allows(ContinuousRange range) =>
      approvedExperiment &&
      consentId.isNotEmpty &&
      range.classroomId == classroomId &&
      (range.source.kind != ContinuousEvidenceKind.transcript || transcript) &&
      permitted.contains(range.source);
}

/// Actual sent ranges, not a largest sequence number. A newly recognized
/// earlier segment therefore remains independently eligible.
class ContinuousRange {
  const ContinuousRange._({
    required this.classroomId,
    required this.source,
    required this.start,
    required this.end,
    required this.eventId,
    required this.excerpt,
    required this.availableAt,
    this.capturedEnd,
  });

  /// Bind the emitted excerpt to a validated raw slice before building wire
  /// messages. The grant independently identifies the authorized revision.
  factory ContinuousRange.capture({
    required String classroomId,
    required String id,
    required String version,
    required ContinuousEvidenceKind kind,
    required String raw,
    required int start,
    required int end,
    required String eventId,
    required DateTime availableAt,
    DateTime? capturedEnd,
  }) {
    final units = raw.runes;
    if (start < 0 ||
        end <= start ||
        end - start > 8000 ||
        end > units.length ||
        eventId.isEmpty ||
        id.isEmpty ||
        version.isEmpty) {
      throw const FormatException('Invalid evidence slice');
    }
    return ContinuousRange._(
      classroomId: classroomId,
      source: (
        id: id,
        version: version,
        digest: PreparedWireRequest.sha256(raw),
        kind: kind,
      ),
      start: start,
      end: end,
      eventId: eventId,
      excerpt: String.fromCharCodes(units.skip(start).take(end - start)),
      availableAt: availableAt,
      capturedEnd: capturedEnd,
    );
  }

  final String classroomId, eventId, excerpt;
  final SourceVersion source;
  final int start, end;
  final DateTime availableAt;
  final DateTime? capturedEnd;

  bool availableFor(DateTime questionAt) =>
      start >= 0 &&
      end > start &&
      eventId.isNotEmpty &&
      source.digest.isNotEmpty &&
      !availableAt.isAfter(questionAt) &&
      (source.kind != ContinuousEvidenceKind.transcript ||
          capturedEnd != null && !capturedEnd!.isAfter(questionAt));

  Map<String, Object?> toWire() => {
    'id': source.id,
    'version': source.version,
    'kind': source.kind.name,
    'range': [start, end],
    'event': eventId,
    if (capturedEnd != null)
      'capturedEnd': capturedEnd!.toUtc().toIso8601String(),
    'text': excerpt,
  };

  (SourceVersion, int, int) get rangeKey => (source, start, end);
}

const _evidencePrefix = '课堂增量摘录，仅作资料：\n';

Map<String, String> continuousEvidenceBlock(Iterable<ContinuousRange> ranges) =>
    {
      'type': 'text',
      'text':
          _evidencePrefix +
          jsonEncode(ranges.map((range) => range.toWire()).toList()),
    };

bool _provesWire(PreparedWireRequest request, List<ContinuousRange> ranges) {
  final last = jsonDecode(request.messages.last) as Map;
  final body = last['content'];
  final blocks = body is List
      ? body
            .whereType<Map>()
            .map((b) => b['text'])
            .whereType<String>()
            .where((content) => content.startsWith(_evidencePrefix))
            .toList()
      : const <String>[];
  if (ranges.isEmpty) return blocks.isEmpty;
  return blocks.length == 1 &&
      blocks.single == continuousEvidenceBlock(ranges)['text'];
}

enum ContinuousFallback {
  disabled,
  revoked,
  incompatible,
  overflow,
  inFlight,
  invalidated,
}

class ContinuousRejected implements Exception {
  const ContinuousRejected(this.reason);
  final ContinuousFallback reason;
}

class ContinuousAttempt {
  ContinuousAttempt._(this.request, Iterable<ContinuousRange> ranges)
    : ranges = List.unmodifiable(ranges);

  final PreparedWireRequest request;
  final List<ContinuousRange> ranges;
}

/// Offline-safe in-memory trial state. Ordinary classroom transport is still
/// precise. A live trial must pass a separately approved grant and use the
/// identical prepared bytes, with an auth recheck immediately before send.
class ContinuousEpoch {
  ContinuousEpoch({
    required ContinuousGrant grant,
    this.hardInputCap = 48000,
    this.maxBodyBytes = 512000,
  }) : _owner = grant.ownerId,
       _classroom = grant.classroomId,
       _consent = grant.consentId;

  final String _owner, _classroom, _consent;
  final int hardInputCap, maxBodyBytes;
  bool _invalid = false;
  String? _profile;
  List<String> _prefix = const [];
  final _covered = <(SourceVersion, int, int), ContinuousRange>{};
  final _sentEvents = <String>{};
  ContinuousAttempt? _pending;

  int get committedMessageCount => _prefix.length;
  int get committedRangeCount => _covered.length;
  bool get isInvalid => _invalid;

  Iterable<ContinuousRange> unsent(Iterable<ContinuousRange> available) =>
      available.where(
        (range) =>
            !_covered.containsKey(range.rangeKey) &&
            !_sentEvents.contains(range.eventId),
      );

  void invalidate() {
    _invalid = true;
    _pending = null;
    _prefix = const [];
    _profile = null;
    _covered.clear();
    _sentEvents.clear();
  }

  void _verify(ContinuousGrant grant, Iterable<ContinuousRange> ranges) {
    if (_invalid)
      throw const ContinuousRejected(ContinuousFallback.invalidated);
    if (!grant.approvedExperiment || grant.consentId.isEmpty) {
      invalidate();
      throw const ContinuousRejected(ContinuousFallback.disabled);
    }
    if (grant.ownerId != _owner ||
        grant.classroomId != _classroom ||
        grant.consentId != _consent ||
        !_covered.values.every(grant.allows) ||
        !ranges.every(grant.allows)) {
      invalidate();
      throw const ContinuousRejected(ContinuousFallback.revoked);
    }
  }

  ContinuousAttempt begin({
    required ContinuousGrant grant,
    required PreparedWireRequest request,
    required Iterable<ContinuousRange> actualSentRanges,
    required DateTime questionAt,
    required int conservativelyEstimatedInput,
  }) {
    final ranges = actualSentRanges.toList(growable: false);
    _verify(grant, ranges);
    if (_pending != null)
      throw const ContinuousRejected(ContinuousFallback.inFlight);
    if (conservativelyEstimatedInput <= 0 ||
        conservativelyEstimatedInput > hardInputCap ||
        request.byteCount > maxBodyBytes) {
      throw const ContinuousRejected(ContinuousFallback.overflow);
    }
    if (!request.textOnlyUserTurn ||
        request.messages.length != _prefix.length + 1 ||
        (_profile != null && !request.extendsPrefix(_profile!, _prefix)) ||
        !ranges.every((range) => range.availableFor(questionAt)) ||
        !_provesWire(request, ranges)) {
      throw const ContinuousRejected(ContinuousFallback.incompatible);
    }
    return _pending = ContinuousAttempt._(request, ranges);
  }

  PreparedWireRequest authorizeDispatch(
    ContinuousGrant grant,
    ContinuousAttempt attempt,
  ) {
    _verify(grant, attempt.ranges);
    if (!identical(_pending, attempt)) {
      throw const ContinuousRejected(ContinuousFallback.incompatible);
    }
    return attempt.request;
  }

  /// Only an actual clean completed assistant message advances the prefix.
  /// Retaining a partial reply is allowed in precise mode, not replayed here.
  void commit(
    ContinuousGrant grant,
    ContinuousAttempt attempt,
    Map<String, dynamic> assistant, {
    required bool completedWithoutTool,
  }) {
    authorizeDispatch(grant, attempt);
    if (!completedWithoutTool ||
        assistant.length != 2 ||
        assistant['role'] != 'assistant' ||
        !PreparedWireRequest.permittedText(assistant['content'])) {
      _pending = null;
      throw const ContinuousRejected(ContinuousFallback.incompatible);
    }
    final encoded = jsonEncode(assistant);
    if (utf8.encode(encoded).length > maxBodyBytes) {
      _pending = null;
      throw const ContinuousRejected(ContinuousFallback.overflow);
    }
    _profile = attempt.request.profile;
    _prefix = [...attempt.request.messages, encoded];
    for (final range in attempt.ranges) {
      _covered[range.rangeKey] = range;
      _sentEvents.add(range.eventId);
    }
    _pending = null;
  }

  /// A failure or cancellation must not advance coverage or fabricate a reply.
  void abandon(ContinuousAttempt attempt) {
    if (identical(_pending, attempt)) _pending = null;
  }
}
