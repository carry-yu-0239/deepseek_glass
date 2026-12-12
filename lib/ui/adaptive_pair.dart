import 'package:flutter/widgets.dart';

/// Keeps both controls mounted across rotation, including focused search fields.
class AdaptivePair extends StatelessWidget {
  const AdaptivePair({
    super.key,
    required this.first,
    required this.second,
    this.minWidth = 500,
  });
  final Widget first, second;
  final double minWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final horizontal =
          bounds.maxWidth >=
          minWidth * MediaQuery.textScalerOf(context).scale(14) / 14;
      final fit = horizontal ? FlexFit.tight : FlexFit.loose;
      return Flex(
        direction: horizontal ? Axis.horizontal : Axis.vertical,
        crossAxisAlignment: horizontal
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: horizontal ? 14 : 8,
        children: [
          Flexible(fit: fit, child: first),
          Flexible(fit: fit, child: second),
        ],
      );
    },
  );
}
