import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:prism_ui/icons/icons.dart';
import 'package:share_plus/share_plus.dart';
import '../models/chat_message.dart';
import '../services/chat_export.dart';
import '../ui/prism_motion.dart';

enum HistoryFilter { chats, favorites, archive }

List<ChatSession> visibleHistory(
  List<ChatSession> sessions,
  HistoryFilter filter,
  String search,
) {
  final query = search.trim().toLowerCase();
  final matches = sessions.where((session) {
    final included = switch (filter) {
      HistoryFilter.chats => !session.archived,
      HistoryFilter.favorites => session.favorite && !session.archived,
      HistoryFilter.archive => session.archived,
    };
    if (!included) return false;
    return query.isEmpty ||
        session.title.toLowerCase().contains(query) ||
        session.messages.any(
          (message) =>
              message.content.toLowerCase().contains(query) ||
              message.attachments.any(
                (name) => name.toLowerCase().contains(query),
              ),
        );
  }).toList();
  return [
    ...matches.where((chat) => chat.pinned),
    ...matches.where((chat) => !chat.pinned),
  ];
}

class HistorySheet extends StatefulWidget {
  const HistorySheet({
    super.key,
    required this.sessions,
    required this.active,
    required this.rename,
    required this.remove,
    this.onChanged,
    this.onSelect,
    this.inline = false,
    this.generatingSessionIds = const {},
  });
  final List<ChatSession> sessions;
  final ChatSession active;
  final Future<void> Function(ChatSession session) rename, remove;
  final Future<void> Function(ChatSession session)? onChanged;
  final ValueChanged<ChatSession>? onSelect;
  final bool inline;
  final Set<String> generatingSessionIds;

  @override
  State<HistorySheet> createState() => HistorySheetState();
}

class HistorySheetState extends State<HistorySheet> {
  String _query = '';
  String? _notice;
  String? _optionsId, _exportOptionsId, _sharingId, _changingId;
  HistoryFilter _filter = HistoryFilter.chats;

  Future<void> _toggle(ChatSession session, VoidCallback action) async {
    if (_changingId != null) return;
    final changed = widget.onChanged;
    if (changed == null) return;
    final previous = (session.pinned, session.favorite, session.archived);
    setState(() {
      _changingId = session.id;
      _notice = null;
      action();
    });
    try {
      await changed(session);
    } catch (_) {
      session.pinned = previous.$1;
      session.favorite = previous.$2;
      session.archived = previous.$3;
      if (mounted) setState(() => _notice = '无法保存对话');
    } finally {
      if (mounted) setState(() => _changingId = null);
    }
  }

  Future<void> _export(ChatSession session, ChatExportFormat format) async {
    if (_sharingId != null) return;
    // Snapshot while the tapped conversation and anchor are still current.
    final source = ChatExportSnapshot.fromSession(session);
    final scheme = prism.Theme.of(context).colorScheme;
    final textStyle = prism.AppTextStyle.body.of(context);
    final box = context.findRenderObject() as RenderBox?;
    final anchor = box != null && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    setState(() {
      _sharingId = session.id;
      _notice = null;
    });
    try {
      final parts = await source.build(
        format,
        ChatExportTheme(
          surface: scheme.surface,
          onSurface: scheme.onSurface,
          muted: scheme.onSurfaceVariant,
          accent: scheme.primary,
          fontFamily: textStyle.fontFamily,
          fontFamilyFallback: textStyle.fontFamilyFallback,
        ),
      );
      if (!mounted) return;
      if (format != ChatExportFormat.image) {
        final file = parts.single;
        final saved = await FilePicker.platform.saveFile(
          dialogTitle: '导出对话',
          fileName: file.name,
          type: FileType.custom,
          allowedExtensions: [format.extension],
          bytes: file.bytes,
        );
        if (mounted && saved != null) setState(() => _notice = '已导出');
        return;
      }
      await SharePlus.instance.share(
        ShareParams(
          files: [
            for (final part in parts)
              XFile.fromData(
                part.bytes,
                mimeType: part.mimeType,
                name: part.name,
              ),
          ],
          fileNameOverrides: [for (final part in parts) part.name],
          sharePositionOrigin: anchor,
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _notice = '无法导出此对话');
    } finally {
      if (mounted) setState(() => _sharingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final entries = visibleHistory(widget.sessions, _filter, _query);
    return Column(
      mainAxisSize: widget.inline ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (!widget.inline && prism.ScaffoldSurface.of(context).hasDragHandle)
          const prism.SheetDragHandle(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '对话历史',
                  style: prism.AppTextStyle.title2.of(context),
                ),
              ),
              if (!widget.inline)
                prism.IconButton(
                  tooltip: '关闭',
                  icon: const GlyphIcon(Glyphs.close),
                  onPressed: () => Navigator.pop(context),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: prism.SearchField(
            hintText: '搜索对话',
            onChanged: (query) => setState(() => _query = query),
          ),
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: prism.SegmentedControl<HistoryFilter>(
            segments: const [
              (HistoryFilter.chats, '全部'),
              (HistoryFilter.favorites, '收藏'),
              (HistoryFilter.archive, '归档'),
            ],
            value: _filter,
            onChanged: (filter) => setState(() {
              _filter = filter;
              _optionsId = null;
            }),
          ),
        ),
        if (_notice case final notice?)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(notice, style: prism.AppTextStyle.footnote.of(context)),
          ),
        if (entries.isEmpty)
          const Padding(padding: EdgeInsets.all(20), child: Text('没有匹配的对话')),
        Flexible(
          fit: widget.inline ? FlexFit.tight : FlexFit.loose,
          child: prism.PrismListView(
            shrinkWrap: !widget.inline,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
            itemCount: entries.length,
            itemBuilder: (_, index) {
              final session = entries[index];
              final selected = session.id == widget.active.id;
              return Column(
                key: ValueKey(session.id),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: prism.PressSurface(
                          fill: selected
                              ? scheme.primary.withValues(alpha: .12)
                              : prism.Colors.transparent,
                          shape: prism.AppShape.md,
                          selected: selected,
                          onPressed: () {
                            final select = widget.onSelect;
                            if (select != null) {
                              select(session);
                            } else {
                              Navigator.pop(context, session);
                            }
                          },
                          child: prism.ListRow(
                            title: Row(
                              children: [
                                if (session.pinned) ...[
                                  GlyphIcon(
                                    _HistoryGlyphs.pin,
                                    size: 16,
                                    color: scheme.primary,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                if (session.favorite) ...[
                                  GlyphIcon(
                                    _HistoryGlyphs.star,
                                    size: 16,
                                    color: scheme.primary,
                                  ),
                                  const SizedBox(width: 6),
                                ],
                                Expanded(
                                  child: Text(
                                    session.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (widget.generatingSessionIds.contains(
                                  session.id,
                                )) ...[
                                  const SizedBox(width: 6),
                                  const prism.ActivityIndicator(
                                    size: 16,
                                    semanticLabel: '正在生成',
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                      prism.IconButton(
                        tooltip: '对话选项',
                        icon: const GlyphIcon(ChatGlyphs.settings),
                        onPressed: () => setState(() {
                          _optionsId = _optionsId == session.id
                              ? null
                              : session.id;
                          _exportOptionsId = null;
                        }),
                      ),
                    ],
                  ),
                  if (_optionsId == session.id) _actions(context, session),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _actions(BuildContext context, ChatSession session) {
    final enabled = _changingId == null;
    final hasContent = session.messages.any(
      (m) => m.content.trim().isNotEmpty || m.attachments.isNotEmpty,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: prism.LiquidGlass(
        style: prism.LiquidGlassStyle.alert(
          prism.Theme.of(context).colorScheme,
        ),
        borderRadius: prism.AppRadius.lg,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Column(
            children: [
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 2,
                children: [
                  if (widget.onChanged != null) ...[
                    prism.TextButton(
                      onPressed: enabled
                          ? () => _toggle(
                              session,
                              () => session.pinned = !session.pinned,
                            )
                          : null,
                      child: Text(session.pinned ? '取消置顶' : '置顶'),
                    ),
                    prism.TextButton(
                      onPressed: enabled
                          ? () => _toggle(
                              session,
                              () => session.favorite = !session.favorite,
                            )
                          : null,
                      child: Text(session.favorite ? '取消收藏' : '收藏'),
                    ),
                    prism.TextButton(
                      onPressed: enabled
                          ? () => _toggle(
                              session,
                              () => session.archived = !session.archived,
                            )
                          : null,
                      child: Text(session.archived ? '取消归档' : '归档'),
                    ),
                  ],
                  prism.TextButton(
                    child: const Text('重命名'),
                    onPressed: enabled
                        ? () async {
                            await widget.rename(session);
                            if (mounted) setState(() => _optionsId = null);
                          }
                        : null,
                  ),
                  prism.TextButton(
                    child: const Text('导出'),
                    onPressed: hasContent && _sharingId == null
                        ? () => setState(
                            () => _exportOptionsId =
                                _exportOptionsId == session.id
                                ? null
                                : session.id,
                          )
                        : null,
                  ),
                  prism.TextButton(
                    child: const Text('删除'),
                    onPressed:
                        enabled &&
                            !widget.generatingSessionIds.contains(session.id)
                        ? () async {
                            await widget.remove(session);
                            if (mounted) setState(() => _optionsId = null);
                          }
                        : null,
                  ),
                ],
              ),
              if (_exportOptionsId == session.id)
                if (_sharingId == session.id)
                  const Padding(
                    padding: EdgeInsets.all(6),
                    child: prism.ActivityIndicator(
                      size: 19,
                      semanticLabel: '正在导出',
                    ),
                  )
                else
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 3,
                    children: [
                      for (final format in ChatExportFormat.values)
                        prism.TextButton(
                          onPressed: _sharingId == null
                              ? () => _export(session, format)
                              : null,
                          child: Text(format.title),
                        ),
                    ],
                  ),
            ],
          ),
        ),
      ),
    );
  }
}

abstract final class _HistoryGlyphs {
  static const pin = Glyph([
    GlyphPath(
      'M9 4 H15 M10 4 V9 L7 12 V13 H17 V12 L14 9 V4 M12 13 V20',
      role: GlyphRole.line,
    ),
  ]);
  static const star = Glyph([
    GlyphPath(
      'M12 3 L14.6 8.4 L20.5 9.2 L16.2 13.3 L17.3 19.3 L12 16.5 L6.7 19.3 L7.8 13.3 L3.5 9.2 L9.4 8.4 Z',
      role: GlyphRole.line,
    ),
  ]);
}

class TextDialog extends StatefulWidget {
  const TextDialog({
    required this.title,
    required this.initial,
    required this.lines,
  });
  final String title, initial;
  final int lines;
  @override
  State<TextDialog> createState() => TextDialogState();
}

class TextDialogState extends State<TextDialog> {
  late final _controller = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _controller.text.trim();
    if (value.isNotEmpty) Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) => _DialogContent(
    title: widget.title,
    children: [
      prism.TextField(
        controller: _controller,
        autofocus: true,
        maxLines: widget.lines,
        onSubmitted: (_) => _submit(),
      ),
      const SizedBox(height: 10),
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          prism.TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          prism.FilledButton(onPressed: _submit, child: const Text('确定')),
        ],
      ),
    ],
  );
}

class ConfirmDelete extends StatelessWidget {
  const ConfirmDelete();
  @override
  Widget build(BuildContext context) => _DialogContent(
    title: '删除这条对话？',
    children: [
      Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          prism.TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          prism.FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    ],
  );
}

class _DialogContent extends StatelessWidget {
  const _DialogContent({required this.title, required this.children});
  final String title;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(18),
      child: SizedBox(
        width: 360,
        child: prism.LiquidGlass(
          style: prism.LiquidGlassStyle.alert(
            prism.Theme.of(context).colorScheme,
          ),
          borderRadius: prism.AppRadius.xl,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  title,
                  style: prism.AppTextStyle.headline.of(
                    context,
                    emphasized: true,
                  ),
                ),
                const SizedBox(height: 12),
                ...children,
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
