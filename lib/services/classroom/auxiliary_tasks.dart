import 'dart:async';
import 'dart:convert';

import '../../api/prepared_wire_request.dart';
import 'auxiliary_prompts.dart';

enum ClassroomAuxTask {
  materialCard(1, 1500),
  topicPatch(2, 1200),
  planner(3, 800),
  reranker(4, 650),
  correction(5, 1000),
  rangeEvidence(6, 1600),
  review(7, 2500),
  memory(8, 1500);

  const ClassroomAuxTask(this.id, this.maxOutputTokens);
  final int id, maxOutputTokens;
}

class AuxiliarySource {
  AuxiliarySource({
    required this.ref,
    required this.version,
    required this.text,
  }) : digest = PreparedWireRequest.sha256(text);

  final String ref, version, text, digest;
  (String, String, String) get key => (ref, version, digest);
}

/// Grants are separate by room, scope revision and purpose. A valid ASR
/// credential or network tool setting cannot manufacture one.
class ClassroomAuxGrant {
  ClassroomAuxGrant({
    required this.ownerId,
    required this.roomId,
    required this.revision,
    required Iterable<ClassroomAuxTask> tasks,
    required Iterable<AuxiliarySource> permitted,
  }) : tasks = Set.unmodifiable(tasks),
       permitted = Set.unmodifiable(permitted.map((source) => source.key));

  final String ownerId, roomId, revision;
  final Set<ClassroomAuxTask> tasks;
  final Set<(String, String, String)> permitted;
}

class ClassroomAuxInput {
  ClassroomAuxInput({
    required this.ownerId,
    required this.roomId,
    required this.task,
    required Iterable<AuxiliarySource> sources,
    this.question = '',
    Iterable<String> requiredRefs = const [],
    Iterable<String> topicIds = const [],
    Iterable<String> documentIds = const [],
    Iterable<String> turnIds = const [],
    Iterable<String> gapIds = const [],
    this.bucketId,
    this.sourceId,
    this.sourceVersion,
    this.baseRevision,
    this.userRequested = false,
  }) : sources = List.unmodifiable(sources),
       requiredRefs = Set.unmodifiable(requiredRefs),
       topicIds = Set.unmodifiable(topicIds),
       documentIds = Set.unmodifiable(documentIds),
       turnIds = Set.unmodifiable(turnIds),
       gapIds = Set.unmodifiable(gapIds);

  final String ownerId, roomId, question;
  final ClassroomAuxTask task;
  final List<AuxiliarySource> sources;
  final Set<String> requiredRefs, topicIds, documentIds, turnIds, gapIds;
  final String? bucketId, sourceId;
  final int? sourceVersion, baseRevision;
  final bool userRequested;
}

typedef AuxiliaryPrompt = ({
  String system,
  String userData,
  int maxOutputTokens,
});
typedef AuxiliaryTransport =
    Future<String> Function(AuxiliaryPrompt prompt, Future<void> cancelled);

sealed class AuxiliaryResult {
  const AuxiliaryResult();
}

class AuxiliaryFallback extends AuxiliaryResult {
  const AuxiliaryFallback(this.reason);
  final String reason;
}

class AuxiliaryValidated extends AuxiliaryResult {
  const AuxiliaryValidated(this.payload);
  final Object payload;
}

/// No persistence or escalation side effects; this returns proposals only.
/// A caller can use the deterministic local path on any fallback.
class ClassroomAuxRunner {
  const ClassroomAuxRunner();

  Future<AuxiliaryResult> run({
    required ClassroomAuxInput input,
    required ClassroomAuxGrant? Function() currentGrant,
    required AuxiliaryTransport transport,
    Duration? timeout,
  }) async {
    final initial = currentGrant();
    bool permits(ClassroomAuxGrant? grant) =>
        grant != null &&
        grant.ownerId == input.ownerId &&
        grant.roomId == input.roomId &&
        grant.revision.isNotEmpty &&
        grant.revision == initial?.revision &&
        grant.tasks.contains(input.task) &&
        input.sources.every((item) => grant.permitted.contains(item.key));
    if (!permits(initial)) return const AuxiliaryFallback('consent');
    if ({
          ClassroomAuxTask.review,
          ClassroomAuxTask.correction,
        }.contains(input.task) &&
        !input.userRequested)
      return const AuxiliaryFallback('not_requested');
    final candidates = {for (final source in input.sources) source.ref: source};
    if (input.sources.length >
            (input.task == ClassroomAuxTask.reranker ? 16 : 30) ||
        candidates.length != input.sources.length ||
        !candidates.keys.toSet().containsAll(input.requiredRefs) ||
        input.question.runes.length > 1200 ||
        input.sources.any(
          (source) =>
              source.ref.isEmpty ||
              source.ref.length > 80 ||
              source.version.isEmpty ||
              source.version.length > 80 ||
              source.text.runes.length > 1800,
        ) ||
        input.sources.fold<int>(
              0,
              (count, item) => count + item.text.runes.length,
            ) >
            7500 ||
        [
          input.topicIds,
          input.documentIds,
          input.turnIds,
          input.gapIds,
        ].any((ids) => ids.length > 80 || ids.any((id) => id.length > 80))) {
      return const AuxiliaryFallback('invalid_input');
    }
    final planner = input.task == ClassroomAuxTask.planner;
    final data =
        jsonEncode({
              'question': input.question,
              if (input.bucketId != null) 'bucketId': input.bucketId,
              if (input.sourceId != null) 'sourceId': input.sourceId,
              if (input.sourceVersion != null)
                'sourceVersion': input.sourceVersion,
              if (input.baseRevision != null)
                'baseRevision': input.baseRevision,
              'allowedRefs': candidates.keys.toList(),
              'requiredRefs': input.requiredRefs.toList(),
              'topicIds': input.topicIds.toList(),
              'documentIds': input.documentIds.toList(),
              'turnIds': input.turnIds.toList(),
              'gapIds': input.gapIds.toList(),
              'sources': [
                for (final item in input.sources)
                  {
                    'id': item.ref,
                    'version': item.version,
                    if (!planner) 'text': item.text,
                  },
              ],
            })
            .replaceAll('<', r'\u003c')
            .replaceAll('>', r'\u003e')
            .replaceAll('&', r'\u0026');
    final cancellation = Completer<void>();
    try {
      if (!permits(currentGrant())) return const AuxiliaryFallback('consent');
      final payload =
          await transport((
            system: classroomAuxiliaryPrompts[input.task.id]!,
            userData: data,
            maxOutputTokens: input.task.maxOutputTokens,
          ), cancellation.future).timeout(
            timeout ??
                (planner || input.task == ClassroomAuxTask.reranker
                    ? const Duration(milliseconds: 1500)
                    : const Duration(seconds: 12)),
          );
      if (!permits(currentGrant())) return const AuxiliaryFallback('revoked');
      return _AuxValidator(input, candidates).parse(payload);
    } on TimeoutException {
      return const AuxiliaryFallback('timeout');
    } catch (_) {
      return const AuxiliaryFallback('invalid_output');
    } finally {
      if (!cancellation.isCompleted) cancellation.complete();
    }
  }
}

class _AuxValidator {
  const _AuxValidator(this.input, this.sources);
  final ClassroomAuxInput input;
  final Map<String, AuxiliarySource> sources;
  static final _citation = RegExp(
    r'\[((?:[CDKABG][0-9]+)(?:\.[A-Za-z0-9]+)*)\]',
  );
  static const _intents = {
    'explicit_quote',
    'live_reference',
    'follow_up',
    'concept',
    'time_reference',
    'material',
    'locate',
    'compare',
    'exercise',
    'verify',
    'review',
    'assessment',
    'normal',
    'uncertain',
  };
  static const _knowledge = {
    'definition',
    'formula',
    'procedure',
    'example',
    'emphasis',
    'assignment',
    'question',
    'comparison',
    'exercise',
    'derivation',
  };

  Never _invalid() => throw const FormatException('Invalid auxiliary schema');
  Map _object(Object? value, Set<String> allowed) {
    if (value is! Map || value.keys.any((key) => !allowed.contains(key)))
      _invalid();
    return value;
  }

  List _list(Object? value, int max) {
    if (value is! List || value.length > max) _invalid();
    return value;
  }

  String _string(Object? value, int max) {
    if (value is! String || value.isEmpty || value.runes.length > max)
      _invalid();
    return value;
  }

  String _oneOf(Object? value, Set<String> possibilities) {
    final key = _string(value, 80);
    if (!possibilities.contains(key)) _invalid();
    return key;
  }

  void _texts(Object? value, int maxCount, int maxLength) {
    for (final entry in _list(value, maxCount)) {
      _string(entry, maxLength);
    }
  }

  Set<String> _refs(
    Object? value,
    Iterable<String> allowed, {
    bool required = false,
    int max = 80,
  }) {
    final items = _list(
      value,
      max,
    ).map((item) => _oneOf(item, allowed.toSet())).toSet();
    if (required && items.isEmpty) _invalid();
    return items;
  }

  void _entries(Object? value, int max, void Function(Object?) check) {
    for (final entry in _list(value, max)) {
      check(entry);
    }
  }

  void _notes(Object? value, {bool singular = false}) {
    _entries(value, 60, (entry) {
      if (singular) {
        final note = _object(entry, {'ref', 'reason'});
        _oneOf(note['ref'], sources.keys.toSet());
        _string(note['reason'], 400);
      } else {
        final note = _object(entry, {'text', 'refs'});
        _string(note['text'], 400);
        _refs(note['refs'], sources.keys);
      }
    });
  }

  AuxiliaryResult parse(String raw) {
    if (raw.length > 24000) _invalid();
    if (input.task == ClassroomAuxTask.review) {
      final text = _string(raw.trim(), 10000);
      // A summary cannot promote a topic tag into proof or cite unseen raw.
      for (final match in _citation.allMatches(text)) {
        if (!sources.containsKey(match[1])) _invalid();
      }
      return AuxiliaryValidated(text);
    }
    final data = jsonDecode(raw);
    final refs = sources.keys.toSet();
    switch (input.task) {
      case ClassroomAuxTask.materialCard:
        final root = _object(data, {
          'sourceId',
          'sourceVersion',
          'coverageRefs',
          'summary',
          'sections',
          'terms',
          'exercises',
          'uncertainties',
        });
        if (input.sourceId == null ||
            input.sourceVersion == null ||
            root['sourceId'] != input.sourceId ||
            root['sourceVersion'] != input.sourceVersion)
          _invalid();
        final coverage = _refs(root['coverageRefs'], refs);
        _string(root['summary'], 650);
        _entries(root['sections'], 60, (entry) {
          final row = _object(entry, {'title', 'refs'});
          _string(row['title'], 140);
          _refs(row['refs'], coverage, required: true);
        });
        _entries(root['terms'], 80, (entry) {
          final row = _object(entry, {
            'canonical',
            'definition',
            'aliases',
            'refs',
          });
          _string(row['canonical'], 100);
          if (row['definition'] != null) _string(row['definition'], 380);
          _texts(row['aliases'], 12, 80);
          _refs(row['refs'], coverage, required: true);
        });
        _entries(root['exercises'], 45, (entry) {
          final row = _object(entry, {'label', 'refs'});
          _string(row['label'], 150);
          _refs(row['refs'], coverage, required: true);
        });
        _notes(root['uncertainties'], singular: true);
      case ClassroomAuxTask.topicPatch:
        final root = _object(data, {
          'baseRevision',
          'coveredInputRefs',
          'topicUpserts',
          'knowledgeUpserts',
          'activeTopicCandidate',
          'termSuggestions',
          'uncertainties',
        });
        if (input.baseRevision == null ||
            root['baseRevision'] != input.baseRevision)
          _invalid();
        _refs(root['coveredInputRefs'], refs);
        final topics = {...input.topicIds};
        _entries(root['topicUpserts'], 45, (entry) {
          final row = _object(entry, {'topicId', 'title', 'state', 'refs'});
          final id = _string(row['topicId'], 45);
          if (!topics.contains(id) &&
              !RegExp(r'^new:[1-9][0-9]?$').hasMatch(id))
            _invalid();
          topics.add(id);
          _string(row['title'], 130);
          _oneOf(row['state'], {
            'active',
            'covered',
            'material_only',
            'uncertain',
          });
          _refs(row['refs'], refs, required: true);
        });
        _entries(root['knowledgeUpserts'], 60, (entry) {
          final row = _object(entry, {
            'topicId',
            'kind',
            'text',
            'status',
            'refs',
          });
          _oneOf(row['topicId'], topics);
          _oneOf(row['kind'], _knowledge);
          _string(row['text'], 430);
          _oneOf(row['status'], {
            'observed',
            'inferred',
            'uncertain',
            'material_only',
          });
          _refs(row['refs'], refs, required: true);
        });
        if (root['activeTopicCandidate'] != null)
          _oneOf(root['activeTopicCandidate'], topics);
        _entries(root['termSuggestions'], 36, (entry) {
          final row = _object(entry, {
            'raw',
            'canonical',
            'supportRefs',
            'reason',
          });
          _string(row['raw'], 100);
          _string(row['canonical'], 100);
          _string(row['reason'], 200);
          _refs(row['supportRefs'], refs, required: true);
        });
        _notes(root['uncertainties']);
      case ClassroomAuxTask.planner:
        final root = _object(data, {
          'schemaVersion',
          'intent',
          'flags',
          'resolvedQuery',
          'entities',
          'queries',
          'anchors',
          'sourceHints',
          'topicIds',
          'documentIds',
          'requiredRefs',
          'coverage',
          'uncertainty',
        });
        if (root['schemaVersion'] != 1) _invalid();
        final intent = _oneOf(root['intent'], _intents);
        if (intent == 'normal' &&
            (input.requiredRefs.isNotEmpty ||
                (root['requiredRefs'] as List?)?.isNotEmpty == true))
          _invalid();
        _refs(root['flags'], _intents, max: 12);
        _string(root['resolvedQuery'], 450);
        _texts(root['entities'], 14, 80);
        _texts(root['queries'], 4, 260);
        // Conservative first preview only accepts known recent ranges.
        _entries(root['anchors'], 4, (entry) {
          final row = _object(entry, {'kind', 'lookbackSec'});
          final seconds = row['lookbackSec'];
          if (row['kind'] != 'recent' ||
              seconds is! int ||
              seconds < 0 ||
              seconds > 300)
            _invalid();
        });
        _refs(root['sourceHints'], {'transcript', 'document', 'dialogue'});
        _refs(root['topicIds'], input.topicIds);
        _refs(root['documentIds'], input.documentIds);
        if (!_refs(root['requiredRefs'], refs).containsAll(input.requiredRefs))
          _invalid();
        _oneOf(root['coverage'], {'focused', 'range', 'review'});
        if (root['uncertainty'] != null) _string(root['uncertainty'], 250);
      case ClassroomAuxTask.reranker:
        final root = _object(data, {
          'ranked',
          'neededRelations',
          'insufficient',
        });
        if (root['insufficient'] is! bool) _invalid();
        final covered = <String>{};
        _entries(root['ranked'], 16, (entry) {
          final row = _object(entry, {'id', 'relevance', 'reason'});
          if (!covered.add(_oneOf(row['id'], refs))) _invalid();
          _oneOf(row['relevance'], {'high', 'medium', 'low'});
          _string(row['reason'], 80);
        });
        if (!covered.containsAll(input.requiredRefs)) _invalid();
        _entries(root['neededRelations'], 16, (entry) {
          final row = _object(entry, {'id', 'kind'});
          _oneOf(row['id'], refs);
          _oneOf(row['kind'], {'parent_or_neighbor'});
        });
      case ClassroomAuxTask.correction:
        final root = _object(data, {'suggestions', 'uncertainties'});
        _entries(root['suggestions'], 30, (entry) {
          final row = _object(entry, {
            'rawId',
            'before',
            'after',
            'occurrence',
            'certainty',
            'supportRefs',
            'reason',
          });
          final id = _oneOf(row['rawId'], refs),
              before = _string(row['before'], 200);
          final after = _string(row['after'], 200),
              occurrence = row['occurrence'];
          if (before == after ||
              occurrence is! int ||
              occurrence < 0 ||
              occurrence > 20)
            _invalid();
          final matches = RegExp(
            RegExp.escape(before),
          ).allMatches(sources[id]!.text);
          if (matches.skip(occurrence).firstOrNull == null) _invalid();
          // Never accept a suggested rewrite of numeric/formula/negation data.
          if (RegExp(r'[0-9=≤≥<>±%°]|不|未|无').hasMatch('$before$after'))
            _invalid();
          _oneOf(row['certainty'], {'high', 'medium', 'low'});
          _string(row['reason'], 180);
          _refs(row['supportRefs'], refs, required: true);
        });
        _notes(root['uncertainties'], singular: true);
      case ClassroomAuxTask.rangeEvidence:
        final root = _object(data, {
          'bucketId',
          'processedRefs',
          'items',
          'gaps',
          'uncertainties',
          'followupRefs',
        });
        if (input.bucketId == null || root['bucketId'] != input.bucketId)
          _invalid();
        final processed = _refs(root['processedRefs'], refs);
        _entries(root['items'], 70, (entry) {
          final row = _object(entry, {'kind', 'text', 'status', 'refs'});
          _oneOf(row['kind'], _knowledge);
          _string(row['text'], 550);
          _oneOf(row['status'], {
            'observed',
            'inferred',
            'uncertain',
            'material_only',
          });
          _refs(row['refs'], processed, required: true);
        });
        _refs(root['gaps'], input.gapIds);
        _refs(root['followupRefs'], refs);
        _notes(root['uncertainties']);
      case ClassroomAuxTask.memory:
        final root = _object(data, {
          'topics',
          'claims',
          'openQuestions',
          'preferences',
          'focus',
        });
        _entries(root['topics'], 36, (entry) {
          final row = _object(entry, {'entity', 'turnIds', 'refs'});
          _string(row['entity'], 180);
          _refs(row['turnIds'], input.turnIds, required: true);
          _refs(row['refs'], refs);
        });
        _entries(root['claims'], 48, (entry) {
          final row = _object(entry, {'text', 'turnId', 'kind', 'refs'});
          _string(row['text'], 500);
          _oneOf(row['turnId'], input.turnIds);
          _oneOf(row['kind'], {'assistant_claim'});
          _refs(row['refs'], refs);
        });
        _texts(root['openQuestions'], 30, 280);
        _texts(root['preferences'], 14, 150);
        if (root['focus'] case final Map value) {
          final row = _object(value, {'entity', 'turnId', 'refs'});
          _string(row['entity'], 180);
          _oneOf(row['turnId'], input.turnIds);
          _refs(row['refs'], refs);
        } else if (root['focus'] != null) {
          _invalid();
        }
      case ClassroomAuxTask.review:
        _invalid();
    }
    return AuxiliaryValidated(data as Object);
  }
}
