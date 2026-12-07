import 'package:flutter/services.dart';

import 'android_bridge.dart';

class OcrLine {
  const OcrLine(this.text, this.bounds);
  final String text;
  final Rect bounds;

  /// Convert recognized crop-relative coordinates back to the displayed image.
  Rect imageBounds(Rect crop) => Rect.fromLTRB(
    crop.left + bounds.left * crop.width,
    crop.top + bounds.top * crop.height,
    crop.left + bounds.right * crop.width,
    crop.top + bounds.bottom * crop.height,
  );

  static OcrLine? decode(Object? value) {
    if (value is! Map || value['text'] is! String || value['rect'] is! List)
      return null;
    final text = (value['text'] as String).trim();
    final data = value['rect'] as List;
    if (text.isEmpty ||
        text.length > 512 ||
        data.length != 4 ||
        data.any(
          (unit) => unit is! num || !unit.isFinite || unit < 0 || unit > 1,
        ))
      return null;
    final coordinates = data.cast<num>().map((n) => n.toDouble()).toList();
    if (coordinates[0] >= coordinates[2] || coordinates[1] >= coordinates[3])
      return null;
    return OcrLine(
      text,
      Rect.fromLTRB(
        coordinates[0],
        coordinates[1],
        coordinates[2],
        coordinates[3],
      ),
    );
  }
}

class LocalImageRecognition {
  const LocalImageRecognition();
  static bool get available => AndroidBridge.available;

  Future<List<OcrLine>> recognize(Uint8List png) async {
    if (!available || png.isEmpty || png.length > 8 * 1024 * 1024)
      return const [];
    final result = await const MethodChannel(
      'glassseek/android',
    ).invokeListMethod<Object?>('recognizeLocalImage', {'png': png});
    return (result ?? const [])
        .take(200)
        .map(OcrLine.decode)
        .nonNulls
        .toList(growable: false);
  }
}
