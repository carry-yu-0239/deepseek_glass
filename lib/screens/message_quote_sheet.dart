import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/message_quote.dart';
import '../ui/glass_chip.dart';

Future<TextRange?> showMessageQuoteSheet(
  BuildContext context,
  String text, {
  bool saving = false,
}) => prism.showFormSheet<TextRange>(
  context: context,
  builder: (_) => _MessageQuoteSheet(text: text, saving: saving),
);

class _MessageQuoteSheet extends StatelessWidget {
  const _MessageQuoteSheet({required this.text, required this.saving});
  final String text;
  final bool saving;

  @override
  Widget build(BuildContext context) {
    final glass = prism.LiquidGlassStyle.pill(
      prism.Theme.of(context).colorScheme,
    );
    final whole = text.runes.length <= MessageQuote.maxRunes;
    return SizedBox(
      height: (MediaQuery.sizeOf(context).height * .74)
          .clamp(180, 600)
          .toDouble(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(
              saving ? '选择收藏片段' : '引用追问',
              style: prism.AppTextStyle.title2.of(context),
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: prism.SelectableText(
                text,
                key: const ValueKey('quote-selectable-source'),
                contextMenuBuilder: (context, editable) {
                  final selection = editable.textEditingValue.selection;
                  if (!selection.isValid ||
                      selection.isCollapsed ||
                      selection.end > text.length ||
                      selection.textInside(text).trim().isEmpty ||
                      selection.textInside(text).runes.length >
                          MessageQuote.maxRunes) {
                    return prism.TextSelectionMenu.editableText(
                      context,
                      editable,
                    );
                  }
                  final anchors = editable.contextMenuAnchors;
                  return CustomSingleChildLayout(
                    delegate: TextSelectionToolbarLayoutDelegate(
                      anchorAbove: anchors.primaryAnchor,
                      anchorBelow:
                          anchors.secondaryAnchor ?? anchors.primaryAnchor,
                    ),
                    child: prism.LiquidGlass(
                      style: glass,
                      borderRadius: prism.AppRadius.full,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          prism.TextButton(
                            onPressed: () => editable.copySelection(
                              SelectionChangedCause.toolbar,
                            ),
                            child: const Text('复制'),
                          ),
                          prism.TextButton(
                            key: const ValueKey('quote-use-selected-range'),
                            onPressed: () {
                              ContextMenuController.removeAny();
                              Navigator.of(context).pop(
                                TextRange(
                                  start: selection.start,
                                  end: selection.end,
                                ),
                              );
                            },
                            child: Text(saving ? '收藏选中' : '引用选中'),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
            child: GlassChip(
              key: const ValueKey('quote-use-selection'),
              label: whole ? (saving ? '收藏整段' : '引用整段') : '请选择片段',
              glass: glass,
              onTap: whole
                  ? () => Navigator.of(
                      context,
                    ).pop(TextRange(start: 0, end: text.length))
                  : null,
            ),
          ),
        ],
      ),
    );
  }
}
