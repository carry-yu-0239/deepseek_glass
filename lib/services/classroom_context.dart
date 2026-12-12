import 'dart:collection';

import '../models/classroom.dart';
import '../models/classroom_review.dart';
import '../models/classroom_turn_manifest.dart';
import '../models/draft_snapshot.dart';
import 'classroom_query_plan.dart';
import 'classroom_review.dart';
import 'classroom_tutor_prompt.dart';
import 'evidence_rank.dart';

class ClassroomEvidenceSnippet {
  const ClassroomEvidenceSnippet({
    required this.range,
    required this.label,
    this.selected = false,
  });
  final DraftClassroomQuote range;
  final String label;
  final bool selected;
  String get citation => range.snippetId;
  String get text => range.text;
}

class ClassroomContextResult {
  const ClassroomContextResult({
    required this.snippets,
    this.task = ClassroomTutorTask.quickExplain,
    this.invalidSelection = false,
    this.review,
    this.requiresClassroom = false,
  });
  String get userContent => manifest('').contextBlock();
  final List<ClassroomEvidenceSnippet> snippets;
  final ClassroomTutorTask task;
  final bool invalidSelection, requiresClassroom;
  final ClassroomReviewCoverage? review;

  ClassroomTurnManifest manifest(String roomId) => ClassroomTurnManifest(
    roomId: roomId,
    promptVersion: ClassroomTutorPrompt.version,
    taskPreset: task.key,
    review: review,
    excerpts: snippets.map(
      (snippet) => ClassroomTurnExcerpt(
        range: snippet.range,
        label: snippet.label,
        explicit: snippet.selected,
      ),
    ),
  );
}

class ClassroomContext {
  ClassroomContext._();

  static const maxSnippetRunes = 380;
  static const maxExcerptRunes = 2050;
  static const maxSnippets = 7;
  static const maxExplicitRunes = 12000;
  static const _maxCachedTerms = 1800;
  static final _terms = LinkedHashMap<String, List<String>>();
  static final _canonicalSpacing = RegExp(
    r'[^\p{Letter}\p{Number}]+',
    unicode: true,
  );
  static final _white = RegExp(r'\s+');
  static final _hasLatin = RegExp(r'[a-z]');
  static final _classReference = RegExp(
    r'刚才|方才|老师(?:说|讲|提(?:到|及))|上一段|前一段|课上|课堂上|这[一]?段|'
    r'\b(?:earlier|in (?:the )?class|what did the teacher (?:say|mention)|'
    r'the (?:last|previous) (?:part|segment))\b',
    caseSensitive: false,
  );
  static final _questionFiller = RegExp(
    r'什么是|是什么意思|是什么|什么叫|有什么|能不能|怎么|如何|什么|'
    r'帮我|请问|请你|讲一下|说一下|讲讲|解释一下|一下|哪些|以及|'
    r'我们|你们|他们|今天|明天|昨天|现在|这个|那个|这些|那些',
  );
  static final _pointingAtMaterial = RegExp(
    r'^(?:请问[，,\s]*)?(?:这(?:个|份|篇)?\s*(?:是\s*(?:什么|啥)(?:情况|东西)?|(?:讲|说|写)\s*(?:了)?\s*(?:什么|啥))|what is this|what does this (?:say|mean))[。！？?!\s]*$',
    caseSensitive: false,
  );
  static final _excludeFiles = RegExp(
    r'(?:不要(?:用|看|参考)|不用|不看|不参考|别(?:用|看|参考)|忽略)\s*(?:(?:这个|这份|课堂|上传的|刚才的)\s*)?(?:附件|课件|讲义|资料|文件|网页|文档|幻灯片|html)',
    caseSensitive: false,
  );
  static final _commonSingleHan = RegExp(
    r'^[的一是在有个我你他她它们了和也就都不没这那吗呢吧啊把着与或什么怎要可为]$',
  );
  static final _hasHan = RegExp(r'[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF]');
  static final _wordRuns = RegExp(
    r'[a-z0-9]+(?:[._+-][a-z0-9]+)*|[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF]+',
  );
  static final _aliases = <(RegExp, String)>[
    (
      RegExp(
        r'\b(?:dma|direct memory access)\b|直接(?:内存|存储器)访问',
        caseSensitive: false,
      ),
      'direct-memory-access',
    ),
    (
      RegExp(r'\b(?:asynchronous bus|async bus)\b|异步总线', caseSensitive: false),
      'asynchronous-bus',
    ),
    (
      RegExp(r'\b(?:synchronous bus|sync bus)\b|同步总线', caseSensitive: false),
      'synchronous-bus',
    ),
    (
      RegExp(
        r'\b(?:candidate key|candidate keys)\b|候选[键码建健]|侯选键',
        caseSensitive: false,
      ),
      'candidate-key',
    ),
    (
      RegExp(
        r'\b(?:functional dependency|functional dependencies)\b|函数依赖',
        caseSensitive: false,
      ),
      'functional-dependency',
    ),
  ];
  static const _ignore = {
    'the',
    'this',
    'that',
    'what',
    'does',
    'how',
    'why',
    'and',
    'are',
    'of',
    'an',
    'for',
    'to',
    'a',
    'in',
    'is',
    'can',
    'about',
    'please',
    'it',
    'did',
    'do',
    'me',
    'my',
    'you',
    'your',
    'we',
    'tell',
    'explain',
    'show',
    'give',
    'get',
    'class',
    'teacher',
    'say',
    'mention',
    'earlier',
    'more',
    'again',
    'could',
    'would',
    'should',
    'previous',
    'last',
    'part',
    'segment',
    '什么',
    '怎么',
    '如何',
    '这个',
    '这段',
    '哪些',
    '一下',
    '帮我',
    '请问',
    '请你',
    '其中',
    '这里',
    '有什么',
    '能不能',
    '就是',
    '以及',
    '是的',
    '作为',
    '比如',
    '今天',
    '明天',
    '现在',
    '我们',
    '你们',
    '他们',
    '那个',
    '这些',
    '那些',
    '可以',
    '需要',
    '知道',
    '然后',
    '刚才',
    '课上',
    '老师',
  };

  /// Builds only the current user turn. The output must not be appended to
  /// system instructions or persisted as the displayed question.
  static ClassroomContextResult build(
    ClassroomSnapshot snapshot,
    String question, {
    DateTime? near,
    DateTime? askedAt,
    ClassroomQueryPlan? plan,
    List<DraftClassroomQuote> quotes = const [],
  }) {
    final query = question.trim();
    final search =
        plan ??
        ClassroomQueryPlan.build(
          query,
          snapshot: snapshot,
          hasExplicitQuote: quotes.isNotEmpty,
        );
    final review = quotes.isEmpty
        ? ClassroomReviewPlan.parse(query)?.scan(snapshot, askedAt: askedAt)
        : null;
    final page = quotes.isEmpty && review == null ? search.documentPage : null;
    final omitFiles = quotes.isEmpty && _excludeFiles.hasMatch(query);
    final documents = [
      if (!omitFiles)
        for (final doc in snapshot.documents)
          if (page == null ||
              ((!search.slidesOnly ||
                      doc.name.toLowerCase().endsWith('.pptx')) &&
                  (!search.pdfOnly || doc.name.toLowerCase().endsWith('.pdf'))))
            doc,
    ];
    final candidates = <_Candidate>[
      for (final item in snapshot.segments)
        if (page == null && (review != null || search.inClockWindow(item)))
          _Candidate(
            citation: item.id,
            label:
                '课堂 · ${item.timePrecision == ClassroomTimePrecision.legacyInterpolated ? '约 ' : ''}${_clock(item.startedAt)}',
            text: item.text,
            segment: item,
          ),
      if (search.clockSeconds == null && review == null)
        for (final doc in documents)
          for (var i = 0; i < doc.chunks.length; i++)
            if (doc.chunks[i].trim().isNotEmpty &&
                (page == null || doc.location(i)?.page == page))
              _Candidate(
                citation: doc.citation(i),
                label:
                    '${doc.name}${doc.location(i)?.label != null ? ' · ${doc.location(i)!.label}' : ''}',
                text: doc.chunks[i],
              ),
    ];
    final byId = {for (final item in candidates) item.citation: item};
    final exact = <(DraftClassroomQuote, _Candidate)>[];
    var explicitRunes = 0;
    for (final quote in quotes) {
      final entry = byId[quote.snippetId];
      explicitRunes += quote.text.runes.length;
      if (entry == null ||
          !quote.matches(entry.text) ||
          exact.length >= DraftClassroomQuote.limit ||
          explicitRunes > maxExplicitRunes) {
        return const ClassroomContextResult(
          snippets: [],
          invalidSelection: true,
        );
      }
      exact.add((quote, entry));
    }
    final selectedCues = exact.map((item) => item.$2.segment).nonNulls.toList();
    final anchor = near ?? selectedCues.firstOrNull?.startedAt;
    final boundedQuery = review == null ? search.queries.first : '';
    final refersToClass = _classReference.hasMatch(_clip(query, 2400));
    final useTemporal =
        refersToClass || anchor != null || search.clockSeconds != null;
    final lexicalQuery =
        (search.intent == ClassroomQueryIntent.followUp &&
                    search.priorCitations.isEmpty
                ? ''
                : boundedQuery)
            .replaceAll(_classReference, ' ')
            .replaceAll(_questionFiller, ' ');
    final queryTerms = _splitTerms(lexicalQuery).take(192).toSet();
    final lexical = <int, (EvidenceBm25, int)>{};
    final names = <int, Set<String>>{};
    if (queryTerms.isNotEmpty) {
      for (final transcript in [true, false]) {
        final indexes = [
          for (final (i, item) in candidates.indexed)
            if ((item.segment != null) == transcript) i,
        ];
        final items = <List<String>>[];
        for (final i in indexes) {
          final item = candidates[i];
          final title = transcript ? const <String>[] : _cached(item.label);
          if (title.isNotEmpty) names[i] = title.toSet();
          items.add([..._cached(item.text), ...title, ...title]);
        }
        final score = EvidenceBm25(items, queryTerms);
        for (final (local, global) in indexes.indexed) {
          lexical[global] = (score, local);
        }
      }
    }
    final fullHanPairs = {
      for (final match in _wordRuns.allMatches(lexicalQuery))
        if (match[0]!.runes.length == 2 && _hasHan.hasMatch(match[0]!))
          match[0]!,
    };
    final canonicalQuery = _canon(lexicalQuery);
    final singleHan =
        canonicalQuery.runes.length == 1 &&
            _hasHan.hasMatch(canonicalQuery) &&
            !_commonSingleHan.hasMatch(canonicalQuery)
        ? canonicalQuery
        : null;
    final useSingleHan =
        singleHan != null &&
        candidates
                .where((item) => item.text.contains(singleHan))
                .take(3)
                .length <=
            2;
    final scored =
        candidates.indexed
            .map((pair) {
              final item = pair.$2;
              final indexed = lexical[pair.$1];
              final title = names[pair.$1];
              var points = 0.0;
              var pairs = 0;
              var strong = false;
              for (final term in queryTerms) {
                final bm = indexed?.$1.value(indexed.$2, term) ?? 0;
                if (bm <= 0) continue;
                // Structural/title weight is mostly reflected in term
                // frequency above; cap the small alias/contiguity prior.
                final weight =
                    .65 + bm + (title?.contains(term) == true ? .2 : 0);
                if (!_hasHan.hasMatch(term)) {
                  if (!_hasLatin.hasMatch(term)) continue;
                  strong = true;
                  points += 3.5 * weight;
                } else {
                  final length = term.runes.length;
                  strong |= length >= 3 || fullHanPairs.contains(term);
                  if (length == 2) pairs++;
                  points += (length == 4 ? 4 : 2) * weight;
                }
              }
              if (!strong && pairs < 2) {
                points = useSingleHan && item.text.contains(singleHan) ? 1 : 0;
              }
              return (index: pair.$1, candidate: item, score: points);
            })
            .where((item) => item.score > 0)
            .toList()
          ..sort((a, b) {
            final score = b.score.compareTo(a.score);
            if (score != 0) return score;
            final aTime = a.candidate.segment?.startedAt;
            final bTime = b.candidate.segment?.startedAt;
            if (aTime != null && bTime != null) {
              final chronology = anchor == null
                  ? bTime.compareTo(aTime)
                  : (aTime.difference(anchor).inMilliseconds.abs()).compareTo(
                      bTime.difference(anchor).inMilliseconds.abs(),
                    );
              if (chronology != 0) return chronology;
            }
            return a.index.compareTo(b.index);
          });

    final recent =
        candidates.where((item) {
          if (!useTemporal || item.segment == null) return false;
          final cue = item.segment!;
          if (selectedCues.isNotEmpty && near == null) {
            const neighbor = Duration(seconds: 45);
            return selectedCues.any(
              (selected) =>
                  !cue.endedAt.isBefore(
                    selected.startedAt.subtract(neighbor),
                  ) &&
                  !cue.startedAt.isAfter(selected.endedAt.add(neighbor)),
            );
          }
          return anchor == null ||
              cue.startedAt.difference(anchor).inSeconds.abs() <= 180;
        }).toList()..sort((a, b) {
          final aTime = a.segment!.startedAt, bTime = b.segment!.startedAt;
          if (anchor == null) return bTime.compareTo(aTime);
          final distance = aTime
              .difference(anchor)
              .inMilliseconds
              .abs()
              .compareTo(bTime.difference(anchor).inMilliseconds.abs());
          return distance == 0 ? bTime.compareTo(aTime) : distance;
        });
    final chosen = <ClassroomEvidenceSnippet>[];
    final seenText = <(bool, String)>[], seenIds = <String>{};
    var remaining = review == null ? maxExcerptRunes : 4600;
    final maxCount = review == null ? maxSnippets : 12;

    bool addCandidate(_Candidate entry) {
      final citation = entry.citation, label = entry.label, text = entry.text;
      if (chosen.length >= maxCount ||
          remaining < 12 ||
          seenIds.contains(citation))
        return false;
      final excerpt = _clip(
        text.trim(),
        remaining < maxSnippetRunes ? remaining : maxSnippetRunes,
      );
      final duplicate = _canon(excerpt);
      if (duplicate.isEmpty ||
          (review == null &&
              seenText.any(
                (prior) =>
                    prior.$1 == citation.startsWith('C') &&
                    (prior.$2 == duplicate ||
                        (prior.$2.length >= 24 &&
                            duplicate.length >= 24 &&
                            (prior.$2.contains(duplicate) ||
                                duplicate.contains(prior.$2)))),
              ))) {
        return false;
      }
      seenIds.add(citation);
      seenText.add((citation.startsWith('C'), duplicate));
      remaining -= excerpt.runes.length;
      final start = text.length - text.trimLeft().length;
      chosen.add(
        ClassroomEvidenceSnippet(
          range: DraftClassroomQuote.capture(
            snippetId: citation,
            source: text,
            codeUnitStart: start,
            codeUnitEnd: start + excerpt.length,
            at: entry.segment?.startedAt,
          ),
          label: _clip(label, 96),
        ),
      );
      return true;
    }

    if (page != null) {
      // Requested page is a hard bound, even if the material has no text or
      // its page order is uncertain. Do not fall back to similar transcript.
      final prioritized = {
        for (final match in scored) match.candidate,
        ...candidates,
      };
      for (final entry in prioritized) {
        if (chosen.length >= maxCount || remaining < 12) break;
        addCandidate(entry);
      }
      return ClassroomContextResult(
        snippets: List.unmodifiable(chosen),
        task: ClassroomTutorPrompt.taskFor(query, search.intent),
        requiresClassroom: true,
      );
    }

    if (review != null) {
      for (final cue in review.ranked) {
        if (chosen.length >= maxCount || remaining < 12) break;
        if (byId[cue.id] case final entry?) addCandidate(entry);
      }
      chosen.sort((a, b) => a.range.at!.compareTo(b.range.at!));
      return ClassroomContextResult(
        snippets: List.unmodifiable(chosen),
        task: ClassroomTutorTask.review,
        review: review.coverage(seenIds),
        requiresClassroom: true,
      );
    }

    for (final (quote, entry) in exact) {
      final offset = entry.text.indexOf(quote.text);
      final range = quote.sourceHash != null
          ? quote
          : DraftClassroomQuote.capture(
              snippetId: entry.citation,
              source: entry.text,
              codeUnitStart: offset,
              codeUnitEnd: offset + quote.text.length,
              at: entry.segment?.startedAt,
            );
      chosen.add(
        ClassroomEvidenceSnippet(
          range: range,
          label: _clip(entry.label, 96),
          selected: true,
        ),
      );
      seenIds.add(entry.citation);
      seenText.add((entry.segment != null, _canon(quote.text)));
    }
    if (search.priorCitations.isNotEmpty) {
      for (final id in search.priorCitations.take(3)) {
        final item = candidates
            .where((item) => item.citation == id)
            .firstOrNull;
        if (item != null) addCandidate(item);
      }
    }
    if (search.intent == ClassroomQueryIntent.comparison) {
      // Reserve one slot per named object before the overall ranking. Only
      // strong evidence qualifies; do not invent a missing comparison side.
      for (final query in search.queries.skip(1)) {
        final canonical = _canon(query);
        if (canonical.isEmpty) continue;
        final aliases = _aliasTerms(query);
        for (final item in scored) {
          final text = item.candidate.text;
          if (_canon(text).contains(canonical) ||
              (aliases.isNotEmpty && _cached(text).any(aliases.contains))) {
            addCandidate(item.candidate);
            break;
          }
        }
      }
    }
    // An explicit time or transcript selection gets at most one adjacent
    // cue. A vague class-referential question can fall back to the latest cue,
    // but ordinary questions never add unrelated transcript by recency.
    if (anchor != null ||
        search.clockSeconds != null ||
        (useTemporal && scored.isEmpty)) {
      for (final cue in recent) {
        if (addCandidate(cue)) break;
      }
    }
    // A file question need not repeat words from the file. Sample a bounded
    // opening, middle and end only when lexical search missed the document.
    final asksAboutFile = RegExp(
      r'附件|课件|讲义|资料|文件|网页|文档|幻灯片|这(?:个|份|篇|里面).{0,6}(?:讲|写|说|内容|重点)|^(?:请|帮我)?(?:总结|概括|梳理)(?:一下)?[。！？?]*$|\b(?:html|pptx?|pdf|attachment|document|slides?)\b',
      caseSensitive: false,
    ).hasMatch(query);
    // Only resolve a bare "what is this?" when the current authorized
    // classroom contains exactly one readable document.
    final pointingAtMaterial = _pointingAtMaterial.hasMatch(query);
    final readableDocuments = pointingAtMaterial
        ? documents
              .where((doc) => doc.chunks.any((part) => part.trim().isNotEmpty))
              .toList()
        : const <ClassroomDocument>[];
    final hasSingleReferent =
        pointingAtMaterial && readableDocuments.length == 1;
    if ((asksAboutFile || hasSingleReferent) &&
        exact.isEmpty &&
        search.clockSeconds == null &&
        search.intent == ClassroomQueryIntent.concept &&
        documents.isNotEmpty &&
        !RegExp(r'不要用|不用|忽略|不参考|不看').hasMatch(query) &&
        !scored.any((m) => m.candidate.segment == null)) {
      final named = documents.where(
        (d) => query.toLowerCase().contains(d.name.toLowerCase()),
      );
      final targets = hasSingleReferent
          ? readableDocuments
          : named.isNotEmpty
          ? named
          : documents.reversed;
      final selected = targets.take(3).toList();
      for (final doc in selected) {
        final n = doc.chunks.length;
        for (final i in (selected.length == 1 ? {0, n ~/ 2, n - 1} : {0})) {
          if (byId[doc.citation(i)] case final part?) addCandidate(part);
        }
      }
    }
    for (final match in scored) {
      if (chosen.length >= maxCount || remaining < 12) break;
      addCandidate(match.candidate);
    }

    return ClassroomContextResult(
      snippets: List.unmodifiable(chosen),
      task: ClassroomTutorPrompt.taskFor(query, search.intent),
      requiresClassroom:
          chosen.isNotEmpty ||
          useTemporal ||
          search.intent == ClassroomQueryIntent.followUp,
    );
  }

  static String _canon(String raw) => raw
      .toLowerCase()
      .replaceAll(_canonicalSpacing, ' ')
      .replaceAll(_white, ' ')
      .trim();

  static List<String> _cached(String value) {
    final existing = _terms.remove(value);
    if (existing != null) {
      _terms[value] = existing;
      return existing;
    }
    final compiled = _splitTerms(value).toList(growable: false);
    if (_terms.length >= _maxCachedTerms) _terms.remove(_terms.keys.first);
    return _terms[value] = compiled;
  }

  static Iterable<String> _splitTerms(String raw) sync* {
    yield* _aliasTerms(raw);
    for (final match in _wordRuns.allMatches(raw.toLowerCase())) {
      final word = match.group(0)!;
      if (_ignore.contains(word)) continue;
      if (!_hasHan.hasMatch(word)) {
        if (word.length >= 2) yield word;
        continue;
      }
      final runes = word.runes.toList();
      for (var i = 0; i < runes.length - 1; i++) {
        for (
          var length = 2;
          length <= 4 && i + length <= runes.length;
          length++
        ) {
          final term = String.fromCharCodes(runes.getRange(i, i + length));
          if (!_ignore.contains(term)) yield term;
        }
      }
    }
  }

  static Set<String> _aliasTerms(String text) => {
    for (final entry in _aliases)
      if (entry.$1.hasMatch(text)) entry.$2,
  };

  static String _clip(String value, int chars) =>
      String.fromCharCodes(value.runes.take(chars));

  static String _clock(DateTime value) {
    final t = value.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }
}

class _Candidate {
  const _Candidate({
    required this.citation,
    required this.label,
    required this.text,
    this.segment,
  });
  final String citation, label, text;
  final ClassroomSegment? segment;
}
