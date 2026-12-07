import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:uuid/uuid.dart';
import 'package:share_plus/share_plus.dart';

import '../services/image_ocr.dart';
import 'image_ocr_sheet.dart';
import 'glass_chip.dart';
import 'prism_motion.dart';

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
    this.onReuse,
    this.progress,
    this.processing = false,
    this.alignEnd = false,
    this.isHistory = false,
  });
  final List<({String name, PlatformFile? draft, String? saved})> items;
  final ValueChanged<int>? onRemove;
  final Future<void> Function(int)? onReuse;
  final double? progress;
  final bool processing, alignEnd, isHistory;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, bounds) => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: bounds.hasBoundedWidth ? bounds.maxWidth : 0,
              ),
              child: Row(
                mainAxisAlignment: alignEnd
                    ? MainAxisAlignment.end
                    : MainAxisAlignment.start,
                children: [
                  for (var i = 0; i < items.length; i++)
                    Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: alignEnd && i > 0 ? 6 : 0,
                        end: !alignEnd && i < items.length - 1 ? 6 : 0,
                      ),
                      child: _AttachmentTile(
                        key: ValueKey((
                          i,
                          items[i].name,
                          items[i].draft?.path,
                          items[i].draft?.identifier,
                          items[i].saved,
                        )),
                        item: items[i],
                        isHistory: isHistory,
                        remove: onRemove == null ? null : () => onRemove!(i),
                        reuse: onReuse == null ? null : () => onReuse!(i),
                      ),
                    ),
                ],
              ),
            ),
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
  const _AttachmentTile({
    super.key,
    required this.item,
    this.remove,
    this.reuse,
    required this.isHistory,
  });
  final ({String name, PlatformFile? draft, String? saved}) item;
  final VoidCallback? remove;
  final bool isHistory;
  final Future<void> Function()? reuse;

  @override
  State<_AttachmentTile> createState() => _AttachmentTileState();
}

class _AttachmentTileState extends State<_AttachmentTile> {
  late Future<_LocalAttachment> _resolved = _resolve();
  bool _previewFailed = false, _openingManaged = false;

  Future<_LocalAttachment> _readManaged(PlatformFile file) async {
    final stream = file.readStream;
    if (stream == null) return const _LocalAttachment();
    final builder = BytesBuilder(copy: false);
    await for (final bytes in stream) {
      if (bytes.length > file.size - builder.length) {
        throw const FormatException('Attachment length mismatch');
      }
      builder.add(bytes);
    }
    if (builder.length != file.size) {
      throw const FormatException('Attachment length mismatch');
    }
    final bytes = builder.takeBytes();
    final mime = _AttachmentDetails.from(file.name, file.size).mime;
    return _LocalAttachment(
      image: AttachmentImages.isImage(file) ? MemoryImage(bytes) : null,
      file: XFile.fromData(bytes, name: file.name, mimeType: mime),
      bytes: bytes,
    );
  }

  Future<void> _openManaged(
    PlatformFile file,
    _AttachmentDetails details,
  ) async {
    if (_openingManaged) return;
    setState(() {
      _openingManaged = true;
      _previewFailed = false;
    });
    try {
      final local = await _readManaged(file);
      if (!mounted || !identical(widget.item.draft, file)) return;
      if (local.image case final image?) {
        await _openImage(
          context,
          image,
          details.name,
          actions: (ctx) => _openFile(ctx, local, details, reuse: widget.reuse),
        );
      } else if (local.file != null) {
        await _openFile(context, local, details, reuse: widget.reuse);
      }
    } catch (_) {
      if (mounted) setState(() => _previewFailed = true);
    } finally {
      if (mounted) setState(() => _openingManaged = false);
    }
  }

  @override
  void didUpdateWidget(_AttachmentTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item != widget.item) _resolved = _resolve();
  }

  Future<_LocalAttachment> _resolve() async {
    final item = widget.item;
    final draft = item.draft;
    final saved = item.saved;
    final image = saved == null ? null : await AttachmentImages.load(saved);
    if (draft == null) return _LocalAttachment(image: image);
    final isImage = AttachmentImages.isImage(draft);
    // Load only small thumbnail candidates eagerly. Files and full images
    // decrypt on demand, and no plaintext path is kept in a saved draft.
    if (draft.readStream != null &&
        draft.path == null &&
        draft.bytes == null &&
        isImage &&
        draft.size <= 1024 * 1024) {
      try {
        return await _readManaged(draft);
      } catch (_) {
        return _LocalAttachment(image: image);
      }
    }
    final mime = _AttachmentDetails.from(draft.name, draft.size).mime;
    if (draft.bytes case final bytes? when bytes.isNotEmpty) {
      return _LocalAttachment(
        image: image ?? (isImage ? MemoryImage(bytes) : null),
        file: XFile.fromData(bytes, name: draft.name, mimeType: mime),
        bytes: bytes,
      );
    }
    if (draft.path case final path? when !kIsWeb) {
      final local = File(path);
      try {
        if (await local.exists()) {
          return _LocalAttachment(
            image: image ?? (isImage ? FileImage(local) : null),
            file: XFile(path, name: draft.name, mimeType: mime),
          );
        }
      } catch (_) {
        // A deleted picker cache leaves metadata, not a broken tap target.
      }
    }
    return _LocalAttachment(image: image);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final details = _AttachmentDetails.from(
      widget.item.name,
      widget.item.draft?.size,
    );
    return FutureBuilder<_LocalAttachment>(
      future: _resolved,
      builder: (context, snap) {
        final local = snap.connectionState == ConnectionState.done
            ? snap.data
            : null;
        final image = local?.image;
        final draft = widget.item.draft;
        final tap = image != null
            ? () => unawaited(
                _openImage(
                  context,
                  image,
                  details.name,
                  actions: local?.file == null
                      ? null
                      : (ctx) => _openFile(
                          ctx,
                          local!,
                          details,
                          reuse: widget.reuse,
                        ),
                ),
              )
            : local?.file != null
            ? () => unawaited(
                _openFile(context, local!, details, reuse: widget.reuse),
              )
            : draft != null && draft.readStream != null
            ? () => unawaited(_openManaged(draft, details))
            : null;
        final detailsRow = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: SizedBox.square(
                dimension: 41,
                child: image == null
                    ? _FileIcon(details: details, scheme: scheme)
                    : Image(
                        image: ResizeImage(
                          image,
                          width: 112,
                          height: 112,
                          policy: ResizeImagePolicy.fit,
                        ),
                        fit: BoxFit.cover,
                        excludeFromSemantics: true,
                        errorBuilder: (_, _, _) =>
                            _FileIcon(details: details, scheme: scheme),
                      ),
              ),
            ),
            const SizedBox(width: 9),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 145),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    details.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: prism.AppTextStyle.footnote
                        .of(context, emphasized: true)
                        .copyWith(color: scheme.onSurface),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _previewFailed
                        ? '附件不可用，请重新选择'
                        : _openingManaged
                        ? '正在打开…'
                        : widget.isHistory &&
                              snap.connectionState == ConnectionState.done &&
                              tap == null
                        ? '${details.type} · 原件不可用'
                        : details.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: prism.AppTextStyle.caption2
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        );
        return prism.LiquidGlass(
          style: prism.LiquidGlassStyle.pill(scheme),
          borderRadius: prism.AppRadius.md,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                label: details.name,
                value: details.subtitle,
                button: tap == null ? null : true,
                onTap: tap,
                child: ExcludeSemantics(
                  child: tap == null
                      ? Padding(
                          key: ValueKey(('attachment-static', details.name)),
                          padding: const EdgeInsetsDirectional.fromSTEB(
                            6,
                            6,
                            10,
                            6,
                          ),
                          child: detailsRow,
                        )
                      : ElasticControl(
                          child: prism.PressSurface(
                            key: ValueKey(('attachment-open', details.name)),
                            fill: const Color(0x00000000),
                            shape: prism.AppShape.md,
                            padding: const EdgeInsets.fromLTRB(6, 6, 10, 6),
                            onPressed: tap,
                            child: detailsRow,
                          ),
                        ),
                ),
              ),
              if (widget.remove != null)
                ElasticControl(
                  child: prism.IconButton(
                    tooltip: '移除附件',
                    onPressed: widget.remove,
                    icon: const GlyphIcon(Glyphs.close),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _LocalAttachment {
  const _LocalAttachment({this.image, this.file, this.bytes});
  final ImageProvider? image;
  final XFile? file;
  final Uint8List? bytes;
}

class _AttachmentDetails {
  const _AttachmentDetails(this.name, this.extension, this.bytes);

  factory _AttachmentDetails.from(String source, int? bytes) {
    final basename = source.split(RegExp(r'[/\\]')).last;
    final name = basename.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ').trim();
    final suffix = name.lastIndexOf('.');
    return _AttachmentDetails(
      name.isNotEmpty ? name : '附件',
      suffix > 0 && suffix < name.length - 1
          ? name.substring(suffix + 1).toLowerCase()
          : '',
      bytes,
    );
  }

  final String name, extension;
  final int? bytes;
  bool get isPicture => AttachmentImages.extensions.contains(extension);
  bool get isText => const {
    'txt',
    'text',
    'md',
    'mdx',
    'csv',
    'tsv',
    'json',
    'jsonl',
    'xml',
    'yaml',
    'yml',
    'toml',
    'ini',
    'log',
    'js',
    'ts',
    'tsx',
    'jsx',
    'dart',
    'py',
    'c',
    'cpp',
    'h',
    'rs',
    'go',
    'java',
    'kt',
    'sql',
    'sh',
    'html',
    'css',
  }.contains(extension);

  String get type => switch (extension) {
    'jpg' || 'jpeg' => 'JPEG',
    'png' => 'PNG',
    'gif' => 'GIF',
    'webp' => 'WebP',
    'pdf' => 'PDF',
    'doc' || 'docx' => 'Word',
    'ppt' || 'pptx' => 'PowerPoint',
    'xls' || 'xlsx' => 'Excel',
    'md' || 'mdx' => 'Markdown',
    'txt' || 'text' => '纯文本',
    'zip' || 'rar' || '7z' || 'gz' => '压缩包',
    'mp3' || 'wav' || 'm4a' || 'aac' || 'flac' => '音频',
    'mp4' || 'mov' || 'mkv' || 'webm' => '视频',
    _ =>
      RegExp(r'^[a-z0-9]{1,8}$').hasMatch(extension)
          ? extension.toUpperCase()
          : '文件',
  };

  String get mime => switch (extension) {
    'pdf' => 'application/pdf',
    'zip' => 'application/zip',
    'doc' => 'application/msword',
    'docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xls' => 'application/vnd.ms-excel',
    'xlsx' =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'ppt' => 'application/vnd.ms-powerpoint',
    'pptx' =>
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'json' => 'application/json',
    'csv' => 'text/csv',
    _ => isText ? 'text/plain' : 'application/octet-stream',
  };

  String get subtitle {
    final value = bytes;
    if (value == null || value < 0) return type;
    if (value < 1024) return '$type · $value B';
    for (final (unit, divisor) in [
      ('GB', 1024 * 1024 * 1024),
      ('MB', 1024 * 1024),
      ('KB', 1024),
    ]) {
      if (value >= divisor) {
        final n = value / divisor;
        final rendered = n.toStringAsFixed(n < 10 && n != n.round() ? 1 : 0);
        return '$type · $rendered $unit';
      }
    }
    return type;
  }
}

const _imageGlyph = Glyph([
  GlyphPath(
    'M4 6 H20 V18 H4 Z M4 16 L9 11 L12 14 L15 10 L20 16',
    role: GlyphRole.line,
  ),
  GlyphCircle(8, 9, 1, solid: true),
]);
const _fileGlyph = Glyph([
  GlyphPath(
    'M6 3 H14 L18 7 V21 H6 Z M14 3 V7 H18 M9 12 H15 M9 16 H15',
    role: GlyphRole.line,
  ),
]);

class _FileIcon extends StatelessWidget {
  const _FileIcon({required this.details, required this.scheme});
  final _AttachmentDetails details;
  final prism.ColorScheme scheme;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: scheme.primary.withValues(alpha: .09),
    child: Center(
      child: GlyphIcon(
        details.isPicture ? _imageGlyph : _fileGlyph,
        color: scheme.primary,
        size: 21,
      ),
    ),
  );
}

Future<void> _openImage(
  BuildContext context,
  ImageProvider image,
  String name, {
  Future<void> Function(BuildContext)? actions,
}) async {
  final reduced = MediaQuery.disableAnimationsOf(context);
  final seed = prism.Theme.of(context).colorScheme.primary;
  await Navigator.of(context).push<void>(
    PageRouteBuilder(
      settings: const RouteSettings(name: 'attachment-image-preview'),
      transitionDuration: reduced
          ? Duration.zero
          : const Duration(milliseconds: 180),
      reverseTransitionDuration: reduced
          ? Duration.zero
          : const Duration(milliseconds: 150),
      pageBuilder: (_, _, _) => prism.Theme(
        data: prism.ThemeData(
          colorScheme: prism.ColorScheme.fromSeed(
            seedColor: seed,
            brightness: Brightness.dark,
          ),
        ),
        child: _CinemaImage(image: image, name: name, actions: actions),
      ),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

class _CinemaImage extends StatefulWidget {
  const _CinemaImage({required this.image, required this.name, this.actions});
  final Future<void> Function(BuildContext)? actions;
  final ImageProvider image;
  final String name;

  @override
  State<_CinemaImage> createState() => _CinemaImageState();
}

class _CinemaImageState extends State<_CinemaImage> {
  final _transform = TransformationController();
  Offset _doubleTap = Offset.zero;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  void _zoom() {
    if (_transform.value.getMaxScaleOnAxis() > 1.01) {
      _transform.value = Matrix4.identity();
      return;
    }
    const zoom = 2.35;
    _transform.value = Matrix4.diagonal3Values(zoom, zoom, 1)
      ..setTranslationRaw(
        _doubleTap.dx * (1 - zoom),
        _doubleTap.dy * (1 - zoom),
        0,
      );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: ColoredBox(
        key: const ValueKey('attachment-image-preview'),
        color: const Color(0xff0b0d10),
        child: SafeArea(
          child: Column(
            children: [
              if (LocalImageRecognition.available)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 12,
                      top: 6,
                    ),
                    child: GlassChip(
                      key: const ValueKey('attachment-ocr'),
                      label: '提取文字',
                      glass: prism.LiquidGlassStyle.pill(scheme),
                      onTap: () =>
                          showImageOcrSheet(context, widget.image, widget.name),
                    ),
                  ),
                ),
              if (widget.actions case final actions?)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 12,
                      top: 6,
                    ),
                    child: ElasticControl(
                      child: prism.TextButton(
                        onPressed: () => unawaited(actions(context)),
                        child: const Text('文件操作'),
                      ),
                    ),
                  ),
                ),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 12, 4),
                  child: ElasticControl(
                    child: prism.LiquidGlass(
                      style: prism.LiquidGlassStyle.pill(scheme),
                      borderRadius: prism.AppRadius.full,
                      child: prism.IconButton(
                        key: const ValueKey('attachment-preview-close'),
                        tooltip: '关闭图片',
                        onPressed: () => Navigator.of(context).maybePop(),
                        icon: const GlyphIcon(
                          Glyphs.close,
                          color: Color(0xfff2f4f8),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, bounds) {
                    final scale = MediaQuery.devicePixelRatioOf(context) * 2;
                    final view = ResizeImage(
                      widget.image,
                      width: (bounds.maxWidth * scale).round().clamp(1, 2400),
                      height: (bounds.maxHeight * scale).round().clamp(1, 2400),
                      policy: ResizeImagePolicy.fit,
                    );
                    return GestureDetector(
                      onDoubleTapDown: (details) =>
                          _doubleTap = details.localPosition,
                      onDoubleTap: _zoom,
                      child: InteractiveViewer(
                        key: const ValueKey('attachment-image-zoom'),
                        transformationController: _transform,
                        minScale: 1,
                        maxScale: 6,
                        child: SizedBox.expand(
                          child: Image(
                            image: view,
                            fit: BoxFit.contain,
                            semanticLabel: widget.name,
                            errorBuilder: (_, _, _) => Center(
                              child: Text(
                                '无法预览图片',
                                style: prism.AppTextStyle.body
                                    .of(context)
                                    .copyWith(color: const Color(0xffe2e5eb)),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 9, 20, 10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: prism.LiquidGlass(
                    style: prism.LiquidGlassStyle.pill(scheme),
                    borderRadius: prism.AppRadius.lg,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      child: Text(
                        widget.name,
                        key: const ValueKey('attachment-image-caption'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: prism.AppTextStyle.caption1
                            .of(context)
                            .copyWith(color: const Color(0xffe2e5eb)),
                      ),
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

Future<void> _openFile(
  BuildContext context,
  _LocalAttachment local,
  _AttachmentDetails details, {
  Future<void> Function()? reuse,
}) async {
  final shouldReuse = await prism.showFormSheet<bool>(
    context: context,
    builder: (_) =>
        _FileSheet(local: local, details: details, canReuse: reuse != null),
  );
  if (shouldReuse == true) await reuse?.call();
}

class _FileSheet extends StatefulWidget {
  const _FileSheet({
    required this.local,
    required this.details,
    required this.canReuse,
  });
  final bool canReuse;
  final _LocalAttachment local;
  final _AttachmentDetails details;

  @override
  State<_FileSheet> createState() => _FileSheetState();
}

class _FileSheetState extends State<_FileSheet> {
  static const _maxPreview = 64 * 1024;
  bool _sharing = false;
  String? _actionError;
  late final _text = widget.details.isText ? _read() : null;

  Future<(String, bool)?> _read() async {
    try {
      final bytes = widget.local.bytes;
      final (data, cut) = bytes != null
          ? (bytes.take(_maxPreview).toList(), bytes.length > _maxPreview)
          : await _readFile(widget.local.file!.path);
      return (utf8.decode(data, allowMalformed: true), cut);
    } catch (_) {
      return null;
    }
  }

  Future<(List<int>, bool)> _readFile(String path) async {
    final handle = await File(path).open();
    try {
      final bytes = await handle.read(_maxPreview + 1);
      return (bytes.take(_maxPreview).toList(), bytes.length > _maxPreview);
    } finally {
      await handle.close();
    }
  }

  Future<void> _share(BuildContext button) async {
    if (_sharing) return;
    final box = button.findRenderObject();
    final anchor = box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    setState(() {
      _sharing = true;
      _actionError = null;
    });
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [widget.local.file!],
          fileNameOverrides: [widget.details.name],
          sharePositionOrigin: anchor,
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _actionError = '无法分享文件');
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _save() async {
    if (_sharing) return;
    setState(() {
      _sharing = true;
      _actionError = null;
    });
    try {
      final bytes =
          widget.local.bytes ?? await widget.local.file!.readAsBytes();
      await FilePicker.platform.saveFile(
        fileName: widget.details.name,
        bytes: bytes,
      );
    } catch (_) {
      if (mounted) setState(() => _actionError = '无法保存文件');
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final details = widget.details;
    final text = _text;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 17),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: SizedBox.square(
                    dimension: 45,
                    child: _FileIcon(details: details, scheme: scheme),
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        details.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: prism.AppTextStyle.headline.of(context),
                      ),
                      Text(
                        details.subtitle,
                        style: prism.AppTextStyle.caption1
                            .of(context)
                            .copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                ElasticControl(
                  child: prism.IconButton(
                    tooltip: '关闭附件',
                    icon: const GlyphIcon(Glyphs.close),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ),
              ],
            ),
            if (text != null) ...[
              const SizedBox(height: 12),
              FutureBuilder<(String, bool)?>(
                future: text,
                builder: (context, snap) {
                  if (snap.connectionState != ConnectionState.done) {
                    return const Center(
                      child: prism.ActivityIndicator(size: 20),
                    );
                  }
                  final data = snap.data;
                  if (data == null) return const Text('无法预览文件');
                  final preview = data.$1;
                  return DecoratedBox(
                    decoration: ShapeDecoration(
                      color: scheme.onSurface.withValues(alpha: .04),
                      shape: prism.AppShape.lg,
                    ),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: math.min(
                          MediaQuery.sizeOf(context).height * .35,
                          360,
                        ),
                      ),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(11),
                        child: prism.SelectionArea(
                          child: Text(
                            preview.isEmpty
                                ? '空文件'
                                : data.$2
                                ? '$preview\n…'
                                : preview,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 13,
                              color: scheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
            const SizedBox(height: 8),
            if (_actionError case final error?)
              Text(
                error,
                style: prism.AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.error),
              ),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 2,
              children: [
                Builder(
                  builder: (button) => ElasticControl(
                    enabled: !_sharing,
                    child: prism.TextButton(
                      onPressed: _sharing
                          ? null
                          : () => unawaited(_share(button)),
                      child: const Text('分享文件'),
                    ),
                  ),
                ),
                ElasticControl(
                  enabled: !_sharing,
                  child: prism.TextButton(
                    onPressed: _sharing ? null : () => unawaited(_save()),
                    child: const Text('保存文件'),
                  ),
                ),
                if (widget.canReuse)
                  ElasticControl(
                    enabled: !_sharing,
                    child: prism.TextButton(
                      onPressed: _sharing
                          ? null
                          : () => Navigator.of(context).pop(true),
                      child: const Text('添加到输入栏'),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
