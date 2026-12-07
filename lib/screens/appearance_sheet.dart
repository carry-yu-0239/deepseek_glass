import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/appearance_settings.dart';
import '../ui/appearance_scope.dart';
import '../ui/glass_chip.dart';
import '../ui/glass_controls.dart';
import '../ui/glass_segments.dart';
import '../ui/prism_motion.dart';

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
  double? _lineHeightDraft;
  double? _letterSpacingDraft;
  bool _richPreview = false;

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

  Future<void> _pickCustomColor(Color initial) async {
    final color = await prism.showFormSheet<Color>(
      context: context,
      builder: (_) => _ThemeColorPicker(initial: initial),
    );
    if (!mounted || color == null) return;
    await _set(
      (settings) => settings.copyWith(
        accent: AppearanceAccent.custom,
        customSeed: color.toARGB32(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = GlassAppearanceScope.maybeControllerOf(context);
    final settings = controller?.value ?? const AppearanceSettings();
    final scheme = prism.Theme.of(context).colorScheme;
    final systemSeed = controller?.systemAccent;
    final savedCustomSeed = settings.customSeed;
    final customColor = savedCustomSeed != null
        ? Color(savedCustomSeed)
        : scheme.primary;

    return SafeArea(
      top: false,
      bottom: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Loosen the stretching column's horizontal constraint for the handle.
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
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
                GlassIconAction(
                  buttonKey: const ValueKey('close-appearance'),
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
                    child: GlassChoices<AppearanceTheme>(
                      key: const ValueKey('appearance-theme'),
                      choices: const [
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
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 8,
                      children: [
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          children: [
                            for (final accent in AppearanceAccent.values)
                              if (accent != AppearanceAccent.system &&
                                  accent != AppearanceAccent.custom)
                                _AccentTile(
                                  accent: accent,
                                  color: accent.seed,
                                  selected: accent == settings.accent,
                                  onTap: () => _set(
                                    (value) => value.copyWith(accent: accent),
                                  ),
                                ),
                          ],
                        ),
                        Wrap(
                          spacing: 7,
                          runSpacing: 7,
                          children: [
                            _PaletteAction(
                              accent: AppearanceAccent.system,
                              color: systemSeed == null
                                  ? null
                                  : Color(systemSeed),
                              selected:
                                  settings.accent == AppearanceAccent.system,
                              onPressed: () => _set(
                                (value) => value.copyWith(
                                  accent: AppearanceAccent.system,
                                ),
                              ),
                            ),
                            _PaletteAction(
                              accent: AppearanceAccent.custom,
                              color: savedCustomSeed == null
                                  ? null
                                  : customColor,
                              selected:
                                  settings.accent == AppearanceAccent.custom,
                              onPressed: () => _pickCustomColor(customColor),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  _AppearanceGroup(
                    title: '液态玻璃',
                    child: GlassChoices<AppearanceGlass>(
                      key: const ValueKey('appearance-glass'),
                      choices: const [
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
                    child: GlassChoices<AppearanceBackground>(
                      key: const ValueKey('appearance-background'),
                      choices: const [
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
                    child: GlassChoices<AppearanceFont>(
                      key: const ValueKey('appearance-font'),
                      choices: const [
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
                  _TypographyGroup(
                    richPreview: _richPreview,
                    onTogglePreview: () =>
                        setState(() => _richPreview = !_richPreview),
                    settings: settings.copyWith(
                      lineHeight: _lineHeightDraft,
                      letterSpacing: _letterSpacingDraft,
                    ),
                    onFont: (font) =>
                        _set((value) => value.copyWith(readingFont: font)),
                    onLineHeight: (height) =>
                        setState(() => _lineHeightDraft = height),
                    commitLineHeight: (height) {
                      setState(() => _lineHeightDraft = null);
                      _set((value) => value.copyWith(lineHeight: height));
                    },
                    onSpacing: (spacing) =>
                        setState(() => _letterSpacingDraft = spacing),
                    commitSpacing: (spacing) {
                      setState(() => _letterSpacingDraft = null);
                      _set((value) => value.copyWith(letterSpacing: spacing));
                    },
                  ),
                  _AppearanceGroup(
                    title: '触觉反馈',
                    child: GlassChoices<AppearanceHaptics>(
                      key: const ValueKey('appearance-haptic'),
                      choices: const [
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
                    child: GlassChip(
                      label: '恢复默认',
                      glass: prism.LiquidGlassStyle.pill(scheme),
                      onTap: () {
                        setState(() {
                          _lineHeightDraft = null;
                          _letterSpacingDraft = null;
                        });
                        _set((_) => const AppearanceSettings());
                      },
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
      child: SizedBox.square(
        dimension: 44,
        child: prism.LiquidGlass(
          style: prism.LiquidGlassStyle.tinted(scheme, color),
          borderRadius: prism.AppRadius.full,
          child: ElasticControl(
            child: prism.PressSurface(
              key: ValueKey('accent-${accent.name}'),
              shape: prism.AppShape.full,
              fill: color.withValues(alpha: .16),
              side: selected
                  ? BorderSide(color: scheme.onSurface, width: 1.3)
                  : BorderSide(color: scheme.onSurface.withValues(alpha: .12)),
              selected: selected,
              tapTarget: const Size.square(44),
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
          ),
        ),
      ),
    );
  }
}

class _PaletteAction extends StatelessWidget {
  const _PaletteAction({
    required this.accent,
    required this.color,
    required this.selected,
    required this.onPressed,
  });

  final AppearanceAccent accent;
  final Color? color;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final ink = selected ? scheme.onPrimary : scheme.onSurface;
    final swatch = color;
    return ElasticControl(
      child: prism.LiquidGlass(
        style: selected
            ? prism.LiquidGlassStyle.tinted(scheme, scheme.primary)
            : prism.LiquidGlassStyle.pill(scheme),
        borderRadius: prism.AppRadius.full,
        child: prism.PressSurface(
          key: ValueKey('accent-${accent.name}'),
          selected: selected,
          shape: prism.AppShape.full,
          fill: selected
              ? scheme.primary
              : scheme.surface.withValues(alpha: .08),
          minimum: const BoxConstraints(minHeight: 44),
          tapTarget: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
          onPressed: onPressed,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (swatch == null)
                GlyphIcon(
                  accent == AppearanceAccent.custom
                      ? ChatGlyphs.edit
                      : ChatGlyphs.sparkle,
                  size: 16,
                  color: ink,
                )
              else
                _SeedDot(color: swatch, border: ink),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  accent.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: prism.AppTextStyle.footnote
                      .of(context, emphasized: selected)
                      .copyWith(color: ink),
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 6),
                GlyphIcon(Glyphs.check, size: 14, color: ink),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SeedDot extends StatelessWidget {
  const _SeedDot({required this.color, required this.border, this.size = 16});
  final Color color;
  final Color border;
  final double size;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: border.withValues(alpha: .4)),
    ),
    child: SizedBox.square(dimension: size),
  );
}

class _ThemeColorPicker extends StatefulWidget {
  const _ThemeColorPicker({required this.initial});
  final Color initial;

  @override
  State<_ThemeColorPicker> createState() => _ThemeColorPickerState();
}

class _ThemeColorPickerState extends State<_ThemeColorPicker> {
  late HSVColor _color = HSVColor.fromColor(widget.initial);
  late final TextEditingController _hex = TextEditingController(
    text: _code(widget.initial),
  );
  bool _valid = true;

  static String _code(Color color) => (color.toARGB32() & 0xffffff)
      .toRadixString(16)
      .padLeft(6, '0')
      .toUpperCase();

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _adjust(HSVColor next) {
    final code = _code(next.toColor());
    _hex.value = TextEditingValue(
      text: code,
      selection: TextSelection.collapsed(offset: code.length),
    );
    setState(() {
      _valid = true;
      _color = next;
    });
  }

  void _enter(String value) {
    final hex = value.trim().replaceFirst(RegExp(r'^#'), '');
    final argb = RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(hex)
        ? 0xff000000 | int.parse(hex, radix: 16)
        : null;
    setState(() {
      _valid = argb != null;
      if (argb != null) _color = HSVColor.fromColor(Color(argb));
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          if (prism.ScaffoldSurface.of(context).hasDragHandle)
            const Center(child: prism.SheetDragHandle()),
          Row(
            spacing: 10,
            children: [
              _SeedDot(
                color: _color.toColor(),
                border: scheme.onSurface,
                size: 30,
              ),
              Expanded(
                child: Text(
                  '自定义主题色',
                  style: prism.AppTextStyle.title2.of(context),
                ),
              ),
            ],
          ),
          prism.TextField(
            key: const ValueKey('appearance-hex-seed'),
            controller: _hex,
            maxLines: 1,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [LengthLimitingTextInputFormatter(7)],
            onChanged: _enter,
            decoration: const prism.InputDecoration(
              hintText: '#RRGGBB',
              border: prism.AppShape.input,
            ),
          ),
          for (final (name, value, max, action) in [
            ('色相', _color.hue, 360.0, _color.withHue),
            ('饱和度', _color.saturation, 1.0, _color.withSaturation),
            ('明度', _color.value, 1.0, _color.withValue),
          ])
            _TypographySlider(
              title: name,
              display: max == 360
                  ? '${value.round()}°'
                  : '${(value * 100).round()}%',
              slider: prism.Slider(
                value: value,
                max: max,
                onChanged: (next) => _adjust(action(next)),
              ),
            ),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 6,
            children: [
              GlassChip(
                label: '取消',
                glass: prism.LiquidGlassStyle.pill(scheme),
                onTap: () => Navigator.of(context).pop(),
              ),
              ElasticControl(
                enabled: _valid,
                child: prism.FilledButton(
                  key: const ValueKey('appearance-apply-seed'),
                  onPressed: _valid
                      ? () => Navigator.of(context).pop(_color.toColor())
                      : null,
                  child: const Text('应用'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TypographyGroup extends StatelessWidget {
  const _TypographyGroup({
    required this.settings,
    required this.richPreview,
    required this.onTogglePreview,
    required this.onFont,
    required this.onLineHeight,
    required this.commitLineHeight,
    required this.onSpacing,
    required this.commitSpacing,
  });

  final AppearanceSettings settings;
  final bool richPreview;
  final VoidCallback onTogglePreview;
  final ValueChanged<AppearanceReadingFont> onFont;
  final ValueChanged<double> onLineHeight;
  final ValueChanged<double> commitLineHeight;
  final ValueChanged<double> onSpacing;
  final ValueChanged<double> commitSpacing;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return _AppearanceGroup(
      title: '正文排版',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GlassChoices<AppearanceReadingFont>(
            key: const ValueKey('appearance-reading-font'),
            choices: [
              for (final font in AppearanceReadingFont.values)
                (font, font.label),
            ],
            value: settings.readingFont,
            onChanged: onFont,
          ),
          const SizedBox(height: 12),
          _TypographySlider(
            title: '行高',
            display: '${settings.lineHeight.toStringAsFixed(2)}×',
            slider: prism.Slider(
              key: const ValueKey('appearance-line-height'),
              value: settings.lineHeight,
              min: AppearanceSettings.minLineHeight,
              max: AppearanceSettings.maxLineHeight,
              divisions: 20,
              onChanged: onLineHeight,
              onChangeEnd: commitLineHeight,
            ),
          ),
          const SizedBox(height: 8),
          _TypographySlider(
            title: '字间距',
            display: settings.letterSpacing.toStringAsFixed(1),
            slider: prism.Slider(
              key: const ValueKey('appearance-letter-spacing'),
              value: settings.letterSpacing,
              min: AppearanceSettings.minLetterSpacing,
              max: AppearanceSettings.maxLetterSpacing,
              divisions: 25,
              onChanged: onSpacing,
              onChangeEnd: commitSpacing,
            ),
          ),
          const SizedBox(height: 10),
          prism.LiquidGlass(
            style: prism.LiquidGlassStyle.regular(scheme),
            borderRadius: prism.AppRadius.md,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '一段对话，一个新想法。\nGlassSeek · 0123456789',
                    key: const ValueKey('appearance-reading-preview'),
                    style: settings.applyReadingTypography(
                      prism.AppTextStyle.body.of(context),
                    ),
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: GlassChip(
                      key: const ValueKey('appearance-toggle-rich-preview'),
                      label: richPreview ? '收起示例' : '公式、表格与代码',
                      glass: prism.LiquidGlassStyle.pill(scheme),
                      onTap: onTogglePreview,
                    ),
                  ),
                  if (richPreview) _RichTypographyPreview(settings: settings),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RichTypographyPreview extends StatelessWidget {
  const _RichTypographyPreview({required this.settings});
  final AppearanceSettings settings;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    final base = settings.applyReadingTypography(
      prism.AppTextStyle.body.of(context),
    );
    Widget cell(String value) => Padding(
      padding: const EdgeInsets.all(7),
      child: Text(value, style: base),
    );
    return Column(
      key: const ValueKey('appearance-rich-preview'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Math.tex(r'a^2 + b^2 = c^2', textStyle: base),
        ),
        const SizedBox(height: 8),
        Table(
          border: TableBorder.all(color: scheme.outline.withValues(alpha: .34)),
          children: [
            TableRow(children: [cell('变量'), cell('取值')]),
            TableRow(children: [cell('a'), cell('3')]),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'final sum = a + b;',
          style: base.copyWith(color: scheme.primary, fontFamily: 'monospace'),
        ),
      ],
    );
  }
}

class _TypographySlider extends StatelessWidget {
  const _TypographySlider({
    required this.title,
    required this.display,
    required this.slider,
  });

  final String title;
  final String display;
  final Widget slider;

  @override
  Widget build(BuildContext context) {
    final scheme = prism.Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: prism.AppTextStyle.footnote.of(context),
                ),
              ),
              Text(
                display,
                style: prism.AppTextStyle.footnote
                    .of(context)
                    .copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Semantics(
          label: title,
          child: prism.LiquidGlass(
            style: prism.LiquidGlassStyle.pill(scheme),
            borderRadius: prism.AppRadius.full,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: slider,
            ),
          ),
        ),
      ],
    );
  }
}
