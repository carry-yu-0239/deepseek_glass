import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:prism_ui/icons/icons.dart';
import 'package:share_plus/share_plus.dart';

import '../models/chat_message.dart';
import '../models/content_anchor.dart';
import '../models/history_mutation.dart';
import 'chat_export_sheet.dart';
import '../services/chat_export.dart';
import '../ui/prism_motion.dart';
import '../ui/adaptive_pair.dart';
import '../ui/glass_controls.dart';

enum HistoryFilter { chats, favorites, archive }

enum HistoryDateGroup {
  pinned('置顶'),
  today('今天'),
  yesterday('昨天'),
  recent('近 7 天'),
  earlier('更早');

  const HistoryDateGroup(this.label);
  final String label;
}

typedef HistoryGroup = ({HistoryDateGroup group, List<ChatSession> chats});

/// Keeps an index local to the history view. Empty searches never normalize
/// message bodies; later queries reuse lowercase text unless that message was
/// edited or received more streaming text.
class HistoryIndex {
  final _messageText = Expando<({String raw, String normalized})>();
  final _results = <(HistoryFilter, String), List<ChatSession>>{};
  final _presentations = Expando<({Object signature, String preview})>();
  var _sessions = <ChatSession>[];
  var _revisions = <Object>[];
  (HistoryFilter, String, int)? _sectionKey;
  var _sections = <HistoryGroup>[];

  void update(List<ChatSession> sessions) {
    // Chat history edits create new branches. For a live transcript, only the
    // last message can change in-place; appends/replacements change this stamp.
    final stamps = [
      for (final session in sessions)
        (
          session,
          session.name,
          session.pinned,
          session.favorite,
          session.archived,
          session.messages.length,
          session.messages.firstOrNull,
          session.messages.lastOrNull,
          session.messages.lastOrNull?.content,
        ),
    ];
    if (stamps.length == _revisions.length &&
        Iterable<int>.generate(
          stamps.length,
        ).every((i) => stamps[i] == _revisions[i])) {
      return;
    }
    _sessions = List.of(sessions);
    _revisions = stamps;
    _results.clear();
    _sectionKey = null;
  }

  List<ChatSession> matches(HistoryFilter filter, String search) {
    final query = search.trim().toLowerCase();
    final key = (filter, query);
    final cached = _results.remove(key);
    if (cached != null) {
      _results[key] = cached;
      return cached;
    }
    final included = _sessions.where((session) {
      final visible = switch (filter) {
        HistoryFilter.chats => !session.archived,
        HistoryFilter.favorites => session.favorite && !session.archived,
        HistoryFilter.archive => session.archived,
      };
      if (!visible) return false;
      return query.isEmpty ||
          session.title.toLowerCase().contains(query) ||
          session.messages.any(
            (message) =>
                _normalized(message).contains(query) ||
                message.attachments.any(
                  (name) => name.toLowerCase().contains(query),
                ),
          );
    });
    final pinned = <ChatSession>[], other = <ChatSession>[];
    for (final session in included) {
      (session.pinned ? pinned : other).add(session);
    }
    final result = List<ChatSession>.unmodifiable([...pinned, ...other]);
    // Bound retained result lists even when typing many distinct queries.
    if (_results.length >= 8) _results.remove(_results.keys.first);
    return _results[key] = result;
  }

  String _normalized(ChatMessage message) {
    final content = message.content;
    final cached = _messageText[message];
    if (cached != null && cached.raw == content) return cached.normalized;
    final normalized = content.toLowerCase();
    _messageText[message] = (raw: content, normalized: normalized);
    return normalized;
  }

  String preview(ChatSession session) {
    final last = session.messages.lastOrNull;
    final stamp = (session.messages.length, last, last?.content);
    final cached = _presentations[session];
    if (cached != null && cached.signature == stamp) return cached.preview;
    var result = '';
    for (final message in session.messages.reversed) {
      final raw = message.content.trimLeft();
      if (raw.isNotEmpty) {
        result = String.fromCharCodes(
          raw.runes.take(180),
        ).replaceAll(_spacing, ' ').trim();
        break;
      }
      if (message.attachments.isNotEmpty) {
        result = '附件 · ${message.attachments.first}';
        break;
      }
    }
    _presentations[session] = (signature: stamp, preview: result);
    return result;
  }

  List<HistoryGroup> sections(
    HistoryFilter filter,
    String search,
    DateTime now,
  ) {
    final query = search.trim().toLowerCase();
    final key = (filter, query, _day(now).millisecondsSinceEpoch);
    if (_sectionKey == key) return _sections;
    final buckets = <HistoryDateGroup, List<ChatSession>>{};
    for (final session in matches(filter, query)) {
      final date = session.messages.lastOrNull?.createdAt;
      final elapsed = date == null ? 0 : _daysBetween(now, date);
      final group = session.pinned
          ? HistoryDateGroup.pinned
          : switch (elapsed) {
              <= 0 => HistoryDateGroup.today,
              1 => HistoryDateGroup.yesterday,
              <= 6 => HistoryDateGroup.recent,
              _ => HistoryDateGroup.earlier,
            };
      (buckets[group] ??= []).add(session);
    }
    List<ChatSession> newestFirst(List<ChatSession> chats) {
      final ordered = chats.indexed.toList();
      ordered.sort((a, b) {
        final aTime = a.$2.messages.lastOrNull?.createdAt;
        final bTime = b.$2.messages.lastOrNull?.createdAt;
        final order = switch ((aTime, bTime)) {
          (null, null) => 0,
          (null, _) => -1,
          (_, null) => 1,
          (final a?, final b?) => b.compareTo(a),
        };
        return order == 0 ? a.$1.compareTo(b.$1) : order;
      });
      return List.unmodifiable(ordered.map((entry) => entry.$2));
    }

    _sectionKey = key;
    return _sections = List.unmodifiable([
      for (final group in HistoryDateGroup.values)
        if (buckets[group] case final chats?)
          (group: group, chats: newestFirst(chats)),
    ]);
  }

  static final _spacing = RegExp(r'\s+');

  static DateTime _day(DateTime time) {
    final local = time.toLocal();
    return DateTime.utc(local.year, local.month, local.day);
  }

  static int _daysBetween(DateTime now, DateTime date) =>
      _day(now).difference(_day(date)).inDays;
}

List<ChatSession> visibleHistory(
  List<ChatSession> sessions,
  HistoryFilter filter,
  String search,
) => (HistoryIndex()..update(sessions)).matches(filter, search);

class HistorySheet extends StatefulWidget {
  const HistorySheet({
    super.key,
    required this.sessions,
    required this.active,
    required this.rename,
    required this.remove,
    this.onChanged,
    this.onSelect,
    this.onSearchSelect,
    this.captureExport,
    this.captureImages,
    this.inline = false,
    this.readOnly = false,
    this.showHeading = true,
    this.generatingSessionIds = const {},
  });
  final List<ChatSession> sessions;
  final ChatSession active;
  final Future<void> Function(ChatSession session) rename, remove;
  final Future<void> Function(ChatSession session, HistoryMutation change)?
  onChanged;
  final ValueChanged<ChatSession>? onSelect;
  final void Function(ChatSession, String, HistoryHit)? onSearchSelect;
  final Future<ChatExportSnapshot?> Function(ChatSession)? captureExport;
  final Future<ChatExportImages> Function(ChatSession, ChatExportSnapshot)?
  captureImages;
  final bool inline, showHeading, readOnly;
  final Set<String> generatingSessionIds;

  @override
  State<HistorySheet> createState() => HistorySheetState();
}

class HistorySheetState extends State<HistorySheet> {
  final _index = HistoryIndex();
  static const _rowMenuLane = 52.0;
  List<HistoryGroup>? _lastSections;
  var _rows = <Object>[];
  static const _searchDelay = Duration(milliseconds: 220);
  String _query = '';
  Timer? _searchTimer;
  String? _notice;
  String? _sharingId, _changingId;
  HistoryFilter _filter = HistoryFilter.chats;

  @override
  void dispose() {
    _searchTimer?.cancel();
    super.dispose();
  }

  void _search(String input) {
    _searchTimer?.cancel();
    final query = input.trim();
    if (query.isEmpty) {
      // Native clear should restore the list immediately.
      if (_query.isNotEmpty) setState(() => _query = '');
      return;
    }
    if (query == _query) return;
    _searchTimer = Timer(_searchDelay, () {
      if (mounted) setState(() => _query = query);
    });
  }

  static String _timeLabel(DateTime now, DateTime value) {
    final date = value.toLocal();
    final current = now.toLocal();
    if (HistoryIndex._daysBetween(now, date) == 0) {
      final hour = date.hour.toString().padLeft(2, '0');
      final minute = date.minute.toString().padLeft(2, '0');
      return '$hour:$minute';
    }
    if (date.year == current.year) return '${date.month}月${date.day}日';
    return '${date.year}/${date.month}/${date.day}';
  }

  Future<void> _toggle(ChatSession session, HistoryMutation change) async {
    if (_changingId != null) return;
    final changed = widget.onChanged;
    if (changed == null) return;
    setState(() {
      _changingId = session.id;
      _notice = null;
    });
    try {
      await changed(session, change);
    } catch (_) {
      if (mounted) setState(() => _notice = '无法保存对话');
    } finally {
      if (mounted) setState(() => _changingId = null);
    }
  }

  Future<void> _export(ChatSession session, ChatExportFormat format) async {
    final capture = widget.captureExport;
    if (_sharingId != null || capture == null) return;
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
      final source = await capture(session);
      if (!mounted) return;
      if (source == null || source.turns.isEmpty) {
        setState(() => _notice = '没有可导出的消息');
        return;
      }
      final selection = await prism.showFormSheet<ChatExportSelection>(
        context: context,
        builder: (_) => ChatExportSheet(
          source: source,
          format: format,
          loadImages: widget.captureImages == null
              ? null
              : (picked) => widget.captureImages!(session, picked),
        ),
      );
      if (!mounted || selection == null) return;
      final selected = source.select(selection.origins);
      final current = (await capture(session))?.select(selection.origins);
      if (!mounted) return;
      if (current == null || !selected.sameContent(current)) {
        setState(() => _notice = '消息或权限已变化，请重新预览');
        return;
      }
      final parts = await current.build(
        format,
        ChatExportTheme(
          surface: scheme.surface,
          onSurface: scheme.onSurface,
          muted: scheme.onSurfaceVariant,
          accent: scheme.primary,
          fontFamily: textStyle.fontFamily,
          fontFamilyFallback: textStyle.fontFamilyFallback,
        ),
        images: selection.images,
      );
      if (!mounted) return;
      final checked = (await capture(session))?.select(selection.origins);
      if (!mounted) return;
      if (checked == null || !selected.sameContent(checked)) {
        setState(() => _notice = '消息或权限已变化，请重新预览');
        return;
      }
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
    final now = DateTime.now();
    _index.update(widget.sessions);
    final sections = _index.sections(_filter, _query, now);
    if (!identical(_lastSections, sections)) {
      _lastSections = sections;
      _rows = [
        for (final section in sections) ...[section.group, ...section.chats],
      ];
    }
    final entries = _rows;
    final pattern = _query.trim().isEmpty
        ? null
        : RegExp(RegExp.escape(_query.trim()), caseSensitive: false);
    return Column(
      mainAxisSize: widget.inline ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (!widget.inline && prism.ScaffoldSurface.of(context).hasDragHandle)
          const prism.SheetDragHandle(),
        if (widget.showHeading)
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
                  ElasticControl(
                    child: prism.IconButton(
                      tooltip: '关闭',
                      icon: const GlyphIcon(Glyphs.close),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ),
              ],
            ),
          )
        else
          const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: AdaptivePair(
            first: prism.SearchField(hintText: '搜索对话', onChanged: _search),
            second: prism.SegmentedControl<HistoryFilter>(
              segments: const [
                (HistoryFilter.chats, '全部'),
                (HistoryFilter.favorites, '收藏'),
                (HistoryFilter.archive, '归档'),
              ],
              value: _filter,
              onChanged: (filter) => setState(() {
                _filter = filter;
              }),
            ),
          ),
        ),
        if (_notice case final notice?)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(notice, style: prism.AppTextStyle.footnote.of(context)),
          ),

        Flexible(
          fit: widget.inline ? FlexFit.tight : FlexFit.loose,
          child: prism.PrismListView(
            shrinkWrap: !widget.inline && entries.length <= 8,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
            itemCount: entries.isEmpty ? 1 : entries.length,
            itemBuilder: (_, index) {
              if (entries.isEmpty)
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 32),
                  child: Center(
                    child: Text(
                      '没有匹配的对话',
                      style: prism.AppTextStyle.subheadline
                          .of(context)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                );
              final entry = entries[index];
              if (entry is HistoryDateGroup) {
                return Padding(
                  key: ValueKey(entry),
                  padding: const EdgeInsets.fromLTRB(12, 9, 12, 5),
                  child: Semantics(
                    header: true,
                    child: Text(
                      entry.label,
                      style: prism.AppTextStyle.caption1
                          .of(context, emphasized: true)
                          .copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                );
              }
              final session = entry as ChatSession;
              final selected = session.id == widget.active.id;
              HistoryHit? hit;
              if (pattern != null) {
                for (final message in session.messages.reversed) {
                  hit = HistoryHit.inMessage(
                    message,
                    pattern,
                    limit: 1,
                  ).firstOrNull;
                  if (hit != null) break;
                }
              }
              final preview = pattern == null ? _index.preview(session) : '';
              final matched = hit;
              final timestamp = session.messages.lastOrNull?.createdAt;
              final generating = widget.generatingSessionIds.contains(
                session.id,
              );
              final row = prism.PressSurface(
                key: ValueKey(('history-row', session.id)),
                fill: selected
                    ? scheme.primary.withValues(alpha: .12)
                    : prism.Colors.transparent,
                shape: prism.AppShape.md,
                selected: selected,
                onPressed: () {
                  if (widget.onSearchSelect case final open?
                      when matched != null) {
                    open(session, _query, matched);
                    return;
                  }
                  final select = widget.onSelect;
                  if (select != null) {
                    select(session);
                  } else {
                    Navigator.pop(context, session);
                  }
                },
                child: prism.ListRow(
                  padding: const EdgeInsetsDirectional.only(
                    start: 10,
                    top: 5,
                    bottom: 5,
                    end: _rowMenuLane + 6,
                  ),
                  horizontalTitleGap: 8,
                  title: Row(
                    children: [
                      if (session.pinned) ...[
                        GlyphIcon(
                          _HistoryGlyphs.pin,
                          size: 15,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 5),
                      ],
                      if (session.favorite) ...[
                        GlyphIcon(
                          _HistoryGlyphs.star,
                          size: 15,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 5),
                      ],
                      Expanded(
                        child: Text(
                          session.title,
                          style: prism.AppTextStyle.headline.of(
                            context,
                            emphasized: true,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (generating) ...[
                        const SizedBox(width: 6),
                        const prism.ActivityIndicator(
                          size: 16,
                          semanticLabel: '正在生成',
                        ),
                      ],
                    ],
                  ),
                  subtitle:
                      timestamp == null && preview.isEmpty && matched == null
                      ? null
                      : Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (timestamp != null) ...[
                                Text(
                                  _timeLabel(now, timestamp),
                                  style: prism.AppTextStyle.caption1
                                      .of(context)
                                      .copyWith(color: scheme.onSurfaceVariant),
                                ),
                                const SizedBox(width: 8),
                              ],
                              Expanded(
                                child: matched != null
                                    ? Text.rich(
                                        key: ValueKey((
                                          'history-hit',
                                          session.id,
                                        )),
                                        TextSpan(
                                          children: [
                                            TextSpan(text: matched.leading),
                                            TextSpan(
                                              text: matched.match,
                                              style: TextStyle(
                                                color: scheme.primary,
                                                backgroundColor: scheme.primary
                                                    .withValues(alpha: .14),
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                            TextSpan(text: matched.trailing),
                                          ],
                                        ),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      )
                                    : Text(
                                        preview,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                              ),
                            ],
                          ),
                        ),
                ),
              );
              return Padding(
                key: ValueKey(session.id),
                padding: const EdgeInsets.only(bottom: 3),
                child: Stack(
                  fit: StackFit.passthrough,
                  children: [
                    ElasticControl(
                      // Keep the pressed row mounted across selection updates
                      // so Prism's release spring can finish. The pane fills
                      // the whole row, behind the separate menu target.
                      child: Stack(
                        fit: StackFit.passthrough,
                        children: [
                          if (selected)
                            Positioned.fill(
                              child: IgnorePointer(
                                key: ValueKey((
                                  'history-selection',
                                  session.id,
                                )),
                                child: prism.LiquidGlass(
                                  style: prism.LiquidGlassStyle.regular(scheme),
                                  borderRadius: prism.AppRadius.md,
                                  child: const SizedBox.expand(),
                                ),
                              ),
                            ),
                          row,
                        ],
                      ),
                    ),
                    PositionedDirectional(
                      top: 0,
                      bottom: 0,
                      end: 2,
                      width: _rowMenuLane,
                      child: Center(
                        child: _sharingId == session.id
                            ? const prism.ActivityIndicator(
                                size: 19,
                                semanticLabel: '正在导出',
                              )
                            : GlassActionMenu(
                                buttonKey: ValueKey(
                                  'chat-options-${session.id}',
                                ),
                                tooltip: '对话选项',
                                quiet: true,
                                items: _actions(session),
                              ),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  List<prism.PopupMenuItem> _actions(ChatSession session) {
    final enabled = _changingId == null;
    final hasContent = session.messages.any(
      (m) => m.content.trim().isNotEmpty || m.attachments.isNotEmpty,
    );
    return [
      if (widget.onChanged != null) ...[
        prism.PopupMenuItem(
          label: session.pinned ? '取消置顶' : '置顶',
          glyph: _HistoryGlyphs.pin,
          onPressed: enabled
              ? () => _toggle(session, HistoryMutation.pin(!session.pinned))
              : null,
        ),
        prism.PopupMenuItem(
          label: session.favorite ? '取消收藏' : '收藏',
          glyph: _HistoryGlyphs.star,
          onPressed: enabled
              ? () => _toggle(
                  session,
                  HistoryMutation.favorite(!session.favorite),
                )
              : null,
        ),
        prism.PopupMenuItem(
          label: session.archived ? '取消归档' : '归档',
          glyph: session.archived
              ? _HistoryGlyphs.restore
              : _HistoryGlyphs.archive,
          onPressed: enabled
              ? () =>
                    _toggle(session, HistoryMutation.archive(!session.archived))
              : null,
        ),
      ],
      if (!widget.readOnly)
        prism.PopupMenuItem(
          label: '重命名',
          glyph: ChatGlyphs.edit,
          onPressed: enabled
              ? () async {
                  await widget.rename(session);
                  if (mounted) setState(() {});
                }
              : null,
        ),
      prism.PopupMenuItem(
        label: '导出',
        glyph: _HistoryGlyphs.export,
        subItems:
            hasContent && _sharingId == null && widget.captureExport != null
            ? [
                for (final format in ChatExportFormat.values)
                  prism.PopupMenuItem(
                    label: format.title,
                    glyph: switch (format) {
                      ChatExportFormat.markdown => _HistoryGlyphs.markdown,
                      ChatExportFormat.pdf => _HistoryGlyphs.document,
                      ChatExportFormat.data => _HistoryGlyphs.data,
                      ChatExportFormat.image => _HistoryGlyphs.image,
                    },
                    onPressed: () => _export(session, format),
                  ),
              ]
            : const [],
      ),
      if (!widget.readOnly)
        prism.PopupMenuItem(
          label: '删除',
          glyph: _HistoryGlyphs.remove,
          danger: true,
          section: const prism.PopupMenuSection(),
          onPressed:
              enabled && !widget.generatingSessionIds.contains(session.id)
              ? () async {
                  await widget.remove(session);
                  if (mounted) setState(() {});
                }
              : null,
        ),
    ];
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
  static const archive = Glyph([
    GlyphPath(
      'M5 5 H19 Q20 5 20 6 V8 Q20 9 19 9 H5 Q4 9 4 8 V6 Q4 5 5 5 Z '
      'M6 9 V18 Q6 19 7 19 H17 Q18 19 18 18 V9 M10 12 H14',
      role: GlyphRole.line,
    ),
  ]);
  static const restore = Glyph([
    GlyphPath(
      'M5 12 V18 Q5 19 6 19 H18 Q19 19 19 18 V12 M5 12 H8 M16 12 H19 '
      'M12 16 V11 Q12 8 9 8 H5 M8 5 L5 8 L8 11',
      role: GlyphRole.line,
    ),
  ]);
  static const export = Glyph([
    GlyphPath(
      'M12 14 V4 M8 8 L12 4 L16 8 M7 11 H6 Q5 11 5 12 V18 Q5 19 6 19 '
      'H18 Q19 19 19 18 V12 Q19 11 18 11 H17',
      role: GlyphRole.line,
    ),
  ]);
  static const remove = Glyph([
    GlyphPath(
      'M4 7 H20 M9 7 V4 H15 V7 M6 7 L7 19 Q7.2 20 8.2 20 H15.8 '
      'Q16.8 20 17 19 L18 7 M10 11 V16 M14 11 V16',
      role: GlyphRole.line,
    ),
  ]);
  static const markdown = Glyph([
    GlyphPath(
      'M5 6 H19 Q20 6 20 7 V17 Q20 18 19 18 H5 Q4 18 4 17 V7 Q4 6 5 6 Z '
      'M7 15 V9 L10 12.5 L13 9 V15 M16.5 10 V15 M15 13.5 L16.5 15 L18 13.5',
      role: GlyphRole.line,
    ),
  ]);
  static const document = Glyph([
    GlyphPath(
      'M7 4 H13 L18 9 V19 Q18 20 17 20 H7 Q6 20 6 19 V5 Q6 4 7 4 Z '
      'M13 4 V9 H18 M9 13 H15 M9 16 H14',
      role: GlyphRole.line,
    ),
  ]);
  static const data = Glyph([
    GlyphPath(
      'M9 5 H8 Q6 5 6 7 V10 Q6 12 4 12 Q6 12 6 14 V17 Q6 19 8 19 H9 '
      'M15 5 H16 Q18 5 18 7 V10 Q18 12 20 12 Q18 12 18 14 V17 Q18 19 16 19 H15 '
      'M10.5 12 H13.5',
      role: GlyphRole.line,
    ),
  ]);
  static const image = Glyph([
    GlyphPath(
      'M6 5 H18 Q19 5 19 6 V18 Q19 19 18 19 H6 Q5 19 5 18 V6 Q5 5 6 5 Z '
      'M5 16 L9.5 12 L12 14 L15.5 10.5 L19 14',
      role: GlyphRole.line,
    ),
    GlyphCircle(9, 8.5, 1, solid: true),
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
          ElasticControl(
            child: prism.TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
          ),
          ElasticControl(
            child: prism.FilledButton(
              onPressed: _submit,
              child: const Text('确定'),
            ),
          ),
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
          ElasticControl(
            child: prism.TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
          ),
          ElasticControl(
            child: prism.FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('删除'),
            ),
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

class ConversationSearchSheet extends StatefulWidget {
  const ConversationSearchSheet({super.key, required this.session});
  final ChatSession session;

  @override
  State<ConversationSearchSheet> createState() =>
      _ConversationSearchSheetState();
}

class _ConversationSearchSheetState extends State<ConversationSearchSheet> {
  Timer? _queryTimer;
  String _query = '';
  List<HistoryHit> _hits = const [];
  bool _working = false;

  void _search(String value) {
    _queryTimer?.cancel();
    final next = value.trim();
    setState(() {
      _working = next.isNotEmpty;
      if (!_working) {
        _query = '';
        _hits = const [];
      }
    });
    if (next.isEmpty) return;
    _queryTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      setState(() {
        _query = next;
        _hits = HistoryHit.inSession(widget.session, next);
        _working = false;
      });
    });
  }

  @override
  void dispose() {
    _queryTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final height = (MediaQuery.sizeOf(context).height * .69)
        .clamp(180, 560)
        .toDouble();
    return SizedBox(
      height: height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            child: Text('在对话中搜索', style: prism.AppTextStyle.title2.of(context)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 15),
            child: prism.SearchField(hintText: '查找消息或附件', onChanged: _search),
          ),
          const SizedBox(height: 8),
          if (_working)
            const Center(child: prism.ActivityIndicator(size: 17))
          else if (_query.isNotEmpty && _hits.isEmpty)
            const Padding(padding: EdgeInsets.all(16), child: Text('没有匹配的消息'))
          else
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: _hits.length,
                itemBuilder: (context, index) {
                  final hit = _hits[index];
                  return prism.PressSurface(
                    fill: prism.Colors.transparent,
                    shape: prism.AppShape.md,
                    onPressed: () => Navigator.pop(context, (_query, hit)),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 12,
                      ),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(text: hit.leading),
                            TextSpan(
                              text: hit.match,
                              style: TextStyle(
                                color: scheme.primary,
                                backgroundColor: scheme.primary.withValues(
                                  alpha: .13,
                                ),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            TextSpan(text: hit.trailing),
                          ],
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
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
