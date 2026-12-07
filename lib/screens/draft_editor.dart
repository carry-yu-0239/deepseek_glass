import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../ui/draft_text_history.dart';
import 'prompt_templates.dart';
import '../ui/glass_chip.dart';
import '../ui/glass_controls.dart';
import '../ui/prism_motion.dart';

class DraftEditor extends StatefulWidget {
  const DraftEditor({
    super.key,
    required this.controller,
    required this.history,
    required this.onUndo,
    required this.onRedo,
    required this.references,
    this.onPasteImage,
  });

  final TextEditingController controller;
  final DraftTextHistory history;
  final VoidCallback onUndo, onRedo;
  final List<String> references;
  final Future<List<String>> Function()? onPasteImage;

  @override
  State<DraftEditor> createState() => _DraftEditorState();
}

class _DraftEditorState extends State<DraftEditor> {
  late var _references = widget.references;
  bool _pasting = false, _quickTemplates = false;
  String? _pasteStatus;

  Future<void> _paste() async {
    if (_pasting || widget.onPasteImage == null) return;
    setState(() {
      _pasting = true;
      _pasteStatus = null;
    });
    final references = await widget.onPasteImage!();
    if (!mounted) return;
    setState(() {
      _pasting = false;
      _pasteStatus = references.length > _references.length ? null : '没有添加图片';
      _references = references;
    });
  }

  void _insertTemplate(PromptTemplate template) {
    final controller = widget.controller;
    final value = controller.value;
    final caret =
        value.selection.isValid && value.selection.end <= value.text.length
        ? value.selection.end
        : value.text.length;
    final before = value.text.substring(0, caret);
    final after = value.text.substring(caret);
    final insertion =
        '${before.isEmpty || before.endsWith('\n') ? '' : '\n\n'}'
        '${template.text}${after.isEmpty || after.startsWith('\n') ? '' : '\n\n'}';
    widget.history.separate();
    controller.value = TextEditingValue(
      text: '$before$insertion$after',
      selection: TextSelection.collapsed(offset: caret + insertion.length),
    );
    widget.history.separate();
  }

  void _markup(String prefix, String suffix) {
    final controller = widget.controller;
    final history = widget.history;
    final value = controller.value;
    final range = value.selection;
    final start = range.isValid && range.start <= value.text.length
        ? range.start
        : value.text.length;
    final end = range.isValid && range.end <= value.text.length
        ? range.end
        : start;
    final source = value.text.substring(start, end);
    final next = '$prefix$source$suffix';
    history.separate();
    controller.value = TextEditingValue(
      text: value.text.replaceRange(start, end, next),
      selection: TextSelection(
        baseOffset: start + prefix.length,
        extentOffset: start + prefix.length + source.length,
      ),
    );
    history.separate();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final glass = prism.LiquidGlassStyle.pill(scheme);
    final history = widget.history;
    final onUndo = widget.onUndo;
    final onRedo = widget.onRedo;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): onUndo,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): onUndo,
        const SingleActivator(
          LogicalKeyboardKey.keyZ,
          control: true,
          shift: true,
        ): onRedo,
        const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true):
            onRedo,
      },
      child: prism.PrismScaffold(
        bar: const PreferredSize(
          preferredSize: Size.zero,
          child: SizedBox.shrink(),
        ),
        backgroundColor: scheme.surface,
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '编辑草稿',
                        style: prism.AppTextStyle.title2.of(context),
                      ),
                    ),
                    GlassIconAction(
                      buttonKey: const ValueKey('draft-quick-templates'),
                      tooltip: '常用模板',
                      icon: const GlyphIcon(ChatGlyphs.sparkle),
                      onPressed: () =>
                          setState(() => _quickTemplates = !_quickTemplates),
                    ),
                    const SizedBox(width: 6),
                    GlassChip(
                      key: const ValueKey('draft-editor-done'),
                      label: '完成',
                      glass: glass,
                      onTap: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 48,
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  primary: false,
                  scrollDirection: Axis.horizontal,
                  children: [
                    ListenableBuilder(
                      listenable: history,
                      builder: (context, _) => GlassToolGroup(
                        children: [
                          prism.IconButton(
                            key: const ValueKey('draft-editor-undo'),
                            icon: const GlyphIcon(Glyphs.chevronBack),
                            tooltip: '撤销编辑',
                            onPressed: history.canUndo ? onUndo : null,
                          ),
                          prism.IconButton(
                            key: const ValueKey('draft-editor-redo'),
                            icon: const GlyphIcon(Glyphs.chevronForward),
                            tooltip: '重做编辑',
                            onPressed: history.canRedo ? onRedo : null,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 7),
                    if (widget.onPasteImage != null)
                      GlassChip(
                        key: const ValueKey('draft-editor-paste-image'),
                        label: _pasting ? '正在添加' : '粘贴图片',
                        glass: glass,
                        onTap: _pasting ? null : _paste,
                      ),
                    GlassChip(
                      label: '粗体',
                      glass: glass,
                      onTap: () => _markup('**', '**'),
                    ),
                    GlassChip(
                      label: '列表',
                      glass: glass,
                      onTap: () => _markup('\n- ', ''),
                    ),
                    GlassChip(
                      label: '代码',
                      glass: glass,
                      onTap: () => _markup('\n```\n', '\n```\n'),
                    ),
                  ],
                ),
              ),
              if (_quickTemplates)
                SizedBox(
                  height: 45,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    primary: false,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    children: [
                      for (final template in PromptTemplateBook.presets.take(3))
                        Padding(
                          padding: const EdgeInsetsDirectional.only(end: 6),
                          child: GlassChip(
                            label: template.name,
                            glass: glass,
                            onTap: () => _insertTemplate(template),
                          ),
                        ),
                    ],
                  ),
                ),
              if (_pasteStatus case final status?) Text(status),
              if (_references.isNotEmpty)
                SizedBox(
                  height: 38,
                  child: ListView.separated(
                    primary: false,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    itemCount: _references.length,
                    separatorBuilder: (context, _) => const SizedBox(width: 10),
                    itemBuilder: (context, i) => Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        _references[i],
                        style: prism.AppTextStyle.caption1.of(context),
                      ),
                    ),
                  ),
                ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: prism.TextField(
                    key: const ValueKey('expanded-draft-input'),
                    controller: widget.controller,
                    expands: true,
                    maxLines: null,
                    minLines: null,
                    keyboardType: TextInputType.multiline,

                    decoration: const prism.InputDecoration(
                      border: prism.NoInputBorder(),
                      hintText: '输入消息',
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
