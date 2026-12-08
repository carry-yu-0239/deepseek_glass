import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/generation_overrides.dart';
import '../models/generation_settings.dart';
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
  ) => _PreferenceRow(
    title: title,
    child: _ChoiceTrack<T?>(
      key: ValueKey('conversation-setting-$key'),
      title: title,
      choices: [(null, '继承'), ...values],
      value: selected,
      onChanged: (choice) => setState(() => _draft = _draft.set(key, choice)),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final effective = widget.resolve(_draft);
    final scheme = prism.Theme.of(context).colorScheme;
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
          _PreferenceRow(
            title: '推理强度',
            child: _EffortTrack(
              key: const ValueKey('conversation-setting-effort'),
              value: _draft.effort,
              inherited: effective.effort,
              onChanged: (choice) =>
                  setState(() => _draft = _draft.set('effort', choice)),
            ),
          ),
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
                prism.TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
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

// Give the controls their own column on wide sheets. On narrow windows,
// or with larger system text, the labels sit above full-width controls.
class _PreferenceRow extends StatelessWidget {
  const _PreferenceRow({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final label = Text(
      title,
      style: prism.AppTextStyle.footnote.of(context, emphasized: true),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
          if (constraints.maxWidth >= 340 && scale <= 1.25) {
            return Row(
              children: [
                SizedBox(width: 116, child: label),
                const SizedBox(width: 10),
                Expanded(child: child),
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [label, const SizedBox(height: 4), child],
          );
        },
      ),
    );
  }
}

class _ChoiceTrack<T> extends StatelessWidget {
  const _ChoiceTrack({
    super.key,
    required this.title,
    required this.choices,
    required this.value,
    required this.onChanged,
  });

  final String title;
  final List<(T, String)> choices;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    return Semantics(
      label: title,
      container: true,
      explicitChildNodes: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final style = prism.AppTextStyle.subheadline.of(
            context,
            emphasized: true,
          );
          final textDirection = Directionality.of(context);
          final segmentWidth = (constraints.maxWidth - 8) / choices.length;
          final fits = choices.every((choice) {
            final painter = TextPainter(
              text: TextSpan(text: choice.$2, style: style),
              textDirection: textDirection,
              textScaler: scaler,
              maxLines: 1,
            )..layout();
            final insideTrack =
                painter.width + 8 <= segmentWidth && painter.height <= 36;
            painter.dispose();
            return insideTrack;
          });
          if (fits) {
            return prism.SegmentedControl<T>(
              segments: choices,
              value: value,
              onChanged: onChanged,
            );
          }

          // Prism's segmented control has a fixed height. Keep labels intact
          // at accessibility text sizes, still sharing a single quiet base.
          return DecoratedBox(
            decoration: ShapeDecoration(
              color: scheme.surfaceContainerHighest,
              shape: prism.AppShape.lg,
            ),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (option, label) in choices)
                    prism.PressSurface(
                      shape: prism.AppShape.md,
                      fill: option == value
                          ? scheme.primary
                          : const Color(0x00000000),
                      selected: option == value,
                      foreground: option == value
                          ? scheme.onPrimary
                          : scheme.onSurfaceVariant,
                      textStyle: style,
                      minimum: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      onPressed: () => onChanged(option),
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(label),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _EffortTrack extends StatefulWidget {
  const _EffortTrack({
    super.key,
    required this.value,
    required this.inherited,
    required this.onChanged,
  });

  final String? value;
  final String inherited;
  final ValueChanged<String?> onChanged;

  @override
  State<_EffortTrack> createState() => _EffortTrackState();
}

class _EffortTrackState extends State<_EffortTrack> {
  static const _stops = <(String?, String)>[
    (null, '继承'),
    ('low', '低'),
    ('high', '高'),
    ('max', '最高'),
  ];
  bool _focused = false;

  void _select(int index) {
    final value = _stops[index.clamp(0, _stops.length - 1)].$1;
    if (value != widget.value) widget.onChanged(value);
  }

  String _label(int index) {
    final (value, label) = _stops[index];
    if (value != null) return label;
    final effective = _stops.firstWhere(
      (stop) => stop.$1 == widget.inherited,
      orElse: () => _stops[2],
    );
    return '$label（${effective.$2}）';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final found = _stops.indexWhere((stop) => stop.$1 == widget.value);
    final index = found < 0 ? 0 : found;
    final more = index < _stops.length - 1;
    final less = index > 0;
    final marks = prism.AppTextStyle.caption1.of(context);

    // Prism's generic slider announces a percentage. Publish meaningful
    // option names instead while keeping the native drag and keyboard actions.
    return Focus(
      skipTraversal: true,
      onFocusChange: (focused) => setState(() => _focused = focused),
      child: Semantics(
        container: true,
        excludeSemantics: true,
        label: '推理强度',
        value: _label(index),
        slider: true,
        focusable: true,
        focused: _focused,
        enabled: true,
        increasedValue: more ? _label(index + 1) : null,
        decreasedValue: less ? _label(index - 1) : null,
        onIncrease: more ? () => _select(index + 1) : null,
        onDecrease: less ? () => _select(index - 1) : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            prism.Slider(
              key: const ValueKey('conversation-effort-slider'),
              value: index.toDouble(),
              max: (_stops.length - 1).toDouble(),
              divisions: _stops.length - 1,
              onChanged: (value) => _select(value.round()),
              shape: _EffortSliderShape(
                active: scheme.primary,
                track: scheme.onSurfaceVariant.withValues(alpha: .18),
                mark: scheme.onSurfaceVariant.withValues(alpha: .66),
                focused:
                    _focused &&
                    FocusManager.instance.highlightMode ==
                        FocusHighlightMode.traditional,
              ),
            ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < _stops.length; i++)
                  Expanded(
                    child: Text(
                      _stops[i].$2,
                      textAlign: switch (i) {
                        0 => TextAlign.start,
                        3 => TextAlign.end,
                        _ => TextAlign.center,
                      },
                      style: marks.copyWith(
                        fontWeight: i == index ? FontWeight.w700 : null,
                        color: i == index
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _EffortSliderShape extends prism.SliderShape {
  const _EffortSliderShape({
    required this.active,
    required this.track,
    required this.mark,
    required this.focused,
  });

  final Color active, track, mark;
  final bool focused;

  @override
  double get height => 44;

  @override
  double get thumbInset => 10;

  @override
  void paint(
    Canvas canvas,
    Size size, {
    required double value,
    required double activation,
    required bool enabled,
    required int? divisions,
    required TextDirection textDirection,
  }) {
    final centerY = size.height / 2;
    final extent = size.width - thumbInset * 2;
    if (extent <= 0) return;
    double x(double t) =>
        thumbInset + extent * (textDirection == TextDirection.ltr ? t : 1 - t);
    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 5
      ..color = track;
    canvas.drawLine(Offset(x(0), centerY), Offset(x(1), centerY), paint);
    paint.color = active;
    if (value > 0) {
      canvas.drawLine(Offset(x(0), centerY), Offset(x(value), centerY), paint);
    }
    final count = divisions ?? 0;
    for (var i = 0; i <= count; i++) {
      final t = count == 0 ? 0.0 : i / count;
      if (t < value) continue;
      paint.color = mark;
      canvas.drawCircle(Offset(x(t), centerY), 1.6, paint);
    }
    final thumb = Offset(x(value), centerY);
    if (focused) {
      canvas.drawCircle(
        thumb,
        12,
        Paint()..color = active.withValues(alpha: .20),
      );
    }
    canvas.drawCircle(thumb, 7 + activation * 2, Paint()..color = active);
  }
}
