import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'prism_motion.dart';

class GlassChip extends StatelessWidget {
  const GlassChip({
    super.key,
    required this.label,
    required this.onTap,
    required this.glass,
  });
  final String label;
  final VoidCallback? onTap;
  final prism.LiquidGlassStyle glass;

  @override
  Widget build(BuildContext context) => ElasticControl(
    enabled: onTap != null,
    child: prism.TextButton(
      onPressed: onTap,
      style: prism.ButtonStyle.from(
        backgroundColor: prism.Colors.transparent,
        shape: prism.AppShape.full,
        foregroundColor: prism.Theme.of(context).colorScheme.onSurface,
        backgroundBuilder: prism.LiquidGlass.buttonBackground((_) => glass),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
        textStyle: prism.AppTextStyle.footnote.of(context),
      ),
      child: Text(label),
    ),
  );
}
