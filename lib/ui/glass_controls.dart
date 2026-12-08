import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/appearance_settings.dart';
import 'appearance_scope.dart';
import 'prism_motion.dart';

/// App-level styling for native Prism buttons. The press surface still owns
/// focus, keyboard activation, semantics, and gesture cancellation.
class GlassIconAction extends StatelessWidget {
  const GlassIconAction({
    super.key,
    this.buttonKey,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.primary = false,
    this.size = prism.TonalButtonSize.bar,
  });
  final Key? buttonKey;
  final String tooltip;
  final Widget icon;
  final VoidCallback? onPressed;
  final bool primary;
  final prism.TonalButtonSize size;

  @override
  Widget build(BuildContext context) {
    final button = primary
        ? prism.IconButton.filled(
            key: buttonKey,
            tooltip: tooltip,
            icon: icon,
            onPressed: onPressed,
          )
        : prism.IconButton(
            key: buttonKey,
            tooltip: tooltip,
            icon: icon,
            onPressed: onPressed,
          );
    final glass = prism.LiquidGlassScope.of(context);
    if (MediaQuery.disableAnimationsOf(context)) {
      // Keep a static pane without Tonal's hover/lift and the elastic layer.
      return prism.LiquidGlass(
        style: primary
            ? prism.LiquidGlassStyle.tinted(
                prism.Theme.of(context).colorScheme,
                prism.Theme.of(context).colorScheme.primary,
              )
            : prism.LiquidGlassStyle.pill(prism.Theme.of(context).colorScheme),
        borderRadius: prism.AppRadius.full,
        child: button,
      );
    }
    return prism.TonalButtonTheme(
      glass: glass,
      size: size,
      child: ElasticControl(enabled: onPressed != null, child: button),
    );
  }
}

class GlassToolGroup extends StatelessWidget {
  const GlassToolGroup({
    super.key,
    required this.children,
    this.size = prism.TonalButtonSize.bar,
    this.fused = false,
  });
  final List<Widget> children;
  final prism.TonalButtonSize size;
  final bool fused;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    if (MediaQuery.disableAnimationsOf(context)) {
      return prism.LiquidGlass(
        style: prism.LiquidGlassStyle.pill(scheme),
        borderRadius: prism.AppRadius.full,
        child: Row(mainAxisSize: MainAxisSize.min, children: children),
      );
    }
    final glass = prism.LiquidGlassScope.of(context);
    final group = prism.TonalButtonTheme(
      glass: glass,
      child: prism.TonalButtonGroup(size: size, children: children),
    );
    if (!fused || !glass) return group;
    return prism.GooSurface(
      glass: prism.LiquidGlassStyle.pill(scheme),
      color: scheme.surfaceContainerHighest,
      child: group,
    );
  }
}

class GlassActionMenu extends StatelessWidget {
  const GlassActionMenu({
    super.key,
    this.buttonKey,
    required this.tooltip,
    required this.items,
    this.glyph = Glyphs.more,
    this.enabled = true,
    this.quiet = false,
  });

  final Key? buttonKey;
  final String tooltip;
  final List<prism.PopupMenuItem> items;
  final Glyph glyph;
  final bool enabled;

  /// Use Prism's flat press surface to avoid a glass layer on every reply.
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    Widget trigger(VoidCallback? onPressed) => prism.IconButton(
      key: buttonKey,
      tooltip: tooltip,
      icon: GlyphIcon(glyph, size: quiet ? 19 : null),
      onPressed: enabled ? onPressed : null,
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      if (quiet) return trigger(() => _staticMenu(context, tooltip, items));
      return GlassIconAction(
        buttonKey: buttonKey,
        tooltip: tooltip,
        icon: GlyphIcon(glyph),
        onPressed: enabled ? () => _staticMenu(context, tooltip, items) : null,
      );
    }
    final anchor = ElasticControl(
      enabled: enabled,
      child: prism.PopupAnchor(
        targetBuilder: trigger,
        popupBuilder: (_) => prism.PopupMenu(items: items),
      ),
    );
    if (quiet) return anchor;
    return prism.TonalButtonTheme(
      glass: prism.LiquidGlassScope.of(context),
      child: anchor,
    );
  }

  /// Reduced-motion fallback: a static sheet entry point, with native controls
  /// and the same accessible action labels and submenus as the anchored menu.
  Future<void> _staticMenu(
    BuildContext context,
    String title,
    List<prism.PopupMenuItem> entries,
  ) async {
    final chosen = await prism.showFormSheet<prism.PopupMenuItem>(
      context: context,
      builder: (sheet) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 10, bottom: 6),
              child: Text(title, style: prism.AppTextStyle.headline.of(sheet)),
            ),
            for (final (index, entry) in entries.indexed) ...[
              if (index > 0 && entry.section != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  child: SizedBox(
                    height: 1,
                    child: ColoredBox(
                      color: prism.Theme.of(sheet).colorScheme.outlineVariant,
                    ),
                  ),
                ),
              if (entry.section?.title case final label?)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 4, 10, 2),
                  child: Text(
                    label,
                    style: prism.AppTextStyle.caption1.of(sheet),
                  ),
                ),
              prism.TextButton(
                style: entry.danger
                    ? prism.ButtonStyle(
                        foregroundColor: WidgetStateProperty.resolveWith(
                          (states) => states.contains(WidgetState.disabled)
                              ? null
                              : prism.Theme.of(sheet).colorScheme.error,
                        ),
                      )
                    : null,
                onPressed: entry.onPressed == null && entry.subItems.isEmpty
                    ? null
                    : () => Navigator.pop(sheet, entry),
                child: Row(
                  children: [
                    if (entry.glyph case final glyph?) ...[
                      GlyphIcon(glyph, size: 20),
                      const SizedBox(width: 9),
                    ] else
                      const SizedBox(width: 29),
                    Expanded(child: Text(entry.label)),
                    if (entry.checked == true)
                      const GlyphIcon(Glyphs.check, size: 17),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
    if (chosen == null || !context.mounted) return;
    if (chosen.subItems.isNotEmpty) {
      await _staticMenu(context, chosen.label, chosen.subItems);
    } else {
      chosen.onPressed?.call();
    }
  }
}

class GlassPhoneDock extends StatelessWidget {
  const GlassPhoneDock({
    super.key,
    required this.visible,
    required this.index,
    required this.onSelected,
  });
  final bool visible;
  final int index;
  final ValueChanged<int> onSelected;

  static const destinations = [
    prism.NavigationDockDestination(glyph: ChatGlyphs.history, label: '历史'),
    prism.NavigationDockDestination(glyph: ChatGlyphs.chat, label: '对话'),
    prism.NavigationDockDestination(glyph: ChatGlyphs.settings, label: '设置'),
  ];

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    // Prism's native dock emits its own vibration; a silent tab strip honors
    // the explicit in-app Off setting without introducing extra vibrations.
    final silent =
        GlassAppearanceScope.of(context).haptics == AppearanceHaptics.off;
    final dock = reduced || silent
        ? _plain(context)
        : prism.NavigationDock(
            key: const ValueKey('native-chat-dock'),
            destinations: destinations,
            selectedIndex: index,
            onSelected: onSelected,
          );
    if (reduced) return visible ? dock : const SizedBox.shrink();
    return prism.AnimatedVisibility.bottomNavigation(
      visible: visible,
      child: prism.BarItemPresence.held(child: dock),
    );
  }

  Widget _plain(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final height = prism.NavigationDock.heightOf(context);
    return Center(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: prism.NavigationDock.insetOf(context) - height,
        ),
        child: prism.LiquidGlass(
          style: prism.LiquidGlassStyle.pill(scheme),
          borderRadius: prism.AppRadius.full,
          child: SizedBox(
            height: height,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < destinations.length; i++)
                  prism.PressSurface(
                    selected: i == index,
                    shape: prism.AppShape.full,
                    fill: i == index
                        ? scheme.primary.withValues(alpha: .20)
                        : prism.Colors.transparent,
                    tapTarget: const Size(72, 44),
                    onPressed: () => onSelected(i),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          GlyphIcon(destinations[i].glyph, size: 20),
                          const SizedBox(width: 6),
                          Text(destinations[i].label),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
