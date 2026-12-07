import 'dart:math' as math;

/// BM25 lexical scoring shared by classroom and project evidence retrieval.
/// Each caller supplies only the terms from its own authorized corpus. Source
/// or disclosure decisions are never inferred from a score.
class EvidenceBm25 {
  EvidenceBm25(
    List<Iterable<String>> documents,
    Set<String> wanted, {
    List<double>? fieldWeights,
  }) {
    final lengths = <int>[];
    for (final document in documents) {
      final hits = <String, int>{};
      var length = 0;
      for (final token in document) {
        length++;
        if (!wanted.contains(token)) continue;
        hits.update(token, (count) => count + 1, ifAbsent: () => 1);
      }
      lengths.add(length);
      for (final token in hits.keys) {
        _occurrence.update(token, (count) => count + 1, ifAbsent: () => 1);
      }
      _passages.add(hits);
    }
    _length = documents.length;
    final average = lengths.isEmpty
        ? 1.0
        : math.max(
            1.0,
            lengths.fold<int>(0, (sum, n) => sum + n) / lengths.length,
          );
    for (final (index, length) in lengths.indexed) {
      _scales.add((
        1.2 * (.25 + .75 * length / average),
        fieldWeights?[index] ?? 1,
      ));
    }
  }

  final _passages = <Map<String, int>>[];
  final _occurrence = <String, int>{};
  final _scales = <(double, double)>[];
  final _idf = <String, double>{};
  late final int _length;

  double value(int index, String term) {
    final tf = _passages[index][term];
    if (tf == null) return 0;
    final idf = _idf.putIfAbsent(term, () {
      final covered = _occurrence[term]!;
      return math.log(1 + (_length - covered + .5) / (covered + .5));
    });
    final (scale, weight) = _scales[index];
    return weight * idf * tf * 2.2 / (tf + scale);
  }

  double score(int index) {
    var total = 0.0;
    for (final term in _passages[index].keys) {
      total += value(index, term);
    }
    return total;
  }
}
