import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// Exports only a bounded, flattened copy of a locally permitted image.
Future<Uint8List?> chatExportThumbnail(Stream<List<int>> source) async {
  final bytes = BytesBuilder(copy: false);
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    await for (final chunk in source) {
      if (chunk.length + bytes.length > 12 * 1024 * 1024) return null;
      bytes.add(chunk);
    }
    if (bytes.isEmpty) return null;
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes.takeBytes());
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width * descriptor.height > 44 * 1024 * 1024) {
      return null;
    }
    final ratio = math.min(
      1.0,
      1200 / math.max(descriptor.width, descriptor.height),
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (descriptor.width * ratio).round()),
      targetHeight: math.max(1, (descriptor.height * ratio).round()),
    );
    image = (await codec.getNextFrame()).image;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return png == null || png.lengthInBytes > 5 * 1024 * 1024
        ? null
        : png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
