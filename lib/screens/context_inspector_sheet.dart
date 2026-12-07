import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/context_selection.dart';
import '../ui/glass_chip.dart';
import '../ui/glass_segments.dart';

class ContextInspectorSheet extends StatefulWidget {
  const ContextInspectorSheet({
    super.key,
    required this.excluded,
    required this.available,
    required this.estimate,
    required this.fixedRows,
  });

  final Set<ContextSource> excluded;
  final Map<ContextSource, String> available;
  final int? Function(Set<ContextSource>) estimate;
  final List<String> fixedRows;

  @override
  State<ContextInspectorSheet> createState() => _ContextInspectorSheetState();
}

class _ContextInspectorSheetState extends State<ContextInspectorSheet> {
  late final _excluded = {...widget.excluded};
  @override
  Widget build(BuildContext context) {
    final total = widget.estimate(_excluded);
    final glass = prism.LiquidGlassStyle.pill(
      prism.Theme.of(context).colorScheme,
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
          Text('本轮上下文', style: prism.AppTextStyle.title2.of(context)),
          const SizedBox(height: 6),
          Text(
            total == null ? '已选内容可能超出输入上限' : '目前约 $total Token',
            style: prism.AppTextStyle.headline.of(context),
          ),
          const SizedBox(height: 4),
          const Text('本地估算 · 检索内容待发送时确定'),
          for (final row in widget.fixedRows)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(row, style: prism.AppTextStyle.footnote.of(context)),
            ),
          for (final entry in widget.available.entries)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('${entry.key.label} · ${entry.value}'),
                  const SizedBox(height: 5),
                  GlassChoices<bool>(
                    key: ValueKey(('context-selection', entry.key)),
                    choices: const [(true, '带入'), (false, '本轮排除')],
                    value: !_excluded.contains(entry.key),
                    onChanged: (include) => setState(() {
                      if (include) {
                        _excluded.remove(entry.key);
                      } else {
                        _excluded.add(entry.key);
                      }
                    }),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 18),
          GlassChip(
            key: const ValueKey('context-inspector-apply'),
            label: '应用到本轮',
            glass: glass,
            onTap: () => Navigator.of(context).pop(Set.unmodifiable(_excluded)),
          ),
        ],
      ),
    );
  }
}
