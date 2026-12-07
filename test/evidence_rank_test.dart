import 'package:deepseek_glass/services/evidence_rank.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('course term scarcity and passage length affect relevance', () {
    final index = EvidenceBm25(
      [
        ['common', 'rare'],
        ['common'],
        ['common', 'list', 'with', 'padding', 'noise', 'filler'],
      ],
      {'common', 'rare'},
    );
    expect(index.value(0, 'rare'), greaterThan(index.value(0, 'common')));
    expect(index.value(1, 'common'), greaterThan(index.value(2, 'common')));
    expect(index.value(2, 'rare'), 0);
    expect(index.score(0), greaterThan(index.score(1)));
  });
}
