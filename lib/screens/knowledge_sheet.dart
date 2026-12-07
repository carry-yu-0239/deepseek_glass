import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/knowledge_entry.dart';

typedef KnowledgeChoice = ({KnowledgeEntry entry, bool quote});

class KnowledgeSheet extends StatefulWidget {
  const KnowledgeSheet({
    super.key,
    required this.entries,
    required this.isAvailable,
    required this.remove,
    this.canQuote,
  });

  final List<KnowledgeEntry> entries;
  final bool Function(KnowledgeEntry) isAvailable;
  final bool Function(KnowledgeEntry)? canQuote;
  final Future<void> Function(KnowledgeEntry) remove;

  @override
  State<KnowledgeSheet> createState() => _KnowledgeSheetState();
}

class _KnowledgeSheetState extends State<KnowledgeSheet> {
  late List<KnowledgeEntry> _entries = List.of(widget.entries);
  String _query = '';
  String? _removing, _notice;

  Future<void> _remove(KnowledgeEntry entry) async {
    if (_removing != null) return;
    setState(() {
      _removing = entry.id;
      _notice = null;
    });
    try {
      await widget.remove(entry);
      if (mounted) setState(() => _entries.remove(entry));
    } catch (_) {
      if (mounted) setState(() => _notice = '无法移除收藏');
    } finally {
      if (mounted) setState(() => _removing = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final rows = [
      for (final entry in _entries)
        if (_query.isEmpty ||
            (widget.isAvailable(entry) &&
                [
                  entry.title,
                  entry.quote.text,
                  ...entry.tags,
                ].any((value) => value.toLowerCase().contains(_query))))
          entry,
    ];
    return SizedBox(
      height: (MediaQuery.sizeOf(context).height * .74)
          .clamp(180, 620)
          .toDouble(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text('知识收藏', style: prism.AppTextStyle.title2.of(context)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: prism.SearchField(
              hintText: '搜索摘录或标签',
              onChanged: (value) =>
                  setState(() => _query = value.trim().toLowerCase()),
            ),
          ),
          if (_notice case final notice?)
            Padding(padding: const EdgeInsets.all(12), child: Text(notice)),
          Expanded(
            child: rows.isEmpty
                ? Center(child: Text(_query.isEmpty ? '暂无收藏' : '没有匹配的收藏'))
                : ListView.builder(
                    itemCount: rows.length,
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
                    itemBuilder: (context, i) {
                      final entry = rows[i];
                      final visible = widget.isAvailable(entry);
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(7, 8, 7, 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              visible ? entry.title : '原文不可用',
                              style: prism.AppTextStyle.headline.of(context),
                            ),
                            if (visible) ...[
                              Text(
                                entry.quote.text,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (entry.tags.isNotEmpty)
                                Text(
                                  entry.tags.join(' · '),
                                  style: prism.AppTextStyle.caption1
                                      .of(context)
                                      .copyWith(color: scheme.onSurfaceVariant),
                                ),
                            ],
                            Wrap(
                              children: [
                                if (visible)
                                  prism.TextButton(
                                    onPressed: () => Navigator.pop(context, (
                                      entry: entry,
                                      quote: false,
                                    )),
                                    child: const Text('看原文'),
                                  ),
                                if (visible &&
                                    (widget.canQuote?.call(entry) ?? false))
                                  prism.TextButton(
                                    onPressed: () => Navigator.pop(context, (
                                      entry: entry,
                                      quote: true,
                                    )),
                                    child: const Text('引用到对话'),
                                  ),
                                prism.TextButton(
                                  onPressed: _removing == null
                                      ? () => _remove(entry)
                                      : null,
                                  child: const Text('移除'),
                                ),
                              ],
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
}

Future<({String title, List<String> tags})?> editKnowledgeMetadata(
  BuildContext context,
  String suggestion,
) => prism.showFormSheet(
  context: context,
  builder: (_) => _KnowledgeMetadata(suggestion: suggestion),
);

class _KnowledgeMetadata extends StatefulWidget {
  const _KnowledgeMetadata({required this.suggestion});
  final String suggestion;

  @override
  State<_KnowledgeMetadata> createState() => _KnowledgeMetadataState();
}

class _KnowledgeMetadataState extends State<_KnowledgeMetadata> {
  late final _title = TextEditingController(text: widget.suggestion);
  final _tags = TextEditingController();

  @override
  void dispose() {
    _title.dispose();
    _tags.dispose();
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
        Text('收藏知识', style: prism.AppTextStyle.title2.of(context)),
        const SizedBox(height: 8),
        prism.TextField(
          controller: _title,
          decoration: const prism.InputDecoration(hintText: '标题'),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        prism.TextField(
          controller: _tags,
          decoration: const prism.InputDecoration(hintText: '标签，用逗号分隔'),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: prism.FilledButton(
            onPressed: _title.text.trim().isEmpty
                ? null
                : () => Navigator.pop(context, (
                    title: _title.text.trim(),
                    tags: _tags.text.split(RegExp(r'[,，、]')),
                  )),
            child: const Text('收藏'),
          ),
        ),
      ],
    ),
  );
}
