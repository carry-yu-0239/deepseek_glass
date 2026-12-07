import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/generation_overrides.dart';
import '../models/generation_settings.dart';
import '../ui/glass_chip.dart';
import '../ui/glass_segments.dart';
import '../ui/prism_motion.dart';

Future<GenerationOverrides?> showGenerationPreferences(
  BuildContext context, {
  required String title,
  required GenerationOverrides initial,
  required GenerationSettings Function(GenerationOverrides) resolve,
}) => prism.showFormSheet<GenerationOverrides>(
  context: context,
  builder: (_) => GenerationPreferencesSheet(
    title: title,
    initial: initial,
    resolve: resolve,
  ),
);

class GenerationPreferencesSheet extends StatefulWidget {
  const GenerationPreferencesSheet({
    super.key,
    required this.title,
    required this.initial,
    required this.resolve,
  });

  final String title;
  final GenerationOverrides initial;
  final GenerationSettings Function(GenerationOverrides) resolve;

  @override
  State<GenerationPreferencesSheet> createState() =>
      _GenerationPreferencesSheetState();
}

class _GenerationPreferencesSheetState
    extends State<GenerationPreferencesSheet> {
  late var _draft = widget.initial;

  Widget _field<T>(
    String title,
    String key,
    List<(T?, String)> values,
    T? selected,
  ) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: prism.AppTextStyle.footnote.of(context, emphasized: true),
        ),
        const SizedBox(height: 6),
        GlassChoices<T?>(
          key: ValueKey('conversation-setting-$key'),
          choices: [(null, '继承'), ...values],
          value: selected,
          onChanged: (choice) =>
              setState(() => _draft = _draft.set(key, choice)),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final effective = widget.resolve(_draft);
    final scheme = prism.Theme.of(context).colorScheme;
    final glass = prism.LiquidGlassStyle.pill(scheme);
    final changed = _draft != widget.initial;
    const options = [(true, '开启'), (false, '关闭')];
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 9, 18, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
          Text(widget.title, style: prism.AppTextStyle.title2.of(context)),
          const SizedBox(height: 4),
          Text(
            [
              effective.isPro ? 'Pro' : 'Flash',
              if (effective.thinking)
                switch (effective.effort) {
                  'low' => '低推理',
                  'max' => '最高推理',
                  _ => '高推理',
                }
              else
                '无推理',
              effective.search ? '联网' : '不联网',
            ].join(' · '),
            style: prism.AppTextStyle.footnote
                .of(context)
                .copyWith(color: scheme.onSurfaceVariant),
          ),
          _field('模型', 'model', const [
            ('deepseek-flash', 'Flash'),
            ('deepseek-v4-pro', 'Pro'),
          ], _draft.model),
          _field('推理', 'thinking', options, _draft.thinking),
          _field('推理强度', 'effort', const [
            ('low', '低'),
            ('high', '高'),
            ('max', '最高'),
          ], _draft.effort),
          _field('联网搜索', 'search', options, _draft.search),
          _field('阅读链接', 'readLinks', options, _draft.readLinks),
          _field('3 秒内撤销发送', 'undoSend', options, _draft.undoSend),
          const SizedBox(height: 14),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: Wrap(
              spacing: 8,
              runSpacing: 5,
              children: [
                GlassChip(
                  label: '取消',
                  glass: glass,
                  onTap: () => Navigator.pop(context),
                ),
                ElasticControl(
                  enabled: changed,
                  child: prism.FilledButton(
                    key: const ValueKey('conversation-settings-apply'),
                    onPressed: changed
                        ? () => Navigator.pop(context, _draft)
                        : null,
                    child: const Text('应用配置'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
