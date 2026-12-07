import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../ui/glass_chip.dart';

class GenerationTaskRow {
  const GenerationTaskRow({
    required this.id,
    required this.title,
    required this.detail,
    this.isActive = true,
    this.open,
    this.stop,
    this.stopLabel = '停止',
  });

  final String id, title, detail, stopLabel;
  final bool isActive;
  final VoidCallback? open, stop;
}

class GenerationTasksSheet extends StatefulWidget {
  const GenerationTasksSheet({super.key, required this.readRows});

  final List<GenerationTaskRow> Function() readRows;

  @override
  State<GenerationTasksSheet> createState() => _GenerationTasksSheetState();
}

class _GenerationTasksSheetState extends State<GenerationTasksSheet> {
  late final Timer _refresh;

  @override
  void initState() {
    super.initState();
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refresh.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.readRows();
    final active = rows.where((row) => row.isActive).length;
    final scheme = prism.Theme.of(context).colorScheme;
    final glass = prism.LiquidGlassStyle.pill(scheme);
    return SizedBox(
      height: (MediaQuery.sizeOf(context).height * .72)
          .clamp(250, 540)
          .toDouble(),
      child: Column(
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const prism.SheetDragHandle(),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '生成任务',
                    style: prism.AppTextStyle.title2.of(context),
                  ),
                ),
                Text(
                  '$active 项运行中',
                  style: prism.AppTextStyle.caption1.of(context),
                ),
              ],
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Text(
                      '暂无任务',
                      style: prism.AppTextStyle.callout.of(context),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                    itemCount: rows.length,
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      return Padding(
                        key: ValueKey('generation-task-${row.id}'),
                        padding: const EdgeInsets.only(bottom: 8),
                        child: prism.LiquidGlass(
                          style: prism.LiquidGlassStyle.regular(scheme),
                          borderRadius: prism.AppRadius.xl,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: row.open == null
                                        ? null
                                        : () {
                                            final open = row.open!;
                                            Navigator.of(context).pop();
                                            open();
                                          },
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          row.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: prism.AppTextStyle.headline.of(
                                            context,
                                          ),
                                        ),
                                        Text(
                                          row.detail,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: prism.AppTextStyle.footnote
                                              .of(context)
                                              .copyWith(
                                                color: scheme.onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                if (row.stop != null) ...[
                                  const SizedBox(width: 8),
                                  GlassChip(
                                    label: row.stopLabel,
                                    onTap: () {
                                      row.stop!();
                                      if (mounted) setState(() {});
                                    },
                                    glass: glass,
                                  ),
                                ],
                              ],
                            ),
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
