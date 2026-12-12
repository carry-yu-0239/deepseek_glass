import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/workspace.dart';
import '../models/generation_overrides.dart';
import '../models/generation_settings.dart';
import '../storage/workspace_store.dart';
import '../ui/glass_chip.dart';
import '../ui/adaptive_pair.dart';
import '../ui/glass_controls.dart';
import '../ui/prism_motion.dart';
import 'generation_preferences_sheet.dart';

class WorkspaceSelection {
  const WorkspaceSelection(this.projectId, {this.openKnowledge = false});
  final String? projectId;
  final bool openKnowledge;
}

typedef WorkspacePickFiles = Future<List<PlatformFile>> Function();

/// Null means the sheet closed without navigation. A null project ID in a
/// returned selection means the general, nonproject workspace.
Future<WorkspaceSelection?> showGlassWorkspaces(
  BuildContext context, {
  required WorkspaceStore store,
  required WorkspaceSnapshot initial,
  String? activeProjectId,
  bool showLibrary = false,
  bool showKnowledge = false,
  GenerationSettings globalDefaults = const GenerationSettings(search: true),
  ValueChanged<WorkspaceSnapshot>? onChanged,
}) => prism.showFormSheet<WorkspaceSelection>(
  context: context,
  builder: (_) => WorkspacesSheet(
    store: store,
    initial: initial,
    activeProjectId: activeProjectId,
    showLibrary: showLibrary,
    showKnowledge: showKnowledge,
    globalDefaults: globalDefaults,
    onChanged: onChanged,
  ),
);

Future<WorkspaceFile?> showWorkspaceFilePicker(
  BuildContext context, {
  required WorkspaceSnapshot snapshot,
  required String? projectId,
  String query = '',
  Set<String> excludedIds = const {},
}) => prism.showFormSheet<WorkspaceFile>(
  context: context,
  builder: (_) => WorkspaceFilePickerSheet(
    snapshot: snapshot,
    projectId: projectId,
    query: query,
    excludedIds: excludedIds,
  ),
);

enum _WorkspaceTab { projects, library }

const _projectGlyph = Glyph([
  GlyphPath(
    'M3 8 V6 A2 2 0 0 1 5 4 H10 L13 7 H19 A2 2 0 0 1 21 9 V17 A2 2 0 0 1 19 19 H5 A2 2 0 0 1 3 17 Z',
    role: GlyphRole.line,
  ),
]);

const _fileGlyph = Glyph([
  GlyphPath(
    'M7 3 H14 L20 9 V19 A2 2 0 0 1 18 21 H7 A2 2 0 0 1 5 19 V5 A2 2 0 0 1 7 3 Z M14 3 V9 H20 M9 13 H16 M9 17 H16',
    role: GlyphRole.line,
  ),
]);

const _trashGlyph = Glyph([
  GlyphPath(
    'M5 7 H19 M9 7 V4 H15 V7 M7 7 L8 20 H16 L17 7 M10 10 V17 M14 10 V17',
    role: GlyphRole.line,
  ),
]);

class WorkspacesSheet extends StatefulWidget {
  const WorkspacesSheet({
    super.key,
    required this.store,
    required this.initial,
    this.activeProjectId,
    this.showLibrary = false,
    this.showKnowledge = false,
    this.globalDefaults = const GenerationSettings(search: true),
    this.onChanged,
    this.pickFiles,
  });

  final GenerationSettings globalDefaults;
  final WorkspaceStore store;
  final WorkspaceSnapshot initial;
  final String? activeProjectId;
  final bool showLibrary, showKnowledge;
  final ValueChanged<WorkspaceSnapshot>? onChanged;

  /// Optional picker for hosts that already provide native file selection.
  final WorkspacePickFiles? pickFiles;

  @override
  State<WorkspacesSheet> createState() => _WorkspacesSheetState();
}

class _WorkspacesSheetState extends State<WorkspacesSheet> {
  late WorkspaceSnapshot _workspace = widget.initial;
  late _WorkspaceTab _tab = widget.showLibrary
      ? _WorkspaceTab.library
      : _WorkspaceTab.projects;
  String? _owner;
  final _search = TextEditingController();
  String _query = '';
  bool _working = false;
  String? _notice;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final onChanged = widget.onChanged;
    final next = await widget.store.read();
    onChanged?.call(next);
    if (!mounted) return;
    setState(() {
      _workspace = next;
      if (_owner != null && next.project(_owner) == null) _owner = null;
    });
  }

  Future<void> _run(Future<void> Function() operation, String error) async {
    if (_working) return;
    setState(() {
      _working = true;
      _notice = null;
    });
    try {
      await operation();
      await _reload();
    } catch (_) {
      if (mounted) setState(() => _notice = error);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _edit(ChatProject? project) async {
    final value = await prism
        .showFormSheet<
          ({String name, String prompt, GenerationOverrides overrides})
        >(
          context: context,
          builder: (_) => _ProjectEditor(
            project: project,
            globalDefaults: widget.globalDefaults,
          ),
        );
    if (value == null || !mounted) return;
    await _run(() async {
      await widget.store.saveProject(
        id: project?.id,
        name: value.name,
        systemPrompt: value.prompt,
        overrides: value.overrides,
      );
    }, '无法保存项目');
  }

  Future<void> _deleteProject(ChatProject project) async {
    final remove = await _confirm(
      title: '删除项目？',
      name: project.name,
      detail: '项目文件会移除，聊天保留在通用对话。',
    );
    if (!remove || !mounted) return;
    await _run(() => widget.store.deleteProject(project.id), '无法删除项目');
  }

  Future<void> _suggestFileName(WorkspaceFile file) async {
    String proposed;
    try {
      proposed = await widget.store.suggestFileName(
        file.id,
        projectId: file.projectId,
      );
    } catch (_) {
      if (mounted) setState(() => _notice = '无法读取文件名建议');
      return;
    }
    if (!mounted) return;
    final edited = await prism.showFormSheet<String>(
      context: context,
      builder: (_) =>
          _FileNameSuggestion(proposed: proposed, extension: file.extension),
    );
    if (!mounted || edited == null) return;
    await _run(
      () => widget.store.renameFile(file.id, edited, projectId: file.projectId),
      '无法重命名文件',
    );
  }

  Future<void> _deleteFile(WorkspaceFile file) async {
    final remove = await _confirm(title: '移除文件？', name: file.name);
    if (!remove || !mounted) return;
    await _run(
      () => widget.store.removeFile(file.id, projectId: file.projectId),
      '无法移除文件',
    );
  }

  Future<bool> _confirm({
    required String title,
    required String name,
    String? detail,
  }) async =>
      await prism.showFloatingDialog<bool>(
        context: context,
        child: _WorkspaceConfirm(title: title, name: name, detail: detail),
      ) ==
      true;

  Future<List<PlatformFile>> _defaultPicker() async =>
      (await FilePicker.platform.pickFiles(
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: WorkspaceStore.supportedExtensions.toList()..sort(),
        withData: false,
      ))?.files ??
      const [];

  Future<void> _addFiles() async {
    final owner = _owner;
    var skipped = 0;
    var failed = 0;
    await _run(() async {
      final files = await (widget.pickFiles ?? _defaultPicker)();
      if (!mounted || files.isEmpty) return;
      for (final file in files) {
        if (!WorkspaceStore.isSupported(file)) {
          skipped++;
          continue;
        }
        try {
          await widget.store.importFile(file, projectId: owner);
        } catch (_) {
          failed++;
        }
      }
    }, '无法选择文件');
    if (!mounted || skipped + failed == 0) return;
    setState(
      () => _notice = skipped > 0 && failed == 0
          ? '跳过 $skipped 份不支持的文件'
          : '${skipped + failed} 份文件未添加',
    );
  }

  void _changeTab(_WorkspaceTab tab, {String? owner, bool keepOwner = true}) {
    setState(() {
      _tab = tab;
      if (!keepOwner) _owner = owner;
      _search.clear();
      _query = '';
      _notice = null;
    });
  }

  bool _matches(String name) =>
      name.toLowerCase().contains(_query.trim().toLowerCase());

  @override
  Widget build(BuildContext context) {
    final projects = _workspace.projects
        .where((project) => _matches(project.name))
        .toList();
    final files = _workspace
        .filesFor(_owner, includeGlobal: false)
        .where((file) => _matches(file.name))
        .toList();
    final isLibrary = _tab == _WorkspaceTab.library;
    final scheme = prism.Theme.of(context).colorScheme;
    return _WorkspaceChrome(
      title: '工作区',
      action: GlassIconAction(
        buttonKey: const ValueKey('workspace-add'),
        tooltip: isLibrary ? '添加文件' : '新建项目',
        icon: const GlyphIcon(ChatGlyphs.add),
        onPressed: _working
            ? null
            : (isLibrary ? _addFiles : () => _edit(null)),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
          child: AdaptivePair(
            minWidth: 440,
            first: _WorkspaceTabs(
              value: _tab,
              onChanged: _working ? null : _changeTab,
            ),
            second: prism.SearchField(
              controller: _search,
              hintText: isLibrary ? '搜索资料' : '搜索项目',
              onChanged: (value) => setState(() => _query = value),
            ),
          ),
        ),
        if (isLibrary)
          Padding(
            padding: const EdgeInsets.fromLTRB(15, 1, 10, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _workspace.project(_owner)?.name ?? '全局资料',
                    key: const ValueKey('workspace-library-scope'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: prism.AppTextStyle.headline.of(context),
                  ),
                ),
                if (widget.showKnowledge)
                  prism.TextButton(
                    onPressed: _working
                        ? null
                        : () => Navigator.pop(
                            context,
                            const WorkspaceSelection(null, openKnowledge: true),
                          ),
                    child: const Text('知识收藏'),
                  ),
                GlassActionMenu(
                  tooltip: '切换资料范围',
                  glyph: Glyphs.caretDown,
                  enabled: !_working,
                  items: [
                    prism.PopupMenuItem(
                      label: '全局资料',
                      glyph: ChatGlyphs.globe,
                      checked: _owner == null,
                      onPressed: () =>
                          _changeTab(_WorkspaceTab.library, keepOwner: false),
                    ),
                    for (final project in _workspace.projects)
                      prism.PopupMenuItem(
                        label: project.name,
                        glyph: _projectGlyph,
                        checked: _owner == project.id,
                        onPressed: () => _changeTab(
                          _WorkspaceTab.library,
                          owner: project.id,
                          keepOwner: false,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        if (_notice case final notice?)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            child: Text(
              notice,
              style: prism.AppTextStyle.footnote
                  .of(context)
                  .copyWith(color: scheme.error),
            ),
          ),
        if (_working)
          const Padding(
            padding: EdgeInsets.all(8),
            child: prism.ActivityIndicator(size: 18, semanticLabel: '处理中'),
          ),
        Flexible(
          child: prism.PrismListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
            itemCount:
                (isLibrary
                        ? files.length
                        : projects.length + (_matches('通用对话') ? 1 : 0))
                    .clamp(1, 10000),
            itemBuilder: (_, index) {
              if (isLibrary) {
                if (files.isEmpty) return _empty('没有文件');
                final file = files[index];
                return _WorkspaceTile(
                  key: ValueKey('workspace-file-${file.id}'),
                  title: file.name,
                  subtitle: _fileSize(file.size),
                  icon: _fileGlyph,
                  trailing: GlassActionMenu(
                    tooltip: '管理文件',
                    quiet: true,
                    enabled: !_working,
                    items: [
                      prism.PopupMenuItem(
                        label: '命名建议',
                        glyph: ChatGlyphs.edit,
                        onPressed: () => _suggestFileName(file),
                      ),
                      prism.PopupMenuItem(
                        label: '移除文件',
                        glyph: _trashGlyph,
                        danger: true,
                        section: const prism.PopupMenuSection(),
                        onPressed: () => _deleteFile(file),
                      ),
                    ],
                  ),
                );
              }
              final general = _matches('通用对话');
              if (general && index == 0) return _generalTile();
              if (projects.isEmpty) return _empty('没有项目');
              return _projectTile(projects[index - (general ? 1 : 0)]);
            },
          ),
        ),
      ],
    );
  }

  Widget _empty(String message) =>
      _WorkspaceEmpty(_query.trim().isEmpty ? message : '没有匹配项');

  Widget _generalTile() => _WorkspaceTile(
    key: const ValueKey('workspace-general'),
    title: '通用对话',
    icon: ChatGlyphs.chat,
    selected: widget.activeProjectId == null,
    onTap: _working
        ? null
        : () => Navigator.pop(context, const WorkspaceSelection(null)),
  );

  Widget _projectTile(ChatProject project) {
    final count = _workspace.filesFor(project.id, includeGlobal: false).length;
    return _WorkspaceTile(
      key: ValueKey('workspace-project-${project.id}'),
      title: project.name,
      subtitle: count > 0 ? '$count 份文件' : null,
      icon: _projectGlyph,
      selected: widget.activeProjectId == project.id,
      onTap: _working
          ? null
          : () => Navigator.pop(context, WorkspaceSelection(project.id)),
      trailing: GlassActionMenu(
        tooltip: '管理项目',
        quiet: true,
        enabled: !_working,
        items: [
          prism.PopupMenuItem(
            label: '编辑项目',
            glyph: ChatGlyphs.edit,
            onPressed: () => _edit(project),
          ),
          prism.PopupMenuItem(
            label: '项目文件',
            glyph: _fileGlyph,
            onPressed: () => _changeTab(
              _WorkspaceTab.library,
              owner: project.id,
              keepOwner: false,
            ),
          ),
          prism.PopupMenuItem(
            label: '删除项目',
            glyph: _trashGlyph,
            danger: true,
            section: const prism.PopupMenuSection(),
            onPressed: () => _deleteProject(project),
          ),
        ],
      ),
    );
  }
}

class WorkspaceFilePickerSheet extends StatefulWidget {
  const WorkspaceFilePickerSheet({
    super.key,
    required this.snapshot,
    required this.projectId,
    this.query = '',
    this.excludedIds = const {},
  });

  final WorkspaceSnapshot snapshot;
  final String? projectId;
  final String query;
  final Set<String> excludedIds;

  @override
  State<WorkspaceFilePickerSheet> createState() =>
      _WorkspaceFilePickerSheetState();
}

class _WorkspaceFilePickerSheetState extends State<WorkspaceFilePickerSheet> {
  late final _search = TextEditingController.fromValue(
    TextEditingValue(
      text: widget.query,
      selection: TextSelection.collapsed(offset: widget.query.length),
    ),
  );
  late String _query = widget.query;
  final _list = ScrollController();

  @override
  void dispose() {
    _search.dispose();
    _list.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _query.trim().toLowerCase();
    final filtered = widget.snapshot
        .filesFor(widget.projectId)
        .where(
          (file) =>
              !widget.excludedIds.contains(file.id) &&
              file.name.toLowerCase().contains(query),
        )
        .toList();
    return _WorkspaceChrome(
      title: '引用资料',
      children: [
        _WorkspaceSearch(
          controller: _search,
          hintText: '搜索可引用文件',
          autofocus: true,
          onChanged: (value) {
            setState(() => _query = value);
            if (_list.hasClients) _list.jumpTo(0);
          },
          onSubmitted: () {
            if (filtered.length == 1) Navigator.pop(context, filtered.single);
          },
        ),
        Flexible(
          child: prism.PrismListView(
            controller: _list,
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
            itemCount: filtered.isEmpty ? 1 : filtered.length,
            itemBuilder: (_, index) {
              if (filtered.isEmpty) {
                return _WorkspaceEmpty(query.isEmpty ? '没有可引用的文件' : '没有匹配项');
              }
              final file = filtered[index];
              return _WorkspaceTile(
                key: ValueKey('workspace-pick-${file.id}'),
                title: file.name,
                subtitle: [
                  if (file.projectId == null) '全局' else '项目',
                  _fileSize(file.size),
                ].join(' · '),
                icon: _fileGlyph,
                onTap: () => Navigator.pop(context, file),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _WorkspaceChrome extends StatelessWidget {
  const _WorkspaceChrome({
    required this.title,
    required this.children,
    this.action,
  });

  final String title;
  final List<Widget> children;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (prism.ScaffoldSurface.of(context).hasDragHandle)
        const Center(child: prism.SheetDragHandle()),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 5, 9, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: prism.AppTextStyle.title2.of(context, emphasized: true),
              ),
            ),
            if (action != null) ...[action!, const SizedBox(width: 5)],
            GlassIconAction(
              tooltip: '关闭',
              icon: const GlyphIcon(Glyphs.close),
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
      ...children,
    ],
  );
}

class _WorkspaceSearch extends StatelessWidget {
  const _WorkspaceSearch({
    required this.controller,
    required this.hintText,
    required this.onChanged,
    this.onSubmitted,
    this.autofocus = false,
  });
  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String> onChanged;
  final VoidCallback? onSubmitted;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 2, 12, 5),
    child: prism.LiquidGlass(
      style: prism.LiquidGlassStyle.pill(prism.Theme.of(context).colorScheme),
      borderRadius: prism.AppRadius.full,
      child: prism.SearchField(
        controller: controller,
        hintText: hintText,
        autofocus: autofocus,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
      ),
    ),
  );
}

class _WorkspaceTabs extends StatelessWidget {
  const _WorkspaceTabs({required this.value, required this.onChanged});

  static const _tabs = [
    (_WorkspaceTab.projects, '项目'),
    (_WorkspaceTab.library, '资料库'),
  ];

  final _WorkspaceTab value;
  final ValueChanged<_WorkspaceTab>? onChanged;

  @override
  Widget build(BuildContext context) {
    final change = onChanged;
    if (change != null && !MediaQuery.disableAnimationsOf(context)) {
      return ElasticControl(
        child: prism.SegmentedControl<_WorkspaceTab>(
          segments: _tabs,
          value: value,
          onChanged: change,
        ),
      );
    }

    // Prism 0.1.3's selector always animates and has no disabled state.
    final scheme = prism.Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: scheme.surfaceContainerHighest,
        shape: prism.AppShape.full,
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(
          children: [
            for (final (option, label) in _tabs)
              Expanded(
                child: prism.PressSurface(
                  shape: prism.AppShape.full,
                  fill: value == option ? scheme.primary : const Color(0),
                  look: prism.PressLook.none,
                  selected: value == option,
                  minimum: const BoxConstraints(minHeight: 36),
                  childFills: true,
                  onPressed: change == null ? null : () => change(option),
                  child: Center(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: prism.AppTextStyle.subheadline
                          .of(context, emphasized: value == option)
                          .copyWith(
                            color: value == option
                                ? scheme.onPrimary
                                : scheme.onSurfaceVariant,
                          ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _WorkspaceTile extends StatelessWidget {
  const _WorkspaceTile({
    super.key,
    required this.title,
    required this.icon,
    this.subtitle,
    this.selected = false,
    this.onTap,
    this.trailing,
  });

  final String title;
  final Glyph icon;
  final String? subtitle;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final target = prism.PressSurface(
      fill: selected
          ? scheme.primary.withValues(alpha: .11)
          : prism.Colors.transparent,
      shape: prism.AppShape.lg,
      selected: selected,
      onPressed: onTap,
      minimum: const BoxConstraints(minHeight: 48),
      tapTarget: const Size(48, 48),
      padding: const EdgeInsets.fromLTRB(11, 8, 6, 8),
      child: Row(
        children: [
          GlyphIcon(icon, size: 20, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: prism.AppTextStyle.body
                      .of(context, emphasized: selected)
                      .copyWith(color: scheme.onSurface),
                ),
                if (subtitle case final detail?)
                  Text(
                    detail,
                    style: prism.AppTextStyle.footnote
                        .of(context)
                        .copyWith(color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          if (selected)
            GlyphIcon(Glyphs.check, size: 17, color: scheme.primary),
        ],
      ),
    );

    Widget glass(Widget child) => !selected
        ? child
        : prism.LiquidGlass(
            style: prism.LiquidGlassStyle.regular(scheme),
            borderRadius: prism.AppRadius.lg,
            child: child,
          );

    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: trailing == null
          ? ElasticControl(enabled: onTap != null, child: glass(target))
          : glass(
              Row(
                children: [
                  // The adjacent overflow action owns its own spring.
                  Expanded(
                    child: ElasticControl(
                      enabled: onTap != null,
                      child: target,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: trailing!,
                  ),
                ],
              ),
            ),
    );
  }
}

class _WorkspaceEmpty extends StatelessWidget {
  const _WorkspaceEmpty(this.message);
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(12),
    child: Center(
      child: Text(
        message,
        style: prism.AppTextStyle.footnote
            .of(context)
            .copyWith(
              color: prism.Theme.of(context).colorScheme.onSurfaceVariant,
            ),
      ),
    ),
  );
}

class _ProjectEditor extends StatefulWidget {
  const _ProjectEditor({this.project, required this.globalDefaults});
  final ChatProject? project;
  final GenerationSettings globalDefaults;

  @override
  State<_ProjectEditor> createState() => _ProjectEditorState();
}

class _ProjectEditorState extends State<_ProjectEditor> {
  late final _name = TextEditingController(text: widget.project?.name);
  late final _prompt = TextEditingController(
    text: widget.project?.systemPrompt,
  );
  final _promptFocus = FocusNode();
  late var _overrides =
      widget.project?.overrides ?? const GenerationOverrides();

  Future<void> _editDefaults() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final result = await showGenerationPreferences(
      context,
      title: '项目默认配置',
      initial: _overrides,
      resolve: (value) => GenerationOverrides.resolve(
        global: widget.globalDefaults,
        project: value,
      ),
    );
    if (mounted && result != null) setState(() => _overrides = result);
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    Navigator.pop(context, (
      name: name,
      prompt: _prompt.text.trim(),
      overrides: _overrides,
    ));
  }

  @override
  void dispose() {
    _name.dispose();
    _prompt.dispose();
    _promptFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (prism.ScaffoldSurface.of(context).hasDragHandle)
          const Center(
            child: prism.SheetDragHandle(
              key: ValueKey('project-editor-handle'),
            ),
          ),
        Text(
          widget.project == null ? '新建项目' : '编辑项目',
          style: prism.AppTextStyle.title2.of(context),
        ),
        const SizedBox(height: 10),
        prism.TextField(
          key: const ValueKey('workspace-project-name'),
          controller: _name,
          maxLines: 1,
          textInputAction: TextInputAction.next,
          onSubmitted: (_) => _promptFocus.requestFocus(),
          inputFormatters: [
            LengthLimitingTextInputFormatter(
              WorkspaceStore.maxProjectNameLength,
            ),
          ],
          decoration: const prism.InputDecoration(
            hintText: '项目名称',
            border: prism.AppShape.input,
          ),
        ),
        const SizedBox(height: 7),
        prism.TextField(
          key: const ValueKey('workspace-project-prompt'),
          controller: _prompt,
          focusNode: _promptFocus,
          minLines: 3,
          maxLines: 7,
          inputFormatters: [
            LengthLimitingTextInputFormatter(
              WorkspaceStore.maxProjectPromptLength,
            ),
          ],
          decoration: const prism.InputDecoration(
            hintText: '项目提示词',
            border: prism.AppShape.input,
          ),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: GlassChip(
            key: const ValueKey('project-generation-defaults'),
            label: _overrides.isEmpty ? '默认配置 · 继承' : '默认配置',
            glass: prism.LiquidGlassStyle.pill(
              prism.Theme.of(context).colorScheme,
            ),
            onTap: _editDefaults,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 6,
          children: [
            GlassChip(
              label: '取消',
              onTap: () => Navigator.pop(context),
              glass: prism.LiquidGlassStyle.pill(
                prism.Theme.of(context).colorScheme,
              ),
            ),
            ListenableBuilder(
              listenable: _name,
              builder: (context, _) {
                final enabled = _name.text.trim().isNotEmpty;
                return ElasticControl(
                  enabled: enabled,
                  child: prism.FilledButton(
                    onPressed: enabled ? _submit : null,
                    child: const Text('保存'),
                  ),
                );
              },
            ),
          ],
        ),
      ],
    ),
  );
}

class _WorkspaceConfirm extends StatelessWidget {
  const _WorkspaceConfirm({
    required this.title,
    required this.name,
    this.detail,
  });
  final String title;
  final String name;
  final String? detail;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: prism.LiquidGlass(
          style: prism.LiquidGlassStyle.alert(
            prism.Theme.of(context).colorScheme,
          ),
          borderRadius: prism.AppRadius.xl,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: prism.AppTextStyle.headline.of(context)),
                const SizedBox(height: 4),
                Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                if (detail case final message?)
                  Text(message, style: prism.AppTextStyle.footnote.of(context)),
                const SizedBox(height: 9),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 6,
                  children: [
                    ElasticControl(
                      child: prism.TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('取消'),
                      ),
                    ),
                    ElasticControl(
                      child: prism.FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: Text(title.startsWith('移除') ? '移除' : '删除'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

String _fileSize(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '$bytes B';
}

class _FileNameSuggestion extends StatefulWidget {
  const _FileNameSuggestion({required this.proposed, required this.extension});
  final String proposed, extension;

  @override
  State<_FileNameSuggestion> createState() => _FileNameSuggestionState();
}

class _FileNameSuggestionState extends State<_FileNameSuggestion> {
  late final TextEditingController _name = TextEditingController(
    text: widget.proposed,
  );

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (prism.ScaffoldSurface.of(context).hasDragHandle)
          const Center(child: prism.SheetDragHandle()),
        Text('命名建议', style: prism.AppTextStyle.title2.of(context)),
        const SizedBox(height: 10),
        prism.TextField(
          controller: _name,
          maxLines: 1,
          inputFormatters: [LengthLimitingTextInputFormatter(100)],
          decoration: prism.InputDecoration(
            hintText: '文件名称 (.${widget.extension})',
            border: prism.AppShape.input,
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: prism.FilledButton(
            onPressed: _name.text.trim().isEmpty
                ? null
                : () => Navigator.pop(context, _name.text),
            child: const Text('保存名称'),
          ),
        ),
      ],
    ),
  );
}
