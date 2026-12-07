import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/document_location.dart';
import '../models/project_citation.dart';
import '../models/workspace.dart';
import '../storage/classroom_store.dart';
import '../storage/workspace_store.dart';

typedef _Passage = ({
  String id,
  String name,
  int ordinal,
  String text,
  DocumentLocation? location,
});

class ProjectExcerpt {
  const ProjectExcerpt(this.citation, this.text);
  final ProjectCitation citation;
  final String text;
}

/// A short-lived derived index; the encrypted workspace remains authoritative.
/// Revoking a file evicts its parse and prevents any later request using it.
class ProjectRetrieval {
  ProjectRetrieval(this.workspace, this.parser);
  final WorkspaceStore workspace;
  final ClassroomStore parser;
  final _cache = LinkedHashMap<String, List<_Passage>>();
  static const _maxIndexedFiles = 32;
  static const _maxOpenedPerQuery = 16;
  static const _maxCandidates = 2000;
  int _accessEpoch = 0;

  void forgetUnavailable(Set<String> allowed) {
    _accessEpoch++;
    _cache.removeWhere((id, _) => !allowed.contains(id));
  }

  Future<List<ProjectExcerpt>> retrieve({
    required String projectId,
    required Iterable<WorkspaceFile> candidates,
    required String query,
    required bool Function() authorized,
    Set<String> exclude = const {},
    List<ProjectCitation>? exact,
  }) async {
    if (!authorized() || query.trim().isEmpty) return const [];
    final epoch = _accessEpoch;
    final available = [
      for (final file in candidates)
        if (file.projectId == projectId &&
            !exclude.contains(file.id) &&
            ClassroomStore.supportsDocumentExtraction(
              file.extension,
              file.size,
            ))
          file,
    ];
    if (available.isEmpty) return const [];
    final exactIds = exact?.map((entry) => entry.fileId).toSet();
    final queryTerms = _terms(query);
    final deck = exactIds == null
        ? available
        : available.where((file) => exactIds.contains(file.id)).toList();
    deck.sort((a, b) {
      final scoreA = _terms(a.name).where(queryTerms.contains).length;
      final scoreB = _terms(b.name).where(queryTerms.contains).length;
      return scoreA == scoreB
          ? b.addedAt.compareTo(a.addedAt)
          : scoreB.compareTo(scoreA);
    });
    final indexed = <_Passage>[];
    bool valid() => authorized() && epoch == _accessEpoch;
    for (final file in deck.take(_maxOpenedPerQuery)) {
      if (!valid()) return const [];
      final cached = _cache.remove(file.id);
      if (cached != null) {
        _cache[file.id] = cached;
        indexed.addAll(cached);
        continue;
      }
      StagedWorkspaceFiles? staged;
      try {
        staged = await workspace.stageFiles([file.id], projectId: projectId);
        if (!valid() || staged.files.length != 1) continue;
        final parsed = await parser.parseDocument(staged.files.single);
        if (!valid()) continue;
        final chunks = List<_Passage>.unmodifiable([
          for (final (i, chunk) in parsed.chunks.indexed)
            (
              id: file.id,
              name: file.name,
              ordinal: i + 1,
              text: chunk,
              location: parsed.locations[i],
            ),
        ]);
        _cache[file.id] = chunks;
        while (_cache.length > _maxIndexedFiles)
          _cache.remove(_cache.keys.first);
        indexed.addAll(chunks);
      } catch (_) {
        // Corrupt, unreadable and non-text files are not evidence.
      } finally {
        await staged?.dispose();
      }
    }
    if (!valid()) return const [];
    if (exact != null) {
      return [
        for (final ref in exact)
          if (indexed
                  .where(
                    (block) =>
                        block.id == ref.fileId &&
                        block.ordinal == ref.passage &&
                        ref.rawHash != null &&
                        ref.rawHash == ProjectCitation.hashOf(block.text),
                  )
                  .firstOrNull
              case final block?)
            ProjectExcerpt(ref, block.text),
      ];
    }
    final chosen = await compute(_rank, (
      query,
      indexed.take(_maxCandidates).toList(),
    ));
    if (!valid()) return const [];
    return [
      for (final (i, passage) in chosen.indexed)
        ProjectExcerpt(
          ProjectCitation(
            label: 'P${i + 1}',
            fileId: passage.id,
            name: passage.name,
            passage: passage.ordinal,
            location: passage.location,
            rawHash: ProjectCitation.hashOf(passage.text),
          ),
          passage.text,
        ),
    ];
  }
}

final _tokens = RegExp(r'[a-zA-Z0-9_]{2,}|[\u3400-\u9fff]+');
const _stop = {
  '什么',
  '多少',
  '哪些',
  '这个',
  '怎么',
  '是否',
  '一下',
  '可以',
  '的风',
  'the',
  'and',
  'for',
  'does',
  'what',
  'please',
  'how',
};

Iterable<String> _terms(String source) sync* {
  for (final match in _tokens.allMatches(source.toLowerCase())) {
    final word = match.group(0)!;
    if (word.codeUnitAt(0) < 0x3400 || word.length == 1) {
      if (!_stop.contains(word)) yield word;
      continue;
    }
    for (var i = 0; i + 1 < word.length; i++) {
      final token = word.substring(i, i + 2);
      if (!_stop.contains(token)) yield token;
    }
  }
}

List<_Passage> _rank((String, List<_Passage>) input) {
  final (query, corpus) = input;
  final wanted = _terms(query).take(256).toSet();
  if (wanted.isEmpty || corpus.isEmpty) return const [];
  final texts = [
    for (final passage in corpus)
      [
        ..._terms(passage.text),
        ..._terms(passage.name),
        ..._terms(passage.name),
      ],
  ];
  final averageLength =
      texts.fold<int>(0, (n, terms) => n + terms.length) / corpus.length;
  if (averageLength == 0) return const [];
  final frequencies = <String, int>{};
  final perPassage = <Map<String, int>>[];
  for (final tokens in texts) {
    final counts = <String, int>{};
    for (final token in tokens) {
      if (wanted.contains(token))
        counts.update(token, (n) => n + 1, ifAbsent: () => 1);
    }
    for (final key in counts.keys) {
      frequencies.update(key, (n) => n + 1, ifAbsent: () => 1);
    }
    perPassage.add(counts);
  }
  final scores = <({int index, double score})>[];
  for (final (i, counts) in perPassage.indexed) {
    if (counts.isEmpty) continue;
    final score = counts.entries.fold<double>(0, (sum, entry) {
      final documents = frequencies[entry.key]!;
      final idf = math.log(
        1 + (corpus.length - documents + .5) / (documents + .5),
      );
      final tf = entry.value;
      final factor = 1.2 * (.25 + .75 * texts[i].length / averageLength);
      return sum + idf * tf * 2.2 / (tf + factor);
    });
    if (score > 0) scores.add((index: i, score: score));
  }
  scores.sort(
    (a, b) => a.score == b.score
        ? a.index.compareTo(b.index)
        : b.score.compareTo(a.score),
  );
  if (scores.isEmpty) return const [];
  final selected = <_Passage>[];
  final perFile = <String, int>{};
  final seenText = <String>{};
  for (final item in scores) {
    if (selected.length == 5 || item.score < scores.first.score * .28) break;
    final passage = corpus[item.index];
    if ((perFile[passage.id] ?? 0) >= 3 || !seenText.add(passage.text))
      continue;
    perFile.update(passage.id, (n) => n + 1, ifAbsent: () => 1);
    selected.add(passage);
  }
  return selected;
}
