import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/classroom.dart' show ClassroomPhase;
import '../models/draft_snapshot.dart';
import '../ui/glass_chip.dart';
import '../ui/glass_controls.dart';
import '../ui/glass_segments.dart';
import '../ui/prism_motion.dart';

export '../models/classroom.dart' show ClassroomPhase;

class ClassroomSnippet {
  const ClassroomSnippet({
    required this.id,
    required this.at,
    required this.text,
    this.displayLabel,
    this.approximateTime = false,
  });

  final String id, text;
  final DateTime at;
  final String? displayLabel;
  final bool approximateTime;
}

class ClassroomFile {
  const ClassroomFile({
    required this.id,
    required this.title,
    this.detail,
    this.snippets = const [],
  });

  final String id, title;
  final String? detail;
  final List<ClassroomSnippet> snippets;
}

typedef ClassroomQuote = DraftClassroomQuote;

class ClassroomViewState {
  const ClassroomViewState({
    this.phase = ClassroomPhase.idle,
    this.snippets = const [],
    this.files = const [],
    this.error,
    this.pendingCount = 0,
    this.modeEnabled = true,
    this.ended = false,
    this.title,
    this.gapCount = 0,
    this.canStart = true,
    this.canEditFiles = true,
    this.pinnedEvidence = false,
    this.canJoinLive = false,
    this.latestReadyAt,
    this.storageBytes,
    this.storageCapBytes,
  });

  final ClassroomPhase phase;
  final List<ClassroomSnippet> snippets;
  final List<ClassroomFile> files;
  final String? error;
  final int pendingCount, gapCount;
  final DateTime? latestReadyAt;
  final int? storageBytes, storageCapBytes;
  final String? title;
  final bool ended,
      canStart,
      canEditFiles,
      modeEnabled,
      pinnedEvidence,
      canJoinLive;
}

typedef ClassroomIndexEntry = ({String label, ClassroomSnippet source});

String _localClock(DateTime instant) {
  final local = instant.toLocal();
  return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
}

/// Local-only index. Time entries point to recorded snippets, and terms
/// are literal tokens occurring in the available transcript or documents.
List<ClassroomIndexEntry> classroomIndex(
  ClassroomViewState state, {
  bool terms = false,
  String query = '',
}) {
  final all = [
    ...state.snippets,
    for (final file in state.files) ...file.snippets,
  ];
  final target = query.trim().toLowerCase();
  if (target.isNotEmpty) {
    return [
      for (final snippet
          in all
              .where(
                (item) =>
                    item.text.toLowerCase().contains(target) ||
                    item.id.toLowerCase().contains(target) ||
                    (item.displayLabel?.toLowerCase().contains(target) ??
                        false) ||
                    (item.id.startsWith('C') && _localClock(item.at) == target),
              )
              .take(100))
        (
          label:
              snippet.displayLabel ??
              '${snippet.approximateTime ? '约 ' : ''}${_localClock(snippet.at)}',
          source: snippet,
        ),
    ];
  }
  if (!terms) {
    final starts = <int, ClassroomSnippet>{};
    for (final item in state.snippets) {
      final bucket =
          item.at.millisecondsSinceEpoch ~/
          const Duration(minutes: 5).inMilliseconds;
      final previous = starts[bucket];
      if (previous == null || item.at.isBefore(previous.at))
        starts[bucket] = item;
    }
    return [
      for (final key in starts.keys.toList()..sort())
        (
          label:
              '${starts[key]!.approximateTime ? '约 ' : ''}${_localClock(starts[key]!.at)}',
          source: starts[key]!,
        ),
      for (final file in state.files)
        if (file.snippets.isNotEmpty)
          (label: file.title, source: file.snippets.first),
    ];
  }
  final tokens = <String, (String, ClassroomSnippet, int)>{};
  final termPattern = RegExp(
    r'[A-Za-z][A-Za-z0-9_+-]{1,30}|[「“《]([^」”》\n]{2,14})[」”》]',
  );
  for (final snippet in all) {
    final seen = <String>{};
    final scan = snippet.text.length > 4000
        ? snippet.text.substring(0, 4000)
        : snippet.text;
    for (final match in termPattern.allMatches(scan)) {
      final label = match.group(1) ?? match[0]!;
      final key = label.toLowerCase();
      if (const {
            'the',
            'and',
            'for',
            'you',
            'with',
            'that',
            'this',
            'is',
            'of',
            'to',
            'in',
          }.contains(key) ||
          !seen.add(key) ||
          tokens.length >= 1600 && !tokens.containsKey(key))
        continue;
      final previous = tokens[key];
      tokens[key] = (
        previous?.$1 ?? label,
        previous?.$2 ?? snippet,
        (previous?.$3 ?? 0) + 1,
      );
    }
  }
  final ordered = tokens.values.toList()
    ..sort(
      (a, b) => a.$3 != b.$3 ? b.$3.compareTo(a.$3) : a.$1.compareTo(b.$1),
    );
  return [
    for (final item in ordered.take(45)) (label: item.$1, source: item.$2),
  ];
}

class _ClassroomIndexSheet extends StatefulWidget {
  const _ClassroomIndexSheet(this.snapshot);
  final ClassroomViewState snapshot;
  @override
  State<_ClassroomIndexSheet> createState() => _ClassroomIndexSheetState();
}

class _ClassroomIndexSheetState extends State<_ClassroomIndexSheet> {
  bool _terms = false;
  String _query = '';
  Timer? _timer;
  late List<ClassroomIndexEntry> _items = classroomIndex(widget.snapshot);
  void _update({String? query, bool? terms}) {
    if (!mounted) return;
    setState(() {
      _query = query ?? _query;
      _terms = terms ?? _terms;
      _items = classroomIndex(widget.snapshot, terms: _terms, query: _query);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: (MediaQuery.sizeOf(context).height * .67)
        .clamp(180, 560)
        .toDouble(),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (prism.ScaffoldSurface.of(context).hasDragHandle)
          const Center(child: prism.SheetDragHandle()),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 7, 16, 10),
          child: Text(
            '搜索本课课件与转写',
            style: prism.AppTextStyle.title2.of(context),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 15),
          child: prism.SearchField(
            hintText: '搜索原文、时间或片段编号',
            onChanged: (query) {
              _timer?.cancel();
              _timer = Timer(
                const Duration(milliseconds: 220),
                () => _update(query: query),
              );
            },
          ),
        ),
        if (_query.trim().isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 6, 15, 5),
            child: GlassChoices<bool>(
              choices: const [(false, '目录'), (true, '术语')],
              value: _terms,
              onChanged: (value) => _update(terms: value),
            ),
          ),
        if (_items.isEmpty)
          const Padding(padding: EdgeInsets.all(16), child: Text('没有匹配的原文'))
        else
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 13),
              itemCount: _items.length,
              itemBuilder: (context, i) {
                final entry = _items[i];
                return prism.PressSurface(
                  key: ValueKey((
                    'classroom-nav',
                    entry.source.id,
                    entry.label,
                  )),
                  shape: prism.AppShape.md,
                  fill: prism.Colors.transparent,
                  padding: const EdgeInsets.all(10),
                  onPressed: () => Navigator.pop(context, entry.source.id),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.label,
                        style: prism.AppTextStyle.headline.of(context),
                      ),
                      Text(
                        entry.source.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
      ],
    ),
  );
}

typedef StudyOpen = void Function(ClassroomSnippet? snippet, String? selection);
Future<void> showClassroom(
  BuildContext context, {
  required ValueListenable<ClassroomViewState> state,
  required Future<void> Function() onStart,
  Future<void> Function()? onResumePending,
  Future<void> Function()? onEnter,
  Future<void> Function()? onJoinLive,
  required Future<void> Function() onStop,
  required Future<void> Function() onAddFiles,
  required Future<void> Function(String id) onRemoveFile,
  StudyOpen? onStudy,
  ValueChanged<ClassroomSnippet>? onRecent,
  required void Function(ClassroomQuote) onQuote,
  List<ClassroomQuote> initialQuotes = const [],
}) => prism.showFormSheet<void>(
  context: context,
  props: const prism.SheetProps(detents: [.87]),
  builder: (_) => ClassroomSheet(
    state: state,
    onStart: onStart,
    onResumePending: onResumePending,
    onEnter: onEnter,
    onJoinLive: onJoinLive,
    onStop: onStop,
    onAddFiles: onAddFiles,
    onRemoveFile: onRemoveFile,
    onStudy: onStudy,
    onRecent: onRecent,
    onQuote: onQuote,
    initialQuotes: initialQuotes,
  ),
);

class ClassroomSheet extends StatefulWidget {
  const ClassroomSheet({
    super.key,
    required this.state,
    required this.onStart,
    this.onResumePending,
    this.onEnter,
    this.onJoinLive,
    required this.onStop,
    required this.onAddFiles,
    required this.onRemoveFile,
    this.onStudy,
    this.onRecent,
    required this.onQuote,
    this.initialQuotes = const [],
  });

  final ValueListenable<ClassroomViewState> state;
  final Future<void> Function() onStart, onStop, onAddFiles;
  final Future<void> Function()? onResumePending, onEnter, onJoinLive;
  final Future<void> Function(String id) onRemoveFile;
  final StudyOpen? onStudy;
  final ValueChanged<ClassroomSnippet>? onRecent;
  final void Function(ClassroomQuote) onQuote;
  final List<ClassroomQuote> initialQuotes;

  @override
  State<ClassroomSheet> createState() => _ClassroomSheetState();
}

enum _ClassroomSection { transcript, files }

class _ClassroomSheetState extends State<ClassroomSheet> {
  late _ClassroomSection _section =
      widget.state.value.files.isNotEmpty &&
          widget.state.value.snippets.isEmpty &&
          widget.state.value.phase == ClassroomPhase.idle
      ? _ClassroomSection.files
      : _ClassroomSection.transcript;
  bool _recordPending = false, _filesPending = false;
  late final _quotes = widget.initialQuotes.toList();
  String? _actionError;
  String? _inspectedFileId;
  String? _focusSnippetId;

  Future<void> _openIndex(ClassroomViewState state) async {
    final id = await prism.showFormSheet<String>(
      context: context,
      builder: (_) => _ClassroomIndexSheet(state),
    );
    if (mounted && id != null) setState(() => _focusSnippetId = id);
  }

  Future<void> _perform(
    Future<void> Function() action, {
    required String error,
    bool files = false,
  }) async {
    if (files ? _filesPending : _recordPending) return;
    setState(() {
      if (files) {
        _filesPending = true;
      } else {
        _recordPending = true;
      }
      _actionError = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) setState(() => _actionError = error);
    } finally {
      if (mounted) {
        setState(() {
          if (files) {
            _filesPending = false;
          } else {
            _recordPending = false;
          }
        });
      }
    }
  }

  void _quote(ClassroomSnippet snippet, TextRange range) {
    if (_quotes.length >= ClassroomQuote.limit) return;
    late final ClassroomQuote quote;
    try {
      quote = ClassroomQuote.capture(
        snippetId: snippet.id,
        source: snippet.text,
        codeUnitStart: range.start,
        codeUnitEnd: range.end,
        at: snippet.at,
      );
    } on FormatException {
      return;
    }
    if (_quotes.any((existing) => existing.sameSelection(quote))) return;
    setState(() => _quotes.add(quote));
    widget.onQuote(quote);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final height = (MediaQuery.sizeOf(context).height * .86).clamp(
      260.0,
      720.0,
    );
    return SizedBox(
      height: height,
      child: ListenableBuilder(
        listenable: widget.state,
        builder: (context, _) {
          final state = widget.state.value;
          final inspected = state.files
              .where((f) => f.id == _inspectedFileId)
              .firstOrNull;
          final focusId = _focusSnippetId;
          final focus = focusId == null
              ? null
              : [
                  ...state.snippets,
                  for (final file in state.files) ...file.snippets,
                ].where((item) => item.id == focusId).firstOrNull;
          final active = state.phase == ClassroomPhase.recording;
          final intermediate =
              _recordPending ||
              state.phase == ClassroomPhase.starting ||
              state.phase == ClassroomPhase.stopping;
          final resumable = state.phase == ClassroomPhase.paused;
          final phaseLabel = state.ended
              ? "已下课 · 可补充课件"
              : switch (state.phase) {
                  ClassroomPhase.idle => state.modeEnabled ? '未录音' : '准备上课',
                  ClassroomPhase.starting => '正在启动',
                  ClassroomPhase.recording => '正在转写',
                  ClassroomPhase.paused => '已暂停',
                  ClassroomPhase.stopping => '正在停止',
                };
          final error = _actionError ?? state.error;
          return SafeArea(
            top: false,
            bottom: false,
            child: Column(
              children: [
                if (prism.ScaffoldSurface.of(context).hasDragHandle)
                  const Center(child: prism.SheetDragHandle()),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 11, 5),
                  child: Row(
                    children: [
                      if (inspected != null || focusId != null) ...[
                        GlassIconAction(
                          buttonKey: const ValueKey('classroom-inspector-back'),
                          tooltip: '返回课堂资料',
                          icon: const GlyphIcon(Glyphs.chevronBack),
                          onPressed: () => setState(() {
                            if (_focusSnippetId != null) {
                              _focusSnippetId = null;
                            } else {
                              _inspectedFileId = null;
                            }
                          }),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                          focusId != null
                              ? '原文 · $focusId'
                              : inspected?.title ?? state.title ?? '课堂',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: prism.AppTextStyle.title2.of(context),
                        ),
                      ),
                      if (active || state.phase == ClassroomPhase.stopping)
                        GlassChip(
                          key: const ValueKey('classroom-stop'),
                          label: '停止转写',
                          glass: prism.LiquidGlassStyle.pill(scheme),
                          onTap: intermediate
                              ? null
                              : () => _perform(() async {
                                  await widget.onStop();
                                  if (mounted)
                                    setState(
                                      () => _section =
                                          _ClassroomSection.transcript,
                                    );
                                }, error: '无法停止转写'),
                        ),
                      if (focusId == null &&
                          inspected == null &&
                          (state.snippets.isNotEmpty ||
                              state.files.any(
                                (file) => file.snippets.isNotEmpty,
                              )))
                        GlassIconAction(
                          buttonKey: const ValueKey('open-classroom-index'),
                          tooltip: '目录与术语',
                          icon: const GlyphIcon(ChatGlyphs.context),
                          onPressed: () => _openIndex(state),
                        ),
                      GlassIconAction(
                        buttonKey: const ValueKey('close-classroom'),
                        tooltip: '关闭',
                        icon: const GlyphIcon(Glyphs.close),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: CustomScrollView(
                    key: PageStorageKey(
                      focusId != null
                          ? 'classroom-focus-$focusId'
                          : inspected == null
                          ? 'classroom-${_section.name}'
                          : 'classroom-inspector-${inspected.id}',
                    ),
                    slivers: [
                      if (focusId != null) ...[
                        if (focus == null)
                          const SliverToBoxAdapter(
                            child: _EmptyCaption(text: '来源已移除'),
                          )
                        else
                          _snippetList(
                            [focus],
                            newestFirst: false,
                            canQuote: state.modeEnabled,
                          ),
                      ] else if (inspected != null) ...[
                        if (inspected.snippets.isEmpty)
                          const SliverToBoxAdapter(
                            child: _EmptyCaption(text: '暂无可引用文本'),
                          )
                        else
                          _snippetList(
                            inspected.snippets,
                            newestFirst: false,
                            canQuote: state.modeEnabled,
                          ),
                      ] else ...[
                        if (state.modeEnabled ||
                            state.files.isNotEmpty ||
                            state.snippets.isNotEmpty) ...[
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                            sliver: SliverToBoxAdapter(
                              child: GlassChoices<_ClassroomSection>(
                                choices: const [
                                  (_ClassroomSection.transcript, '课堂转写'),
                                  (_ClassroomSection.files, '课堂资料'),
                                ],
                                value: _section,
                                onChanged: (section) =>
                                    setState(() => _section = section),
                              ),
                            ),
                          ),
                        ],
                        if (!state.modeEnabled ||
                            _section == _ClassroomSection.transcript ||
                            state.pinnedEvidence)
                          SliverPadding(
                            padding: const EdgeInsets.fromLTRB(16, 3, 16, 12),
                            sliver: SliverToBoxAdapter(
                              child: _Surface(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        if (intermediate)
                                          const prism.ActivityIndicator(
                                            size: 14,
                                          )
                                        else
                                          Semantics(
                                            excludeSemantics: true,
                                            child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                color: active
                                                    ? scheme.primary
                                                    : scheme.outline.withValues(
                                                        alpha: .7,
                                                      ),
                                                shape: BoxShape.circle,
                                              ),
                                              child: const SizedBox.square(
                                                dimension: 8,
                                              ),
                                            ),
                                          ),
                                        const SizedBox(width: 9),
                                        Expanded(
                                          child: Semantics(
                                            liveRegion: true,
                                            child: Text(
                                              phaseLabel,
                                              style: prism.AppTextStyle.headline
                                                  .of(context),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    if (!state.modeEnabled &&
                                        widget.onEnter != null) ...[
                                      const SizedBox(height: 8),
                                      const Text(
                                        '课件在本地提取文字。提问时按需发送相关片段。麦克风默认关闭。',
                                      ),
                                      const SizedBox(height: 12),
                                      if (state.canEditFiles)
                                        prism.FilledButton(
                                          onPressed:
                                              intermediate || _filesPending
                                              ? null
                                              : () => _perform(
                                                  () async {
                                                    await widget.onEnter!();
                                                    if (!mounted ||
                                                        !widget
                                                            .state
                                                            .value
                                                            .modeEnabled)
                                                      return;
                                                    setState(
                                                      () => _section =
                                                          _ClassroomSection
                                                              .files,
                                                    );
                                                    await widget.onAddFiles();
                                                  },
                                                  error: '无法添加课件',
                                                  files: true,
                                                ),
                                          child: const Text('开启课堂并加课件'),
                                        ),
                                      ElasticControl(
                                        child: prism.TextButton(
                                          key: const ValueKey(
                                            'classroom-enable',
                                          ),
                                          onPressed: intermediate
                                              ? null
                                              : () => _perform(
                                                  widget.onEnter!,
                                                  error: '无法启用课堂模式',
                                                ),
                                          child: Text(
                                            state.files.isEmpty
                                                ? '直接上课'
                                                : '继续这节课',
                                          ),
                                        ),
                                      ),
                                    ],
                                    if (state.pinnedEvidence &&
                                        widget.onJoinLive != null) ...[
                                      const SizedBox(height: 10),
                                      ElasticControl(
                                        child: prism.TextButton(
                                          key: const ValueKey(
                                            'classroom-join-live',
                                          ),
                                          onPressed:
                                              !state.canJoinLive || intermediate
                                              ? null
                                              : () => _perform(
                                                  widget.onJoinLive!,
                                                  error: '无法关联课堂',
                                                ),
                                          child: const Text('关联当前课堂进度'),
                                        ),
                                      ),
                                    ],
                                    if (state.modeEnabled &&
                                        state.canStart &&
                                        !state.pinnedEvidence &&
                                        (state.phase == ClassroomPhase.idle ||
                                            resumable)) ...[
                                      const SizedBox(height: 8),
                                      Text(
                                        '音频片段将发送至 DeepSeek 进行转写。',
                                        style: prism.AppTextStyle.footnote
                                            .of(context)
                                            .copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                    ],
                                    if (state.modeEnabled &&
                                        !state.ended &&
                                        !state.pinnedEvidence &&
                                        (state.phase == ClassroomPhase.idle ||
                                            resumable)) ...[
                                      const SizedBox(height: 10),
                                      ElasticControl(
                                        enabled:
                                            state.canStart && !intermediate,
                                        child: prism.FilledButton(
                                          key: const ValueKey(
                                            'classroom-start',
                                          ),
                                          onPressed:
                                              !state.canStart || intermediate
                                              ? null
                                              : () => _perform(
                                                  widget.onStart,
                                                  error: '无法启动转写',
                                                ),
                                          child: Text(
                                            resumable ? '继续转写' : '同意并开始分段转写',
                                          ),
                                        ),
                                      ),
                                    ],
                                    if (state.latestReadyAt case final latest?)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 8),
                                        child: Text(
                                          '最新转写 ${_coverageClock(latest.toLocal())}',
                                          style: prism.AppTextStyle.footnote.of(
                                            context,
                                          ),
                                        ),
                                      ),
                                    if (state.pendingCount > 0 ||
                                        state.gapCount > 0) ...[
                                      const SizedBox(height: 8),
                                      Text(
                                        [
                                          if (state.pendingCount > 0)
                                            '待转写 ${state.pendingCount} 段',
                                          if (state.gapCount > 0)
                                            '缺失 ${state.gapCount} 段',
                                        ].join(' · '),
                                        style: prism.AppTextStyle.footnote.of(
                                          context,
                                        ),
                                      ),
                                    ],
                                    if (!active &&
                                        !intermediate &&
                                        state.canStart &&
                                        widget.onResumePending != null) ...[
                                      const SizedBox(height: 7),
                                      GlassChip(
                                        key: const ValueKey(
                                          'classroom-resume-pending',
                                        ),
                                        label: '补转已录音频',
                                        glass: prism.LiquidGlassStyle.pill(
                                          scheme,
                                        ),
                                        onTap: () => _perform(
                                          widget.onResumePending!,
                                          error: '暂时无法补转录音',
                                        ),
                                      ),
                                    ],
                                    if (error != null &&
                                        error.trim().isNotEmpty) ...[
                                      const SizedBox(height: 8),
                                      Semantics(
                                        liveRegion: true,
                                        child: Text(
                                          error,
                                          style: prism.AppTextStyle.footnote
                                              .of(context)
                                              .copyWith(color: scheme.error),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          )
                        else if (error != null && error.isNotEmpty)
                          SliverToBoxAdapter(
                            child: Semantics(
                              liveRegion: true,
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text(
                                  error,
                                  style: prism.AppTextStyle.footnote
                                      .of(context)
                                      .copyWith(color: scheme.error),
                                ),
                              ),
                            ),
                          ),
                        if (state.modeEnabled ||
                            state.files.isNotEmpty ||
                            state.snippets.isNotEmpty)
                          if (_section == _ClassroomSection.transcript) ...[
                            if (widget.onStudy != null && state.modeEnabled)
                              SliverToBoxAdapter(
                                child: Wrap(
                                  alignment: WrapAlignment.center,
                                  children: [
                                    prism.TextButton(
                                      onPressed: () =>
                                          widget.onStudy!(null, null),
                                      child: const Text('查找相关资料'),
                                    ),
                                    if (state.snippets.isNotEmpty)
                                      prism.TextButton(
                                        onPressed: () => widget.onStudy!(
                                          state.snippets.last,
                                          null,
                                        ),
                                        child: const Text('查找这段的相关资料'),
                                      ),
                                    if (widget.onRecent != null &&
                                        state.snippets.isNotEmpty)
                                      prism.TextButton(
                                        onPressed: () {
                                          widget.onRecent!(state.snippets.last);
                                          Navigator.pop(context);
                                        },
                                        child: const Text('刚才没听懂'),
                                      ),
                                  ],
                                ),
                              ),
                            ..._transcript(context, state),
                          ] else
                            ..._files(context, state),
                      ],
                      const SliverToBoxAdapter(child: SizedBox(height: 14)),
                    ],
                  ),
                ),
                if (state.modeEnabled && _quotes.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: prism.FilledButton(
                      onPressed: _filesPending
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: Text(_filesPending ? '正在读取…' : '回到对话提问'),
                    ),
                  ),
                if (_quotes.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 3, 16, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '已选 ${_quotes.length}/${ClassroomQuote.limit}',
                            style: prism.AppTextStyle.caption1.of(context),
                          ),
                        ),
                        GlassChip(
                          key: const ValueKey('classroom-use-quotes'),
                          label: '带引用提问',
                          glass: prism.LiquidGlassStyle.pill(scheme),
                          onTap: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  List<Widget> _transcript(BuildContext context, ClassroomViewState state) {
    if (state.snippets.isEmpty) {
      return [
        SliverToBoxAdapter(
          child: _EmptyCaption(
            text: state.phase == ClassroomPhase.recording ? '等待首段转写' : '暂无转写',
          ),
        ),
      ];
    }
    return [
      _snippetList(
        state.snippets,
        newestFirst: true,
        canQuote: state.modeEnabled,
      ),
    ];
  }

  /// Audio is appended chronologically and displayed live-first; file passages
  /// stay in document order. Neither needs a copied/reversed list.
  Widget _snippetList(
    List<ClassroomSnippet> snippets, {
    required bool newestFirst,
    required bool canQuote,
  }) {
    int itemIndex(int index) =>
        newestFirst ? snippets.length - index - 1 : index;
    int? indexForKey(Key key) {
      if (key is! ValueKey<String>) return null;
      final actual = snippets.lastIndexWhere((item) => item.id == key.value);
      return actual < 0 ? null : itemIndex(actual);
    }

    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverList.builder(
        itemCount: snippets.length,
        findChildIndexCallback: indexForKey,
        itemBuilder: (context, index) {
          final snippet = snippets[itemIndex(index)];
          return Padding(
            key: ValueKey(snippet.id),
            padding: const EdgeInsets.only(bottom: 8),
            child: _TranscriptRow(
              snippet: snippet,
              study: canQuote ? widget.onStudy : null,
              onQuote: canQuote && _quotes.length < ClassroomQuote.limit
                  ? (range) => _quote(snippet, range)
                  : null,
            ),
          );
        },
      ),
    );
  }

  List<Widget> _files(BuildContext context, ClassroomViewState state) {
    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        sliver: SliverToBoxAdapter(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: GlassChip(
              key: const ValueKey('classroom-add-files'),
              label: '添加文件',
              glass: prism.LiquidGlassStyle.pill(
                prism.Theme.of(context).colorScheme,
              ),
              onTap: state.modeEnabled && state.canEditFiles && !_filesPending
                  ? () => _perform(
                      widget.onAddFiles,
                      error: '无法添加文件',
                      files: true,
                    )
                  : null,
            ),
          ),
        ),
      ),
      if (state.files.isEmpty)
        const SliverToBoxAdapter(
          child: _EmptyCaption(text: '可添加网页、文档或代码，图片和扫描页不做文字识别'),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverList.builder(
            itemCount: state.files.length,
            itemBuilder: (context, index) {
              final file = state.files[index];
              return Padding(
                key: ValueKey(file.id),
                padding: const EdgeInsets.only(bottom: 8),
                child: _Surface(
                  child: Row(
                    children: [
                      Expanded(
                        child: ElasticControl(
                          child: prism.PressSurface(
                            key: ValueKey('classroom-inspect-${file.id}'),
                            shape: prism.AppShape.md,
                            fill: const Color(0x00000000),
                            padding: const EdgeInsets.symmetric(
                              vertical: 7,
                              horizontal: 3,
                            ),
                            onPressed: () => setState(() {
                              _inspectedFileId = file.id;
                            }),
                            child: Row(
                              children: [
                                const GlyphIcon(
                                  ChatGlyphs.attachment,
                                  size: 19,
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        file.title,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      if (file.snippets.isNotEmpty)
                                        Text(
                                          file.snippets.first.text,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: prism.AppTextStyle.footnote.of(
                                            context,
                                          ),
                                        ),
                                      if (file.detail case final detail?
                                          when detail.isNotEmpty)
                                        Text(
                                          detail,
                                          style: prism.AppTextStyle.caption1.of(
                                            context,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                const GlyphIcon(
                                  Glyphs.chevronForward,
                                  size: 14,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      GlassIconAction(
                        buttonKey: ValueKey('classroom-remove-${file.id}'),
                        tooltip: '移除 ${file.title}',
                        icon: const GlyphIcon(Glyphs.close),
                        onPressed: state.canEditFiles && !_filesPending
                            ? () => _perform(
                                () => widget.onRemoveFile(file.id),
                                error: '无法移除文件',
                                files: true,
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
    ];
  }
}

class _TranscriptRow extends StatelessWidget {
  final StudyOpen? study;
  const _TranscriptRow({
    this.study,
    required this.snippet,
    required this.onQuote,
  });

  final ClassroomSnippet snippet;
  final ValueChanged<TextRange>? onQuote;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return _Surface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  snippet.displayLabel ??
                      '${snippet.approximateTime ? '约 ' : ''}${_stamp(snippet.at)}',
                  style: prism.AppTextStyle.caption1
                      .of(context)
                      .copyWith(
                        color: scheme.primary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                ),
              ),
              if (onQuote != null)
                GlassChip(
                  key: ValueKey('classroom-quote-${snippet.id}'),
                  label: '引用',
                  onTap: () =>
                      onQuote!(TextRange(start: 0, end: snippet.text.length)),
                  glass: prism.LiquidGlassStyle.pill(scheme),
                ),
            ],
          ),
          prism.SelectableText(
            snippet.text,
            key: ValueKey('classroom-text-${snippet.id}'),
            style: prism.AppTextStyle.body
                .of(context)
                .copyWith(color: scheme.onSurface),
            contextMenuBuilder: onQuote == null && study == null
                ? null
                : (context, editable) => _selectionMenu(
                    context,
                    editable,
                    onQuote,
                    study,
                    snippet,
                  ),
          ),
        ],
      ),
    );
  }

  static String _stamp(DateTime date) {
    final local = date.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }
}

Widget _selectionMenu(
  BuildContext context,
  EditableTextState editable,
  ValueChanged<TextRange>? quote,
  StudyOpen? study,
  ClassroomSnippet snippet,
) {
  final value = editable.textEditingValue;
  final selection = value.selection;
  if (!selection.isValid ||
      selection.isCollapsed ||
      selection.end > value.text.length) {
    return prism.TextSelectionMenu.editableText(context, editable);
  }
  final selected = selection.textInside(value.text);
  if (selected.trim().isEmpty) {
    return prism.TextSelectionMenu.editableText(context, editable);
  }
  final anchors = editable.contextMenuAnchors;
  final glass = prism.LiquidGlassStyle.pill(
    prism.Theme.of(context).colorScheme,
  );
  return CustomSingleChildLayout(
    delegate: TextSelectionToolbarLayoutDelegate(
      anchorAbove: anchors.primaryAnchor - const Offset(0, 6),
      anchorBelow:
          (anchors.secondaryAnchor ?? anchors.primaryAnchor) +
          const Offset(0, 6),
    ),
    child: prism.LiquidGlass(
      style: glass,
      borderRadius: prism.AppRadius.full,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          prism.TextButton(
            onPressed: () =>
                editable.copySelection(SelectionChangedCause.toolbar),
            child: const Text('复制'),
          ),
          if (quote != null)
            prism.TextButton(
              onPressed: () {
                editable.hideToolbar();
                quote(selection);
                Navigator.of(editable.context).pop();
              },
              child: const Text('追问'),
            ),
          if (quote != null)
            prism.TextButton(
              key: const ValueKey('classroom-quote-selection'),
              onPressed: () {
                editable.hideToolbar();
                quote(selection);
              },
              child: const Text('引用所选文字'),
            ),
        ],
      ),
    ),
  );
}

class _Surface extends StatelessWidget {
  const _Surface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return prism.LiquidGlass(
      style: prism.LiquidGlassStyle.regular(scheme),
      borderRadius: prism.AppRadius.xl,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(13, 10, 11, 11),
        child: child,
      ),
    );
  }
}

class _EmptyCaption extends StatelessWidget {
  const _EmptyCaption({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 23),
    child: Text(
      text,
      style: prism.AppTextStyle.footnote
          .of(context)
          .copyWith(
            color: prism.Theme.of(context).colorScheme.onSurfaceVariant,
          ),
    ),
  );
}

String _coverageClock(DateTime value) => [
  value.hour,
  value.minute,
  value.second,
].map((part) => part.toString().padLeft(2, '0')).join(':');
