import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/appearance_settings.dart';
import 'appearance_scope.dart';

class GlassAppearanceBackdrop extends StatelessWidget {
  const GlassAppearanceBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final mode = GlassAppearanceScope.of(context).background;
    final dark = scheme.brightness == Brightness.dark;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : prism.fadeTabDuration;

    Color accent(Color color, double alpha) => color.withValues(alpha: alpha);
    Color tint(Color color, double alpha) =>
        Color.alphaBlend(accent(color, alpha), scheme.surface);
    final atmospheric = mode != AppearanceBackground.plain;
    final aurora = mode == AppearanceBackground.aurora;
    final strength = atmospheric ? (aurora ? .34 : .20) : 0.0;
    final fill = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        tint(scheme.primary, atmospheric ? .075 : 0),
        scheme.surface,
        tint(
          aurora ? scheme.tertiary : scheme.secondary,
          atmospheric ? .14 : 0,
        ),
      ],
    );

    return IgnorePointer(
      child: ExcludeSemantics(
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedContainer(
              duration: duration,
              decoration: BoxDecoration(color: scheme.surface, gradient: fill),
            ),
            AnimatedContainer(
              duration: duration,
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(.88, -.98),
                  radius: aurora ? .82 : .52,
                  colors: [
                    accent(scheme.primary, dark ? strength * .84 : strength),
                    accent(scheme.primary, strength * .26),
                    accent(scheme.primary, 0),
                  ],
                  stops: const [0, .53, 1],
                ),
              ),
            ),
            AnimatedContainer(
              duration: duration,
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: aurora
                      ? const Alignment(-.84, .09)
                      : const Alignment(-1.06, .79),
                  radius: aurora ? 1.04 : .62,
                  colors: [
                    accent(
                      aurora ? scheme.tertiary : scheme.secondary,
                      strength * .83,
                    ),
                    accent(scheme.secondary, strength * .26),
                    accent(scheme.secondary, 0),
                  ],
                  stops: const [0, .54, 1],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
