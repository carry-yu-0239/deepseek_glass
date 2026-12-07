import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('multiple exact Unicode selections and old drafts survive decoding', () {
    const raw = '🦩重复 · 重复';
    final first = DraftClassroomQuote.capture(
      snippetId: 'C1',
      source: raw,
      codeUnitStart: 2,
      codeUnitEnd: 4,
    );
    final second = DraftClassroomQuote.capture(
      snippetId: 'C1',
      source: raw,
      codeUnitStart: 7,
      codeUnitEnd: 9,
    );
    expect([first.start, first.end, second.start, second.end], [1, 3, 6, 8]);
    expect(first.text, second.text);
    expect(first.sameSelection(second), isFalse);
    expect(
      () => DraftClassroomQuote.capture(
        snippetId: 'C1',
        source: raw,
        codeUnitStart: 1,
        codeUnitEnd: 4,
      ),
      throwsFormatException,
    );
    final saved = DraftSnapshot(quotes: [first, second]);
    final reopened = DraftSnapshot.fromJson(saved.toJson());
    expect(reopened.quotes, hasLength(2));
    for (final quote in reopened.quotes) {
      expect(quote.matches(raw), isTrue);
      expect(quote.matches('$raw!'), isFalse);
    }
    final legacy = DraftSnapshot.fromJson({
      'version': 1,
      'quote': {'id': 'C1', 'text': '重复'},
    });
    expect(legacy.quotes.single.matches(raw), isFalse);
    expect(legacy.quotes.single.matches('只重复一次'), isTrue);
  });
}
