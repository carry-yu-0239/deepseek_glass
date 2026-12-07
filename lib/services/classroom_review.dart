import 'dart:math' as math;

import '../models/classroom.dart';
import '../models/classroom_review.dart';

/// Parse only explicitly time-scoped review requests. A vague summary does
/// not authorize opening every classroom source or selecting a broader range.
class ClassroomReviewPlan {
  ClassroomReviewPlan._(this.scope, this.minutes);
  final String scope;
  final int minutes;

  static final _task = RegExp(
    r'总结|复习|梳理|回顾|概括|讲(?:了)?(?:什么|啥)|'
    r'\b(?:review|summari[sz]e|recap)\b',
    caseSensitive: false,
  );
  static final _full = RegExp(
    r'全课|整堂课|整节课|整场课|(?:整|全)(?:场|堂|节)(?:讲座|课程)|'
    r'\b(?:whole|entire|full)\s+(?:class|lecture)\b',
    caseSensitive: false,
  );
  static final _span = RegExp(
    r'(最初|开头|最早|前|刚才|最近|过去|最后|后)\s*'
    r'([0-9]{1,4}|[零一二两三四五六七八九十百]{1,5})\s*分钟|'
    r'\b(first|initial|last|past|recent|final)\s+([0-9]{1,4})\s*min(?:ute)?s?\b',
    caseSensitive: false,
  );

  static ClassroomReviewPlan? parse(String question) {
    if (!_task.hasMatch(question)) return null;
    final match = _span.firstMatch(question);
    if (match != null) {
      final word = (match[1] ?? match[3]!).toLowerCase();
      final raw = match[2] ?? match[4]!;
      final length = int.tryParse(raw) ?? _chineseMinutes(raw);
      if (length < 1) return null;
      final scope = switch (word) {
        '最初' || '开头' || '最早' || '前' || 'first' || 'initial' => 'opening',
        '最后' || '后' || 'final' => 'ending',
        _ => 'recent',
      };
      return ClassroomReviewPlan._(scope, length);
    }
    return _full.hasMatch(question) ? ClassroomReviewPlan._('class', 0) : null;
  }

  static int _chineseMinutes(String term) {
    const numbers = {
      '零': 0,
      '一': 1,
      '二': 2,
      '两': 2,
      '三': 3,
      '四': 4,
      '五': 5,
      '六': 6,
      '七': 7,
      '八': 8,
      '九': 9,
    };
    var pending = 0, total = 0;
    for (final char in term.split('')) {
      if (numbers[char] case final number?) {
        pending = number;
      } else {
        final unit = char == '百' ? 100 : 10;
        total += (pending == 0 ? 1 : pending) * unit;
        pending = 0;
      }
    }
    return total + pending;
  }

  ClassroomReviewSelection scan(
    ClassroomSnapshot snapshot, {
    DateTime? askedAt,
    int maxBuckets = 12,
  }) {
    final observed = <(DateTime, DateTime)>[
      for (final cue in snapshot.segments) (cue.startedAt, cue.endedAt),
      for (final receipt in snapshot.audioReceipts)
        (receipt.startedAt, receipt.endedAt),
    ];
    DateTime? first, last;
    for (final (start, end) in observed) {
      if (askedAt != null && end.isAfter(askedAt)) continue;
      if (first == null || start.isBefore(first)) first = start;
      if (last == null || end.isAfter(last)) last = end;
    }
    final recent = scope == 'recent';
    if (last == null || first == null) {
      // An active recent request still has a known requested range even if
      // no audio in it has finished; a whole-class start then is unknown.
      if (askedAt != null && recent) {
        first = askedAt;
        last = askedAt;
      } else {
        return ClassroomReviewSelection._(scope, const [], 0, 0);
      }
    }
    final length = Duration(minutes: minutes);
    final end = switch (scope) {
      'opening' => first.add(length),
      'recent' => askedAt ?? last,
      _ => last,
    };
    final start = switch (scope) {
      'recent' || 'ending' => end.subtract(length),
      _ => first,
    };
    final span = math.max(1, end.difference(start).inMilliseconds);
    const bucketWidth = 4 * 60 * 1000;
    final count = ((span + bucketWidth - 1) ~/ bucketWidth).clamp(
      1,
      maxBuckets,
    );
    final bins = List.generate(
      count,
      (i) => _ReviewBucket(
        start.add(Duration(milliseconds: span * i ~/ count)),
        start.add(Duration(milliseconds: span * (i + 1) ~/ count)),
      ),
    );
    int bucketIndex(DateTime time) {
      final index = bins.indexWhere((bucket) => time.isBefore(bucket.end));
      return index < 0 ? count - 1 : index;
    }

    var boundary = 0, totalGaps = 0;
    for (final cue in snapshot.segments) {
      if (cue.endedAt.isBefore(start) || !cue.startedAt.isBefore(end)) continue;
      if (cue.startedAt.isBefore(start) ||
          cue.endedAt.isAfter(end) ||
          (askedAt != null && cue.endedAt.isAfter(askedAt))) {
        boundary++;
        continue;
      }
      bins[bucketIndex(cue.startedAt)].cues.add(cue);
    }
    for (final gap in snapshot.audioReceipts) {
      if (gap.gapReason == null ||
          !gap.endedAt.isAfter(start) ||
          !gap.startedAt.isBefore(end) ||
          (askedAt != null && gap.endedAt.isAfter(askedAt)))
        continue;
      totalGaps++;
      for (final bucket in bins) {
        if (gap.endedAt.isAfter(bucket.start) &&
            gap.startedAt.isBefore(bucket.end)) {
          bucket.gaps++;
        }
      }
    }
    for (final bucket in bins) {
      bucket.cues.sort((a, b) {
        final time = a.startedAt.compareTo(b.startedAt);
        return time == 0 ? a.id.compareTo(b.id) : time;
      });
    }
    return ClassroomReviewSelection._(scope, bins, boundary, totalGaps);
  }
}

class _ReviewBucket {
  _ReviewBucket(this.start, this.end);
  final DateTime start, end;
  final cues = <ClassroomSegment>[];
  int gaps = 0;
}

class ClassroomReviewSelection {
  ClassroomReviewSelection._(
    this._scope,
    this._buckets,
    this._boundary,
    this.knownGaps,
  );

  final String _scope;
  final List<_ReviewBucket> _buckets;
  final int _boundary, knownGaps;

  /// Reserve evidence across the entire range before filling individual bins.
  /// Vary sampling within long windows, preserving chronological presentation.
  Iterable<ClassroomSegment> get ranked sync* {
    var depth = 0;
    while (true) {
      var more = false;
      for (final bucket in _buckets) {
        final list = bucket.cues;
        if (depth >= list.length) continue;
        more = true;
        var index = (depth ~/ 2);
        if (depth.isOdd) index = list.length - 1 - index;
        yield list[index];
      }
      if (!more) break;
      depth++;
    }
  }

  ClassroomReviewCoverage coverage(Set<String> included) {
    DateTime? from, through;
    final buckets = <ClassroomReviewBucket>[];
    for (final bin in _buckets) {
      for (final cue in bin.cues) {
        if (from == null || cue.startedAt.isBefore(from)) from = cue.startedAt;
        if (through == null || cue.endedAt.isAfter(through))
          through = cue.endedAt;
      }
      buckets.add(
        ClassroomReviewBucket(
          start: bin.start,
          end: bin.end,
          available: bin.cues.length,
          included: bin.cues.where((cue) => included.contains(cue.id)).length,
          knownGaps: bin.gaps,
        ),
      );
    }
    return ClassroomReviewCoverage(
      scope: _scope,
      buckets: List.unmodifiable(buckets),
      boundaryOmitted: _boundary,
      knownGaps: knownGaps,
      availableFrom: from,
      availableThrough: through,
    );
  }
}
