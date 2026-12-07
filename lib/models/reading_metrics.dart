/// A lightweight estimate for a mostly Chinese/English rendered answer.
/// CJK characters and alphabetic words use separate reading-speed rates.
int estimatedReadingMinutes(String source) {
  var han = 0, words = 0;
  var inWord = false;
  for (final point in source.runes) {
    final cjk =
        (point >= 0x3400 && point <= 0x9fff) ||
        (point >= 0x3040 && point <= 0x30ff) ||
        (point >= 0xac00 && point <= 0xd7af) ||
        (point >= 0x20000 && point <= 0x3134f);
    if (cjk) {
      han++;
      inWord = false;
    } else {
      final alphabetic =
          (point >= 48 && point <= 57) ||
          (point >= 65 && point <= 90) ||
          (point >= 97 && point <= 122) ||
          (point >= 0xc0 && point <= 0x2af);
      if (alphabetic && !inWord) words++;
      inWord = alphabetic;
    }
  }
  return (han / 420 + words / 220).ceil();
}
