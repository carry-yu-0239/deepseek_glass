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
    final scheme = prism.Theme.of(context).colorScheme;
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
                child: prism.LiquidGlass(
                  style: option == value
                      ? prism.LiquidGlassStyle.tinted(scheme, scheme.primary)
                      : prism.LiquidGlassStyle.pill(scheme),
                  borderRadius: prism.AppRadius.full,
                  child: ElasticControl(
                    child: prism.PressSurface(
                      shape: prism.AppShape.full,
                      fill: scheme.surface.withValues(alpha: .03),
                      side: BorderSide(
                        color:
                            (option == value
                                    ? scheme.onPrimary
                                    : scheme.outline)
                                .withValues(alpha: .20),
                      ),
                      selected: option == value,
                      tapTarget: const Size(44, 44),
                      minimum: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 8,
                      ),
                      onPressed: () => onChanged(option),
                      child: Center(
                        child: Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: normalText.copyWith(
                            color: option == value
                                ? scheme.onPrimary
                                : scheme.onSurface,
                            fontWeight: option == value
                                ? FontWeight.w600
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
