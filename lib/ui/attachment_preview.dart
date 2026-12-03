import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:uuid/uuid.dart';

class AttachmentImages {
  static const extensions = {'jpg', 'jpeg', 'png', 'gif', 'webp'};
  static bool isImage(PlatformFile file) =>
      extensions.contains(file.extension?.toLowerCase());

  static Future<Directory> _folder() async {
    final root = await getApplicationSupportDirectory();
    return Directory('${root.path}/conversation-images');
  }

  static Future<String?> save(PlatformFile source) async {
    if (kIsWeb || !isImage(source) || source.path == null) return null;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromFilePath(source.path!);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final scale = math.min(
        1.0,
        1600 / math.max(descriptor.width, descriptor.height),
      );
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      image = (await codec.getNextFrame()).image;
      final pixels = await image.toByteData(format: ui.ImageByteFormat.png);
      if (pixels == null) return null;
      final folder = await _folder();
      await folder.create(recursive: true);
      final name = '${const Uuid().v4()}.png';
      await File(
        '${folder.path}/$name',
      ).writeAsBytes(pixels.buffer.asUint8List());
      return name;
    } catch (_) {
      return null;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  static Future<ImageProvider?> load(String name) async {
    if (kIsWeb || !RegExp(r'^[0-9a-f-]{36}\.png$').hasMatch(name)) return null;
    try {
      final file = File('${(await _folder()).path}/$name');
      return await file.exists() ? FileImage(file) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> delete(String name) async {
    final provider = await load(name);
    if (provider is FileImage) {
      try {
        await provider.file.delete();
      } catch (_) {}
    }
  }
}

class AttachmentStrip extends StatelessWidget {
  const AttachmentStrip({
    super.key,
    required this.items,
    this.onRemove,
    this.progress,
    this.processing = false,
  });
  final List<({String name, PlatformFile? draft, String? saved})> items;
  final ValueChanged<int>? onRemove;
  final double? progress;
  final bool processing;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              for (var i = 0; i < items.length; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: _AttachmentTile(
                    key: ValueKey((
                      items[i].name,
                      items[i].draft?.path,
                      items[i].saved,
                    )),
                    item: items[i],
                    remove: onRemove == null ? null : () => onRemove!(i),
                  ),
                ),
            ],
          ),
        ),
        if (progress case final value?)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 3, 4, 4),
            child: Row(
              children: [
                Text(
                  processing ? '正在准备预览' : '上传 ${(value * 100).round()}%',
                  style: prism.AppTextStyle.caption1.of(context),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Semantics(
                    value: processing ? null : '${(value * 100).round()}%',
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: ColoredBox(
                        color: scheme.primary.withValues(alpha: .13),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: value,
                            child: SizedBox(
                              height: 3,
                              child: ColoredBox(color: scheme.primary),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _AttachmentTile extends StatefulWidget {
  const _AttachmentTile({super.key, required this.item, this.remove});
  final ({String name, PlatformFile? draft, String? saved}) item;
  final VoidCallback? remove;
  @override
  State<_AttachmentTile> createState() => _AttachmentTileState();
}

class _AttachmentTileState extends State<_AttachmentTile> {
  late final Future<ImageProvider?> _provider = _image();

  Future<ImageProvider?> _image() async {
    if (widget.item.saved case final saved?)
      return AttachmentImages.load(saved);
    if (widget.item.draft case final draft?
        when AttachmentImages.isImage(draft)) {
      if (draft.bytes != null) return MemoryImage(draft.bytes!);
      if (!kIsWeb && draft.path != null) return FileImage(File(draft.path!));
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return FutureBuilder<ImageProvider?>(
      future: _provider,
      builder: (context, snap) {
        final image = snap.data;
        return prism.LiquidGlass(
          style: prism.LiquidGlassStyle.pill(scheme),
          borderRadius: prism.AppRadius.md,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              prism.TextButton(
                onPressed: image == null
                    ? null
                    : () => prism.showFloatingDialog<void>(
                        context: context,
                        child: _FullImage(image: image, name: widget.item.name),
                      ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (image != null) ...[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image(
                          image: ResizeImage(
                            image,
                            width: 100,
                            height: 100,
                            policy: ResizeImagePolicy.fit,
                          ),
                          width: 35,
                          height: 35,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) =>
                              const SizedBox(width: 35, height: 35),
                        ),
                      ),
                      const SizedBox(width: 7),
                    ],
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 130),
                      child: Text(
                        widget.item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.remove != null)
                prism.IconButton(
                  tooltip: '移除附件',
                  onPressed: widget.remove,
                  icon: const GlyphIcon(Glyphs.close),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _FullImage extends StatelessWidget {
  const _FullImage({required this.image, required this.name});
  final ImageProvider image;
  final String name;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    // Keep roughly 2x screen detail for zoom, without decoding a full original.
    final screen = MediaQuery.sizeOf(context);
    final scale = MediaQuery.devicePixelRatioOf(context) * 2;
    final preview = ResizeImage(
      image,
      width: (screen.width * scale).round().clamp(1, 2400),
      height: (screen.height * scale).round().clamp(1, 2400),
      policy: ResizeImagePolicy.fit,
    );
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: prism.LiquidGlass(
          style: prism.LiquidGlassStyle.alert(scheme),
          borderRadius: prism.AppRadius.xl,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 5, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    prism.IconButton(
                      tooltip: '关闭',
                      onPressed: () => Navigator.pop(context),
                      icon: const GlyphIcon(Glyphs.close),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: InteractiveViewer(
                  minScale: 1,
                  maxScale: 6,
                  child: Center(
                    child: Image(
                      image: preview,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Text('无法打开图片'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
