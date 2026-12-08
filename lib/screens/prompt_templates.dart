import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:uuid/uuid.dart';

import '../storage/storage_profile.dart';
import '../ui/glass_controls.dart';
import '../ui/glass_segments.dart';
import '../ui/prism_motion.dart';

class PromptTemplate {
  const PromptTemplate(this.id, this.name, this.text);
  final String id, name, text;

  factory PromptTemplate.fromJson(Map<String, dynamic> json) => PromptTemplate(
    json['id'] as String,
    json['name'] as String,
    json['text'] as String,
  );

  Map<String, String> toJson() => {'id': id, 'name': name, 'text': text};
}

class PromptTemplateBook {
  const PromptTemplateBook({
    FlutterSecureStorage storage = const FlutterSecureStorage(),
    this.profile = StorageProfile.original,
  }) : _storage = storage;

  final FlutterSecureStorage _storage;
  final StorageProfile profile;
  static const _key = 'glassseek_prompt_templates_v1';

  static const presets = [
    PromptTemplate(
      'explain',
      '概念讲解',
      '请用通俗语言解释我接下来给出的概念。先说它解决什么问题，再用一个具体例子演示，最后给一道带答案的小题。',
    ),
    PromptTemplate(
      'review',
      '代码审查',
      '请审查我接下来粘贴的代码。按影响大小列出可验证的问题、触发条件和改法，保留无须改动的部分，并建议最小的回归测试。',
    ),
    PromptTemplate(
      'analyze',
      '资料提炼',
      '请把我接下来提供的材料提炼为核心观点、支持证据和待核实问题。区分原文事实与推断，数字和专有名称保留原样。',
    ),
    PromptTemplate(
      'polish',
      '文字润色',
      '请润色我接下来粘贴的文字。保留原意、事实和语气，删掉重复和空话。先给可直接使用的版本，再简述确实有必要的改动。',
    ),
    PromptTemplate(
      'plan',
      '行动计划',
      '请把我接下来说明的目标拆成可执行的步骤。写明每一步的产出、依赖和验收标准，并指出当前最值得先做的一步。',
    ),
    PromptTemplate(
      'math',
      '数学解题',
      '请讲解我接下来给的题目。先判断考点，展示完整推导，解释关键步骤，最后做一次独立验算。遇到条件不足时指出缺少的信息。',
    ),
  ];

  Future<List<PromptTemplate>> read() async {
    final raw = await _storage.read(key: profile.key(_key));
    if (raw == null) return [];
    final list = jsonDecode(raw) as List;
    return [
      for (final value in list)
        PromptTemplate.fromJson(Map<String, dynamic>.from(value as Map)),
    ];
  }

  Future<void> save(List<PromptTemplate> entries) => _storage.write(
    key: profile.key(_key),
    value: jsonEncode([for (final value in entries) value.toJson()]),
  );
}

enum _TemplateSource { presets, saved }

class PromptTemplatesSheet extends StatefulWidget {
  const PromptTemplatesSheet({
    super.key,
    this.book = const PromptTemplateBook(),
  });

  final PromptTemplateBook book;

  @override
  State<PromptTemplatesSheet> createState() => _PromptTemplatesSheetState();
}

class _PromptTemplatesSheetState extends State<PromptTemplatesSheet> {
  static const _sources = [
    (_TemplateSource.presets, '推荐'),
    (_TemplateSource.saved, '我的模板'),
  ];

  var _entries = <PromptTemplate>[];
  var _source = _TemplateSource.presets;
  var _query = '';
  final _search = TextEditingController();
  var _loading = true;
  var _saving = false;
  var _loadFailed = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    if (!_loading) setState(() => _loading = true);
    try {
      final stored = await widget.book.read();
      if (!mounted) return;
      setState(() {
        _entries = stored;
        _loadFailed = false;
        _notice = null;
        if (stored.isNotEmpty) _source = _TemplateSource.saved;
      });
    } catch (_) {
      if (mounted)
        setState(() {
          _loadFailed = true;
          _notice = '无法读取模板';
        });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _edit(PromptTemplate? seed, {bool copy = false}) async {
    if (_loading || _saving || _loadFailed) return;
    final existing = seed != null && !copy;
    final result = await prism.showFormSheet<PromptTemplate>(
      context: context,
      builder: (_) => _TemplateEditor(seed: seed, existing: existing),
    );
    if (!mounted || result == null) return;
    await _save([
      if (!existing) result,
      for (final value in _entries)
        if (existing && result.id == value.id) result else value,
    ]);
  }

  Future<void> _delete(PromptTemplate item) async {
    if (_loading || _saving || _loadFailed) return;
    final yes = await prism.showFloatingDialog<bool>(
      context: context,
      child: _DeletePrompt(name: item.name),
    );
    if (yes != true || !mounted) return;
    await _save(_entries.where((entry) => entry.id != item.id).toList());
  }

  Future<void> _save(List<PromptTemplate> value) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _notice = null;
    });
    try {
      await widget.book.save(value);
      if (!mounted) return;
      _search.clear();
      setState(() {
        _entries = value;
        _source = _TemplateSource.saved;
        _query = '';
      });
    } catch (_) {
      if (mounted) setState(() => _notice = '无法保存模板');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final saved = _source == _TemplateSource.saved;
    final query = _query.trim().toLowerCase();
    final entries = (saved ? _entries : PromptTemplateBook.presets)
        .where(
          (e) =>
              query.isEmpty ||
              e.name.toLowerCase().contains(query) ||
              e.text.toLowerCase().contains(query),
        )
        .toList();
    final editable = !_loading && !_saving && !_loadFailed;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (prism.ScaffoldSurface.of(context).hasDragHandle)
          const Center(child: prism.SheetDragHandle()),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '提示词模板',
                  style: prism.AppTextStyle.title2.of(context),
                ),
              ),
              GlassIconAction(
                tooltip: '新增模板',
                icon: const GlyphIcon(ChatGlyphs.add),
                onPressed: editable ? () => _edit(null) : null,
              ),
              GlassIconAction(
                tooltip: '关闭',
                icon: const GlyphIcon(Glyphs.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: MediaQuery.disableAnimationsOf(context)
              ? GlassChoices<_TemplateSource>(
                  choices: _sources,
                  value: _source,
                  onChanged: (value) => setState(() => _source = value),
                )
              : ElasticControl(
                  child: prism.SegmentedControl<_TemplateSource>(
                    segments: _sources,
                    value: _source,
                    onChanged: (value) => setState(() => _source = value),
                  ),
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: prism.SearchField(
            controller: _search,
            hintText: '搜索模板',
            onChanged: (value) => setState(() => _query = value),
          ),
        ),
        if (_notice case final notice?)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            children: [
              Text(notice, style: prism.AppTextStyle.footnote.of(context)),
              if (_loadFailed && !_loading)
                _TemplateAction(onPressed: _read, child: const Text('重试')),
            ],
          ),
        if (_loading || _saving)
          const Padding(
            padding: EdgeInsets.all(10),
            child: prism.ActivityIndicator(size: 20, semanticLabel: '载入模板'),
          ),
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(query.isNotEmpty ? '没有匹配的模板' : '还没有模板'),
          ),
        Flexible(
          child: prism.PrismListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 16),
            itemCount: entries.length,
            itemBuilder: (_, index) {
              final entry = entries[index];
              return Padding(
                key: ValueKey(entry.id),
                padding: const EdgeInsets.only(bottom: 8),
                child: prism.LiquidGlass(
                  style: prism.LiquidGlassStyle.alert(scheme),
                  borderRadius: prism.AppRadius.lg,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 9, 7, 5),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: prism.AppTextStyle.headline.of(
                            context,
                            emphasized: true,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          entry.text,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: prism.AppTextStyle.footnote.of(context),
                        ),
                        Wrap(
                          spacing: 4,
                          children: [
                            _TemplateAction(
                              onPressed: () =>
                                  Navigator.pop(context, entry.text),
                              child: const Text('使用'),
                            ),
                            _TemplateAction(
                              onPressed: editable
                                  ? () => _edit(entry, copy: !saved)
                                  : null,
                              child: Text(saved ? '编辑' : '另存'),
                            ),
                            if (saved)
                              _TemplateAction(
                                onPressed: editable
                                    ? () => _delete(entry)
                                    : null,
                                child: const Text('删除'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _TemplateEditor extends StatefulWidget {
  const _TemplateEditor({required this.seed, required this.existing});
  final PromptTemplate? seed;
  final bool existing;

  @override
  State<_TemplateEditor> createState() => _TemplateEditorState();
}

class _TemplateEditorState extends State<_TemplateEditor> {
  late final _name = TextEditingController(text: widget.seed?.name);
  late final _text = TextEditingController(text: widget.seed?.text);
  late final Listenable _fields = Listenable.merge([_name, _text]);

  @override
  void dispose() {
    _name.dispose();
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.pop(
      context,
      PromptTemplate(
        widget.existing ? widget.seed!.id : const Uuid().v4(),
        _name.text.trim(),
        _text.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (prism.ScaffoldSurface.of(context).hasDragHandle)
          const Center(child: prism.SheetDragHandle()),
        Text(
          widget.existing ? '编辑模板' : '新增模板',
          style: prism.AppTextStyle.title2.of(context),
        ),
        const SizedBox(height: 12),
        prism.TextField(
          key: const ValueKey('template-name'),
          controller: _name,
          maxLines: 1,
          inputFormatters: [LengthLimitingTextInputFormatter(60)],
          decoration: const prism.InputDecoration(
            hintText: '名称',
            border: prism.AppShape.input,
          ),
        ),
        const SizedBox(height: 8),
        prism.TextField(
          key: const ValueKey('template-text'),
          controller: _text,
          minLines: 4,
          maxLines: 10,
          inputFormatters: [LengthLimitingTextInputFormatter(10000)],
          decoration: const prism.InputDecoration(
            hintText: '提示词',
            border: prism.AppShape.input,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 6,
          children: [
            _TemplateAction(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            ListenableBuilder(
              listenable: _fields,
              builder: (_, _) => _TemplateAction(
                filled: true,
                onPressed:
                    _name.text.trim().isEmpty || _text.text.trim().isEmpty
                    ? null
                    : _submit,
                child: const Text('保存'),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

class _DeletePrompt extends StatelessWidget {
  const _DeletePrompt({required this.name});
  final String name;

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
                  '删除模板？',
                  style: prism.AppTextStyle.headline.of(
                    context,
                    emphasized: true,
                  ),
                ),
                const SizedBox(height: 6),
                Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 8),
                Wrap(
                  alignment: WrapAlignment.end,
                  children: [
                    _TemplateAction(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('取消'),
                    ),
                    _TemplateAction(
                      filled: true,
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('删除'),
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

class _TemplateAction extends StatelessWidget {
  const _TemplateAction({
    this.filled = false,
    required this.onPressed,
    required this.child,
  });

  final bool filled;
  final VoidCallback? onPressed;
  final Widget child;

  @override
  Widget build(BuildContext context) => ElasticControl(
    enabled: onPressed != null,
    child: filled
        ? prism.FilledButton(onPressed: onPressed, child: child)
        : prism.TextButton(onPressed: onPressed, child: child),
  );
}
