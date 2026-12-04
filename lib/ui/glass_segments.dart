import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'prism_motion.dart';

class GlassChoices<T> extends StatelessWidget {
  const GlassChoices({
    super.key,
    required this.choices,
    required this.value,
    required this.onChanged,
  });

  final List<(T, String)> choices;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final normalText = prism.AppTextStyle.footnote.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 5.0;
        final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
        final columns = constraints.maxWidth >= choices.length * 66 * scale
            ? choices.length
            : 2;
        final width = ((constraints.maxWidth - (columns - 1) * gap) / columns)
            .floorToDouble();

        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final (option, title) in choices)
              SizedBox(
                width: width,
                child: _GlassChoice(
                  key: ValueKey(option),
                  title: title,
                  normalText: normalText,
                  selected: option == value,
                  onPressed: () => onChanged(option),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _GlassChoice extends StatelessWidget {
  const _GlassChoice({
    super.key,
    required this.title,
    required this.normalText,
    required this.selected,
    required this.onPressed,
  });

  final String title;
  final TextStyle normalText;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final plain = prism.LiquidGlassStyle.pill(scheme);
    final tinted = prism.LiquidGlassStyle.tinted(scheme, scheme.primary);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: selected ? 1.0 : 0.0),
      duration: reduced ? Duration.zero : prism.fadeTabDuration,
      curve: prism.fadeTabCurve,
      child: Center(
        child: AnimatedDefaultTextStyle(
          duration: reduced ? Duration.zero : prism.fadeTabDuration,
          curve: prism.fadeTabCurve,
          style: normalText.copyWith(
            color: selected ? scheme.onPrimary : scheme.onSurface,
            fontWeight: selected ? FontWeight.w600 : null,
          ),
          child: Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
        ),
      ),
      builder: (context, selection, child) => prism.LiquidGlass(
        style: prism.LiquidGlassStyle.lerp(plain, tinted, selection),
        borderRadius: prism.AppRadius.full,
        child: ElasticControl(
          child: prism.PressSurface(
            shape: prism.AppShape.full,
            fill: scheme.surface.withValues(alpha: .03),
            side: BorderSide(
              color: Color.lerp(
                scheme.outline,
                scheme.onPrimary,
                selection,
              )!.withValues(alpha: .20),
            ),
            selected: selected,
            tapTarget: const Size(44, 44),
            minimum: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 8),
            onPressed: onPressed,
            child: child!,
          ),
        ),
      ),
    );
  }
}
