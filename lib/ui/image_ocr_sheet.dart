import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../services/image_ocr.dart';
import 'glass_chip.dart';
import 'prism_motion.dart';

Future<void> showImageOcrSheet(
  BuildContext context,
  ImageProvider image,
  String name,
) => prism.showFormSheet<void>(
  context: context,
  builder: (_) => _ImageOcrSheet(image: image, name: name),
);

class _ImageOcrSheet extends StatefulWidget {
  const _ImageOcrSheet({required this.image, required this.name});
  final ImageProvider image;
  final String name;

  @override
  State<_ImageOcrSheet> createState() => _ImageOcrSheetState();
}

class _ImageOcrSheetState extends State<_ImageOcrSheet> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  ui.Image? _image;
  Rect _crop = const Rect.fromLTWH(0, 0, 1, 1);
  Offset? _dragFrom;
  List<OcrLine> _lines = const [];
  OcrLine? _selected;
  bool _processing = false;
  String? _status;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_stream != null) return;
    _stream = ResizeImage(
      widget.image,
      width: 1500,
      height: 1500,
      policy: ResizeImagePolicy.fit,
    ).resolve(createLocalImageConfiguration(context));
    _listener = ImageStreamListener(
      (info, synchronousCall) {
        if (!mounted || _image != null) {
          info.dispose();
          return;
        }
        final copy = info.image.clone();
        info.dispose();
        setState(() => _image = copy);
      },
      onError: (_, _) {
        if (mounted) setState(() => _status = '无法读取图片');
      },
    );
    _stream!.addListener(_listener!);
  }

  @override
  void dispose() {
    if (_listener != null) _stream?.removeListener(_listener!);
    _image?.dispose();
    super.dispose();
  }

  Offset _normal(Offset point, Size size) => Offset(
    (point.dx / size.width).clamp(0, 1).toDouble(),
    (point.dy / size.height).clamp(0, 1).toDouble(),
  );

  void _drag(Offset point, Size size) {
    if (_processing || _dragFrom == null) return;
    final next = Rect.fromPoints(_dragFrom!, _normal(point, size));
    if (next.width == 0 || next.height == 0) return;
    setState(() {
      _crop = next;
      _lines = const [];
      _selected = null;
      _status = null;
    });
  }

  Future<void> _recognize() async {
    final image = _image;
    if (_processing || image == null) return;
    final area = Rect.fromLTRB(
      _crop.left * image.width,
      _crop.top * image.height,
      _crop.right * image.width,
      _crop.bottom * image.height,
    );
    final scale = math.min(1.0, 1400 / math.max(area.width, area.height));
    final width = (area.width * scale).round(),
        height = (area.height * scale).round();
    if (width < 16 || height < 16) {
      setState(() => _status = '选区太小');
      return;
    }
    setState(() {
      _processing = true;
      _status = null;
      _selected = null;
    });
    ui.Picture? picture;
    ui.Image? cropped;
    try {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawImageRect(
        image,
        area,
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..filterQuality = FilterQuality.medium,
      );
      picture = recorder.endRecording();
      cropped = await picture.toImage(width, height);
      final pixels = await cropped.toByteData(format: ui.ImageByteFormat.png);
      if (!mounted || pixels == null) return;
      final rows = await const LocalImageRecognition().recognize(
        pixels.buffer.asUint8List(pixels.offsetInBytes, pixels.lengthInBytes),
      );
      if (!mounted) return;
      setState(() {
        _lines = rows;
        if (rows.isEmpty) _status = '选区内没有识别到文字';
      });
    } catch (_) {
      if (mounted) setState(() => _status = '识别失败，请重试');
    } finally {
      cropped?.dispose();
      picture?.dispose();
      if (mounted) setState(() => _processing = false);
    }
  }

  Future<void> _copy({bool location = false}) async {
    final line = _selected;
    final text = line?.text ?? _lines.map((entry) => entry.text).join('\n');
    if (text.isEmpty) return;
    String percent(double n) => '${(n * 100).round()}%';
    final region = line?.imageBounds(_crop) ?? _crop;
    final source = String.fromCharCodes(widget.name.trim().runes.take(100));
    final label =
        '图片「$source」选区：左 ${percent(region.left)}、上 ${percent(region.top)}、'
        '右 ${percent(region.right)}、下 ${percent(region.bottom)}';
    await Clipboard.setData(
      ClipboardData(text: location ? '$label\n$text' : text),
    );
    if (mounted) setState(() => _status = '已复制识别文字');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final glass = prism.LiquidGlassStyle.pill(scheme);
    final image = _image;
    return SizedBox(
      height: (MediaQuery.sizeOf(context).height * .75)
          .clamp(220, 650)
          .toDouble(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 6),
            child: Text('识别图片文字', style: prism.AppTextStyle.title2.of(context)),
          ),
          Expanded(
            flex: 3,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: LayoutBuilder(
                builder: (context, bounds) {
                  if (image == null)
                    return _status == null
                        ? const Center(child: prism.ActivityIndicator())
                        : const SizedBox.shrink();
                  final size = applyBoxFit(
                    BoxFit.contain,
                    Size(image.width.toDouble(), image.height.toDouble()),
                    bounds.biggest,
                  ).destination;
                  return Center(
                    child: SizedBox.fromSize(
                      size: size,
                      child: GestureDetector(
                        key: const ValueKey('ocr-selection-surface'),
                        onPanStart: _processing
                            ? null
                            : (event) => _dragFrom = _normal(
                                event.localPosition,
                                size,
                              ),
                        onPanUpdate: _processing
                            ? null
                            : (event) => _drag(event.localPosition, size),
                        onPanEnd: (_) => _dragFrom = null,
                        onPanCancel: () => _dragFrom = null,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            RawImage(image: image, fit: BoxFit.fill),
                            IgnorePointer(
                              child: CustomPaint(
                                painter: _RegionPainter(
                                  _crop,
                                  _selected?.imageBounds(_crop),
                                  scheme.primary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                GlassChip(
                  key: const ValueKey('ocr-run'),
                  label: _processing ? '正在识别' : '识别选区',
                  glass: glass,
                  onTap: _processing || image == null ? null : _recognize,
                ),
                GlassChip(
                  label: '全图',
                  glass: glass,
                  onTap: _processing
                      ? null
                      : () => setState(() {
                          _crop = const Rect.fromLTWH(0, 0, 1, 1);
                          _lines = const [];
                          _selected = null;
                          _status = null;
                        }),
                ),
                if (_lines.isNotEmpty)
                  GlassChip(
                    label: _selected == null ? '复制全部' : '复制本行',
                    glass: glass,
                    onTap: _copy,
                  ),
                if (_lines.isNotEmpty)
                  GlassChip(
                    label: '复制带位置',
                    glass: glass,
                    onTap: () => _copy(location: true),
                  ),
              ],
            ),
          ),
          if (_status case final status?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Semantics(liveRegion: true, child: Text(status)),
            ),
          Expanded(
            flex: 2,
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: _lines.length,
              itemBuilder: (context, index) {
                final line = _lines[index];
                return ElasticControl(
                  child: prism.TextButton(
                    key: ValueKey(('ocr-line', index)),
                    onPressed: () => setState(
                      () => _selected = _selected == line ? null : line,
                    ),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        line.text,
                        style: TextStyle(
                          color: _selected == line
                              ? scheme.primary
                              : scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RegionPainter extends CustomPainter {
  const _RegionPainter(this.crop, this.selected, this.color);
  final Rect crop;
  final Rect? selected;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    Rect project(Rect rect) => Rect.fromLTRB(
      rect.left * size.width,
      rect.top * size.height,
      rect.right * size.width,
      rect.bottom * size.height,
    );
    final region = project(crop);
    canvas.drawPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(Offset.zero & size),
        Path()..addRect(region),
      ),
      Paint()..color = const Color(0x79000000),
    );
    final border = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = color;
    canvas.drawRect(region.deflate(1), border);
    if (selected case final item?) {
      final hit = project(item);
      canvas.drawRect(hit, Paint()..color = color.withValues(alpha: .28));
      canvas.drawRect(hit, border);
    }
  }

  @override
  bool shouldRepaint(_RegionPainter old) =>
      old.crop != crop || old.selected != selected || old.color != color;
}
