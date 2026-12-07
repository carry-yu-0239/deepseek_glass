import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/message_quote.dart';
import '../services/chat_export.dart';
import '../ui/rich_reply.dart';

class ChatExportSelection {
  const ChatExportSelection(this.origins, this.images);
  final Set<MessageOrigin> origins;
  final ChatExportImages images;
}

/// Two steps: choose a set of exact revisions, and read only that projection.
/// No file or share action is available until the preview is approved.
class ChatExportSheet extends StatefulWidget {
  const ChatExportSheet({
    super.key,
    required this.source,
    required this.format,
    this.loadImages,
  });
  final ChatExportSnapshot source;
  final ChatExportFormat format;
  final Future<ChatExportImages> Function(ChatExportSnapshot)? loadImages;

  @override
  State<ChatExportSheet> createState() => _ChatExportSheetState();
}

class _ChatExportSheetState extends State<ChatExportSheet> {
  late final Set<MessageOrigin> _selected = {
    for (final turn in widget.source.turns) turn.origin,
  };
  bool _preview = false, _includeImages = false, _loading = false;
  int _previewRevision = 0;
  ChatExportImages _images = const {};

  Future<void> _refreshImages() async {
    final revision = ++_previewRevision;
    final load = widget.loadImages;
    final enabled = _preview && _includeImages && load != null;
    setState(() {
      _images = const {};
      _loading = enabled;
    });
    if (!enabled) return;
    try {
      final images = await load(widget.source.select(_selected));
      if (mounted && _previewRevision == revision) {
        setState(() => _images = images);
      }
    } catch (_) {
      // Preview remains usable when a local image cannot be read.
    } finally {
      if (mounted && _previewRevision == revision) {
        setState(() => _loading = false);
      }
    }
  }

  void _toggle(MessageOrigin origin) => setState(() {
    if (!_selected.remove(origin)) _selected.add(origin);
  });

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final source = _preview ? widget.source.select(_selected) : widget.source;
    final label = _preview ? '预览' : '选择消息';
    return SizedBox(
      height: (MediaQuery.sizeOf(context).height * .73)
          .clamp(200, 620)
          .toDouble(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 6, 15, 4),
            child: Text(
              '$label · ${widget.format.title}',
              style: prism.AppTextStyle.title2.of(context),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15),
            child: Wrap(
              spacing: 5,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '已选 ${_selected.length} 条',
                  style: prism.AppTextStyle.caption1
                      .of(context)
                      .copyWith(color: scheme.onSurfaceVariant),
                ),
                if (!_preview) ...[
                  prism.TextButton(
                    onPressed: () => setState(() {
                      _selected.addAll(source.turns.map((turn) => turn.origin));
                    }),
                    child: const Text('全选'),
                  ),
                  prism.TextButton(
                    onPressed: () => setState(_selected.clear),
                    child: const Text('清空'),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              key: ValueKey(_preview),
              padding: const EdgeInsets.symmetric(horizontal: 15),
              itemCount: source.turns.length,
              itemBuilder: (context, index) {
                final turn = source.turns[index];
                final selected = _selected.contains(turn.origin);
                final item = Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 10,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        '${!_preview && selected ? '✓  ' : ''}${turn.label}',
                        style: prism.AppTextStyle.headline.of(context),
                      ),
                      if (_preview && widget.format == ChatExportFormat.data)
                        Text(
                          const JsonEncoder.withIndent('  ').convert(turn.data),
                        )
                      else if (turn.body.isNotEmpty)
                        if (_preview &&
                            !turn.isUser &&
                            widget.format == ChatExportFormat.pdf)
                          RichReply(
                            text: turn.body,
                            scheme: scheme,
                            streaming: false,
                            onOpen: (_) {},
                          )
                        else
                          Text(
                            turn.body,
                            maxLines: _preview ? null : 2,
                            overflow: _preview ? null : TextOverflow.ellipsis,
                          ),
                      if (_preview)
                        for (final image in _images[turn.origin] ?? const [])
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Image.memory(
                              image.bytes,
                              width: 180,
                              height: 112,
                              fit: BoxFit.contain,
                              semanticLabel: image.label,
                              cacheWidth: 420,
                              errorBuilder: (_, _, _) => const Text('图片不可用'),
                            ),
                          ),
                      if (turn.attachments.isNotEmpty)
                        Text(
                          '附件：${turn.attachments.join('、')}',
                          style: prism.AppTextStyle.caption1.of(context),
                        ),
                      if (_preview)
                        for (final reference in turn.references)
                          Text(
                            reference,
                            style: prism.AppTextStyle.caption1.of(context),
                          ),
                    ],
                  ),
                );
                if (_preview) return item;
                return Semantics(
                  key: ValueKey(('export-row', turn.origin)),
                  selected: selected,
                  child: prism.PressSurface(
                    shape: prism.AppShape.md,
                    fill: selected
                        ? scheme.primary.withValues(alpha: .11)
                        : prism.Colors.transparent,
                    onPressed: () => _toggle(turn.origin),
                    child: item,
                  ),
                );
              },
            ),
          ),
          if (_loading) const Center(child: prism.ActivityIndicator(size: 17)),
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 5, 15, 12),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                if (widget.format == ChatExportFormat.pdf &&
                    source.turns.any((turn) => turn.attachments.isNotEmpty))
                  prism.TextButton(
                    onPressed: () {
                      _includeImages = !_includeImages;
                      _refreshImages();
                    },
                    child: Text(_includeImages ? '✓ 包含本地图片' : '包含本地图片'),
                  ),
                prism.TextButton(
                  onPressed: _preview
                      ? () {
                          _preview = false;
                          _refreshImages();
                        }
                      : () => Navigator.pop(context),
                  child: Text(_preview ? '调整范围' : '取消'),
                ),
                prism.FilledButton(
                  onPressed: _selected.isEmpty || _loading
                      ? null
                      : () {
                          if (!_preview) {
                            _preview = true;
                            _refreshImages();
                          } else {
                            Navigator.pop(
                              context,
                              ChatExportSelection(
                                Set.unmodifiable(_selected),
                                _images,
                              ),
                            );
                          }
                        },
                  child: Text(
                    _preview
                        ? widget.format == ChatExportFormat.image
                              ? '分享'
                              : '保存'
                        : '预览',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
