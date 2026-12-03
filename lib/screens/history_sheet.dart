import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:prism_ui/icons/icons.dart';
import '../models/chat_message.dart';
import '../ui/prism_motion.dart';

class HistorySheet extends StatefulWidget {
  const HistorySheet({
    required this.sessions,
    required this.active,
    required this.rename,
    required this.remove,
  });
  final List<ChatSession> sessions;
  final ChatSession active;
  final Future<void> Function(ChatSession session) rename, remove;
  @override
  State<HistorySheet> createState() => HistorySheetState();
}

class HistorySheetState extends State<HistorySheet> {
  String _query = '';
  ChatSession? _options;
  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final query = _query.trim().toLowerCase();
    final entries = widget.sessions
        .where(
          (session) =>
              query.isEmpty ||
              session.title.toLowerCase().contains(query) ||
              session.messages.any(
                (message) => message.content.toLowerCase().contains(query),
              ),
        )
        .toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (prism.ScaffoldSurface.of(context).hasDragHandle)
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
              prism.IconButton(
                tooltip: '关闭',
                icon: const GlyphIcon(Glyphs.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: prism.SearchField(
            hintText: '搜索对话',
            onChanged: (query) => setState(() => _query = query),
          ),
        ),
        if (entries.isEmpty)
          const Padding(padding: EdgeInsets.all(20), child: Text('没有匹配的对话')),
        Flexible(
          child: prism.PrismListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
            itemCount: entries.length,
            itemBuilder: (_, index) {
              final session = entries[index];
              final selected = identical(session, widget.active);
              return Column(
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
                          onPressed: () => Navigator.pop(context, session),
                          child: prism.ListRow(
                            title: Text(
                              session.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                      prism.IconButton(
                        tooltip: '对话选项',
                        icon: const GlyphIcon(ChatGlyphs.settings),
                        onPressed: () => setState(
                          () => _options = identical(_options, session)
                              ? null
                              : session,
                        ),
                      ),
                    ],
                  ),
                  if (identical(session, _options))
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        prism.TextButton(
                          child: const Text('重命名'),
                          onPressed: () async {
                            await widget.rename(session);
                            if (mounted) setState(() => _options = null);
                          },
                        ),
                        prism.TextButton(
                          child: const Text('删除'),
                          onPressed: () async {
                            await widget.remove(session);
                            if (mounted) setState(() => _options = null);
                          },
                        ),
                      ],
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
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
