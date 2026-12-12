import '../models/chat_message.dart';
import '../models/classroom.dart';

enum ClassroomQueryIntent { quote, followUp, time, comparison, concept }

/// A deterministic retrieval hypothesis, never a replacement for user input.
/// It contains only local search keys and verified source IDs, not model output.
class ClassroomQueryPlan {
  const ClassroomQueryPlan._({
    required this.intent,
    required this.queries,
    this.priorCitations = const {},
    this.clockSeconds,
    this.documentPage,
    this.slidesOnly = false,
    this.pdfOnly = false,
  });

  final ClassroomQueryIntent intent;
  final List<String> queries;
  final Set<String> priorCitations;
  final int? clockSeconds, documentPage;
  final bool slidesOnly, pdfOnly;

  static final _followUp = RegExp(
    r'^(?:(?:那|那么|所以)\s*[，,]?\s*)?(?:'
    r'再举个例子|举个例子|展开讲讲|继续讲|说简单点|能再解释一下吗|为什么|为何|为什么(?:要)?(?:这么|这样|那样)(?:做|设计|处理|安排|实现)?|(?:怎么|如何)(?:推导|证明|理解)(?:它|这个|这一点)|'
    r'(?:这样|这么)(?:做|设计|处理)(?:的)?(?:原因|好处|坏处|目的)|'
    r'(?:那|这|它)(?:又|还)?(?:有什么用|有什么区别|有什么影响)|'
    r'(?:前|后|第[一二三四1234])(?:一)?(?:种|个)呢|'
    r'(?:再|继续)(?:讲|解释|推导)(?:一下)?(?:它|这个|这一点)'
    r')(?:[？?。.!！\s]*)$|'
    r'^(?:(?:then|so|and)\s*,?\s+)?(?:'
    r'why|why\s+(?:(?:is|was)\s+(?:it|that)(?:\s+(?:designed|done|needed|used)\s+(?:like\s+)?(?:this|that|way))?|'
    r'(?:do|did|would)\s+(?:we|they|you)\s+(?:do|use|design|need)\s+(?:it|this|that))|'
    r'what about the (?:first|second|other|former|latter)(?: one)?|'
    r'(?:explain|derive) (?:it|this|that)(?: further)?'
    r')[?.!\s]*$',
    caseSensitive: false,
  );
  static final _clock = RegExp(
    r'(?:^|[^\d:])([01]?\d|2[0-3]):([0-5]\d)(?::([0-5]\d))?(?![\d:])',
  );
  static final _page = RegExp(
    r'第\s*([1-9][0-9]{0,2})\s*页|\b(?:page|slide)\s+([1-9][0-9]{0,2})\b',
    caseSensitive: false,
  );
  static final _compare = RegExp(
    r'^(?:请)?(?:比较|对比|compare\s+)?\s*(.+?)\s*(?:和|与|\band\b|\bvs\.?|\bversus\b)\s*(.+?)'
    r'(?:有什么(?:区别|异同)|的(?:区别|异同)|区别|对比|比较|[？?])?$',
    caseSensitive: false,
  );

  factory ClassroomQueryPlan.build(
    String question, {
    required ClassroomSnapshot snapshot,
    String? classroomId,
    Iterable<ChatMessage> history = const [],
    Set<String> allowedWorkspaceIds = const {},
    bool hasExplicitQuote = false,
  }) {
    final query = String.fromCharCodes(question.trim().runes.take(2400));
    ClassroomQueryPlan direct(ClassroomQueryIntent intent, {int? clock}) =>
        ClassroomQueryPlan._(
          intent: intent,
          queries: [query],
          clockSeconds: clock,
        );
    if (hasExplicitQuote) return direct(ClassroomQueryIntent.quote);
    if (_page.firstMatch(query) case final page?) {
      return ClassroomQueryPlan._(
        intent: ClassroomQueryIntent.concept,
        queries: [query],
        documentPage: int.parse(page[1] ?? page[2]!),
        pdfOnly: RegExp(r'pdf', caseSensitive: false).hasMatch(query),
        slidesOnly: RegExp(
          r'ppt|课件|幻灯片|\bslide\b',
          caseSensitive: false,
        ).hasMatch(query),
      );
    }
    final time = _clock.firstMatch(query);
    // A literal clock is an anchor only in a time-locating question. Avoid
    // misclassifying e.g. a ratio or an address inside a code question.
    if (time != null &&
        RegExp(
          r'老师|讲|分钟|时间|那段|课堂|例子|\b(?:at|around)\b',
          caseSensitive: false,
        ).hasMatch(query)) {
      return direct(
        ClassroomQueryIntent.time,
        clock:
            int.parse(time[1]!) * 3600 +
            int.parse(time[2]!) * 60 +
            int.parse(time[3] ?? '0'),
      );
    }
    if (classroomId != null && _followUp.hasMatch(query)) {
      final present = {
        ...snapshot.segments.map((entry) => entry.id),
        for (final document in snapshot.documents)
          for (var i = 0; i < document.chunks.length; i++)
            if (document.chunks[i].trim().isNotEmpty) document.citation(i),
      };
      final turns = history.toList(growable: false);
      Set<String>? lastCitations;
      // Only step across consecutive proven completed pairs. An ordinary or
      // unrelated intervening turn ends the chain; no hidden-class fallback.
      for (
        var i = turns.length - 1, depth = 0;
        i > 0 && depth < 4;
        i -= 2, depth++
      ) {
        final reply = turns[i];
        final previous = turns[i - 1];
        final proof = reply.requestEvidence;
        final bound = proof?.classroom;
        if (reply.isUser ||
            !previous.isUser ||
            reply.status != MessageStatus.completed ||
            bound == null ||
            bound.classroomId != classroomId ||
            bound.citations.isEmpty ||
            !present.containsAll(bound.citations) ||
            !allowedWorkspaceIds.containsAll(proof!.workspaceIds)) {
          break;
        }
        lastCitations ??= bound.citations;
        final subject = String.fromCharCodes(
          previous.content.trim().runes.take(600),
        );
        if (subject.isNotEmpty && !_followUp.hasMatch(subject)) {
          return ClassroomQueryPlan._(
            intent: ClassroomQueryIntent.followUp,
            queries: [subject],
            priorCitations: lastCitations,
          );
        }
      }
      return direct(ClassroomQueryIntent.followUp);
    }
    if (RegExp(
      r'比较|对比|区别|异同|\b(?:compare|vs\.?|versus)\b',
      caseSensitive: false,
    ).hasMatch(query)) {
      final pair = _compare.firstMatch(query);
      if (pair != null) {
        return ClassroomQueryPlan._(
          intent: ClassroomQueryIntent.comparison,
          queries: [query, pair[1]!.trim(), pair[2]!.trim()],
        );
      }
    }
    return direct(ClassroomQueryIntent.concept);
  }

  bool inClockWindow(ClassroomSegment segment) {
    final clock = clockSeconds;
    if (clock == null) return true;
    int at(DateTime instant) {
      final local = instant.toLocal();
      return local.hour * 3600 + local.minute * 60 + local.second;
    }

    final first = at(segment.startedAt);
    final last =
        first + segment.endedAt.difference(segment.startedAt).inSeconds;
    return [
      clock - 86400,
      clock,
      clock + 86400,
    ].any((value) => value >= first - 45 && value <= last + 45);
  }
}
