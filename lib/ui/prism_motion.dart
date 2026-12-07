import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:prism_ui/icons/icons.dart';

/// Keep the native Prism physics while respecting the system motion preference.
class ElasticControl extends StatelessWidget {
  const ElasticControl({super.key, this.enabled = true, required this.child});
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => MediaQuery.disableAnimationsOf(context)
      ? child
      : prism.ElasticPress(enabled: enabled, child: child);
}

/// A Prism fade-through arrival with a single live child. Outgoing chat lists
/// must not stay mounted: they would share the same ScrollController.
class PrismPresence extends StatefulWidget {
  const PrismPresence({
    super.key,
    required this.token,
    this.animateOnMount = false,
    required this.child,
  });
  final Object token;
  final bool animateOnMount;
  final Widget child;

  @override
  State<PrismPresence> createState() => _PrismPresenceState();
}

class _PrismPresenceState extends State<PrismPresence>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: prism.fadeTabDuration,
    value: widget.animateOnMount ? 0 : 1,
  );

  void _arrive() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _motion.value = 1;
    } else {
      _motion.forward(from: 0);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _motion.value = 1;
    } else if (_motion.value == 0 && !_motion.isAnimating) {
      _arrive();
    }
  }

  @override
  void didUpdateWidget(covariant PrismPresence oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.token != widget.token) _arrive();
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => prism.FadeThroughTransition(
    animation: _motion,
    secondaryAnimation: kAlwaysDismissedAnimation,
    child: widget.child,
  );
}

/// Product-specific symbols on Prism's 24-unit stroke glyph engine.
abstract final class ChatGlyphs {
  static const folder = Glyph([
    GlyphPath(
      'M4 6 H9 L11 8 H20 A1 1 0 0 1 21 9 V18 A1 1 0 0 1 20 19 H4 A1 1 0 0 1 3 18 V7 A1 1 0 0 1 4 6 Z',
      role: GlyphRole.line,
    ),
  ]);
  static const context = Glyph([
    GlyphPath(
      'M3 6 H21 M3 12 H21 M3 18 H21 M8 4 V8 M16 10 V14 M10 16 V20',
      role: GlyphRole.line,
    ),
  ]);
  static const reference = Glyph([
    GlyphPath(
      'M5 5 H11 V19 H5 Z M11 5 H17 V19 H11 M19 6 L22 18',
      role: GlyphRole.line,
    ),
  ]);
  static const chat = Glyph([
    GlyphPath(
      'M5 5 H19 A2 2 0 0 1 21 7 V15 A2 2 0 0 1 19 17 H11 L6 20 V17 H5 A2 2 0 0 1 3 15 V7 A2 2 0 0 1 5 5 Z M8 10 H16 M8 13 H13',
      role: GlyphRole.line,
    ),
  ]);
  static const add = Glyph([
    GlyphPath('M12 5 V19 M5 12 H19', role: GlyphRole.line),
  ]);
  static const edit = Glyph([
    GlyphPath(
      'M4 16 L15.5 4.5 A2.1 2.1 0 0 1 18.5 4.5 L19.5 5.5 A2.1 2.1 0 0 1 19.5 8.5 L8 20 H4 Z M13.5 6.5 L17.5 10.5',
      role: GlyphRole.line,
    ),
  ]);
  static const attachment = Glyph([
    GlyphPath(
      'M8 13 L14.5 6.5 A3 3 0 0 1 19 11 L10 20 A4.5 4.5 0 0 1 3.5 13.5 L12 5 M8 13 L6.5 14.5 A1.5 1.5 0 0 0 8.5 16.5 L16 9',
      role: GlyphRole.line,
    ),
  ]);
  static const camera = Glyph([
    GlyphPath(
      'M4 7 H8 L10 4 H14 L16 7 H20 A1 1 0 0 1 21 8 V18 A1 1 0 0 1 20 19 H4 A1 1 0 0 1 3 18 V8 A1 1 0 0 1 4 7 Z',
      role: GlyphRole.line,
    ),
    GlyphCircle(12, 13, 3.5),
  ]);
  static const send = Glyph([
    GlyphPath('M12 19 V5 M5 12 L12 5 L19 12', role: GlyphRole.line),
  ]);
  static const stop = Glyph([GlyphBox(6, 6, 18, 18, 3)]);
  static const history = Glyph([
    GlyphArc(12, 12, 8, -2.65, 5.8, role: GlyphRole.line),
    GlyphPath('M3 5 V10 H8 M12 7 V12 L16 14', role: GlyphRole.line),
  ]);
  static const settings = Glyph([
    GlyphPath('M4 7 H20 M4 12 H20 M4 17 H20', role: GlyphRole.line),
    GlyphCircle(8, 7, 2, solid: true),
    GlyphCircle(15, 12, 2, solid: true),
    GlyphCircle(10, 17, 2, solid: true),
  ]);
  static const sparkle = Glyph([
    GlyphPath(
      'M12 2 L14.7 9.3 L22 12 L14.7 14.7 L12 22 L9.3 14.7 L2 12 L9.3 9.3 Z',
    ),
  ]);
  static const thinking = Glyph([
    GlyphPath('M9 18 H15 M10 21 H14', role: GlyphRole.line),
    GlyphPath(
      'M8 15 C8 12 5 11 5 7.5 C5 4 8 2 12 2 C16 2 19 4 19 7.5 C19 11 16 12 16 15 Z',
    ),
  ]);
  static const globe = Glyph([
    GlyphCircle(12, 12, 9),
    GlyphPath(
      'M3 12 H21 M12 3 C6 7 6 17 12 21 M12 3 C18 7 18 17 12 21',
      role: GlyphRole.detail,
    ),
  ]);
}
