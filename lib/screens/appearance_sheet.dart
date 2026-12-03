import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/appearance_settings.dart';
import '../ui/appearance_scope.dart';

Future<void> showGlassAppearance(BuildContext context) async {
  if (GlassAppearanceScope.read(context) == null) return;
  await prism.showFormSheet<void>(
    context: context,
    builder: (_) => const GlassAppearanceSheet(),
  );
}

class GlassAppearanceSheet extends StatefulWidget {
  const GlassAppearanceSheet({super.key});

  @override
  State<GlassAppearanceSheet> createState() => _GlassAppearanceSheetState();
}

class _GlassAppearanceSheetState extends State<GlassAppearanceSheet> {
  bool _saveError = false;

  Future<void> _set(
    AppearanceSettings Function(AppearanceSettings) update, {
    bool previewHaptics = false,
  }) async {
    final controller = GlassAppearanceScope.read(context);
    if (controller == null) return;
    final next = update(controller.value);
    if (controller.value.sameAs(next)) return;
    if (_saveError) setState(() => _saveError = false);
    if (!previewHaptics) playGlassFeedback(context);
    try {
      await Future.wait([
        controller.set(next),
        if (previewHaptics) playGlassFeedbackLevel(next.haptics, primary: true),
      ]);
    } catch (_) {
      if (mounted) setState(() => _saveError = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = GlassAppearanceScope.of(context);
    final scheme = prism.Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;

    return SafeArea(
      top: false,
      bottom: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const prism.SheetDragHandle(),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 10, 10, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '外观',
                    style: prism.AppTextStyle.title2.of(context),
                  ),
                ),
                prism.IconButton(
                  key: const ValueKey('close-appearance'),
                  tooltip: '关闭',
                  icon: const GlyphIcon(Glyphs.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _AppearanceGroup(
                    title: '主题',
                    child: prism.SegmentedControl<AppearanceTheme>(
                      key: const ValueKey('appearance-theme'),
                      segments: const [
                        (AppearanceTheme.system, '跟随系统'),
                        (AppearanceTheme.light, '浅色'),
                        (AppearanceTheme.dark, '深色'),
                      ],
                      value: settings.theme,
                      onChanged: (theme) =>
                          _set((value) => value.copyWith(theme: theme)),
                    ),
                  ),
                  _AppearanceGroup(
                    title: '主题色',
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        for (final accent in AppearanceAccent.values)
                          _AccentTile(
                            accent: accent,
                            color: dark ? accent.seeds.$2 : accent.seeds.$1,
                            selected: accent == settings.accent,
                            onTap: () =>
                                _set((value) => value.copyWith(accent: accent)),
                          ),
                      ],
                    ),
                  ),
                  _AppearanceGroup(
                    title: '液态玻璃',
                    child: prism.SegmentedControl<AppearanceGlass>(
                      key: const ValueKey('appearance-glass'),
                      segments: const [
                        (AppearanceGlass.off, '关闭'),
                        (AppearanceGlass.standard, '标准'),
                        (AppearanceGlass.ultra, '高质量'),
                      ],
                      value: settings.glass,
                      onChanged: (glass) =>
                          _set((value) => value.copyWith(glass: glass)),
                    ),
                  ),
                  _AppearanceGroup(
                    title: '背景',
                    child: prism.SegmentedControl<AppearanceBackground>(
                      key: const ValueKey('appearance-background'),
                      segments: const [
                        (AppearanceBackground.ambient, '雾光'),
                        (AppearanceBackground.aurora, '极光'),
                        (AppearanceBackground.plain, '纯色'),
                      ],
                      value: settings.background,
                      onChanged: (background) => _set(
                        (value) => value.copyWith(background: background),
                      ),
                    ),
                  ),
                  _AppearanceGroup(
                    title: '字号',
                    child: prism.SegmentedControl<AppearanceFont>(
                      key: const ValueKey('appearance-font'),
                      segments: const [
                        (AppearanceFont.compact, '小'),
                        (AppearanceFont.system, '系统'),
                        (AppearanceFont.large, '大'),
                        (AppearanceFont.extraLarge, '特大'),
                      ],
                      value: settings.font,
                      onChanged: (font) =>
                          _set((value) => value.copyWith(font: font)),
                    ),
                  ),
                  _AppearanceGroup(
                    title: '触觉反馈',
                    child: prism.SegmentedControl<AppearanceHaptics>(
                      key: const ValueKey('appearance-haptic'),
                      segments: const [
                        (AppearanceHaptics.off, '关闭'),
                        (AppearanceHaptics.soft, '轻'),
                        (AppearanceHaptics.standard, '标准'),
                        (AppearanceHaptics.strong, '强'),
                      ],
                      value: settings.haptics,
                      onChanged: (haptics) => _set(
                        (value) => value.copyWith(haptics: haptics),
                        previewHaptics: true,
                      ),
                    ),
                  ),
                  if (_saveError)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(0, 2, 0, 8),
                      child: Text(
                        '外观保存失败',
                        style: prism.AppTextStyle.footnote
                            .of(context)
                            .copyWith(color: scheme.error),
                      ),
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: prism.TextButton(
                      onPressed: () => _set((_) => const AppearanceSettings()),
                      child: const Text('恢复默认'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AppearanceGroup extends StatelessWidget {
  const _AppearanceGroup({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: prism.LiquidGlass(
        style: prism.LiquidGlassStyle.menu(scheme),
        borderRadius: prism.AppRadius.lg,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                style: prism.AppTextStyle.subheadline.of(
                  context,
                  emphasized: true,
                ),
              ),
              const SizedBox(height: 8),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class _AccentTile extends StatelessWidget {
  const _AccentTile({
    required this.accent,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final AppearanceAccent accent;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return Semantics(
      label: accent.label,
      selected: selected,
      button: true,
      child: prism.PressSurface(
        key: ValueKey('accent-${accent.name}'),
        shape: prism.AppShape.full,
        fill: color,
        side: selected
            ? BorderSide(color: scheme.onSurface, width: 1.5)
            : BorderSide.none,
        selected: selected,
        tapTarget: const Size.square(44),
        minimum: const BoxConstraints.tightFor(width: 40, height: 40),
        onPressed: onTap,
        child: Center(
          child: selected
              ? GlyphIcon(
                  Glyphs.check,
                  size: 20,
                  color: color.computeLuminance() < .36
                      ? const Color(0xFFFFFFFF)
                      : const Color(0xFF151419),
                )
              : const SizedBox.square(dimension: 20),
        ),
      ),
    );
  }
}
