import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const double glassTabletBreakpoint = 760;
const double glassTabletMinHeight = 520;

bool useGlassSplitWorkspace(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  final safe = MediaQuery.viewPaddingOf(context);
  return size.width - safe.horizontal >= glassTabletBreakpoint &&
      size.height - safe.vertical >= glassTabletMinHeight;
}

bool useCompactGlassHeight(BuildContext context) =>
    MediaQuery.sizeOf(context).height -
        MediaQuery.viewPaddingOf(context).vertical <
    glassTabletMinHeight;

class GlassWorkspaceLayout extends StatelessWidget {
  const GlassWorkspaceLayout({
    super.key,
    required this.history,
    required this.conversation,
  });

  final Widget history;
  final Widget conversation;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;

    return LayoutBuilder(
      builder: (context, bounds) {
        final wide =
            useGlassSplitWorkspace(context) &&
            bounds.maxWidth >= glassTabletBreakpoint;
        final inset = wide ? 14.0 : 0.0;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wide)
              SizedBox(
                key: const ValueKey('tablet-history-pane'),
                width: (bounds.maxWidth * .30).clamp(240.0, 330.0),
                child: Padding(
                  padding: EdgeInsetsDirectional.fromSTEB(inset, 10, 4, 12),
                  child: prism.LiquidGlass(
                    borderRadius: prism.AppRadius.xl,
                    style: prism.LiquidGlassStyle.menu(scheme),
                    child: history,
                  ),
                ),
              ),
            Expanded(
              key: const ValueKey('conversation-workspace'),
              child: conversation,
            ),
          ],
        );
      },
    );
  }
}
