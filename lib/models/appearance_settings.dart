import 'dart:convert';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/painting.dart' show TextStyle;
import '../storage/storage_profile.dart';

enum AppearanceTheme { system, light, dark }

enum AppearanceAccent { gray, ocean, jade, violet, amber, rose, system, custom }

enum AppearanceGlass { ultra, standard, off }

enum AppearanceBackground { ambient, aurora, plain }

enum AppearanceFont {
  compact(.92),
  system(1),
  large(1.12),
  extraLarge(1.26);

  const AppearanceFont(this.multiplier);
  final double multiplier;
}

enum AppearanceReadingFont {
  system(null, '系统'),
  sansSerif('sans-serif', '无衬线'),
  serif('serif', '衬线'),
  monospace('monospace', '等宽');

  const AppearanceReadingFont(this.family, this.label);
  final String? family;
  final String label;
}

enum AppearanceHaptics { off, soft, standard, strong }

@immutable
class AppearanceSettings {
  const AppearanceSettings({
    this.theme = AppearanceTheme.system,
    this.accent = AppearanceAccent.gray,
    this.customSeed,
    this.glass = AppearanceGlass.ultra,
    this.background = AppearanceBackground.ambient,
    this.font = AppearanceFont.system,
    this.readingFont = AppearanceReadingFont.system,
    this.lineHeight = 1.5,
    this.letterSpacing = 0,
    this.haptics = AppearanceHaptics.standard,
  });

  final AppearanceTheme theme;
  final AppearanceAccent accent;
  final int? customSeed;
  final AppearanceGlass glass;
  final AppearanceBackground background;
  final AppearanceFont font;
  final AppearanceReadingFont readingFont;
  final double lineHeight;
  final double letterSpacing;
  String? get readingFontFamily => readingFont.family;

  static const minLineHeight = 1.2;
  static const maxLineHeight = 2.2;
  static const minLetterSpacing = -.5;
  static const maxLetterSpacing = 2.0;

  TextStyle applyReadingTypography(TextStyle base) => base.copyWith(
    height: lineHeight,
    letterSpacing: letterSpacing,
    fontFamily: readingFontFamily,
  );
  final AppearanceHaptics haptics;

  AppearanceSettings copyWith({
    AppearanceTheme? theme,
    AppearanceAccent? accent,
    int? customSeed,
    AppearanceGlass? glass,
    AppearanceBackground? background,
    AppearanceFont? font,
    AppearanceReadingFont? readingFont,
    double? lineHeight,
    double? letterSpacing,
    AppearanceHaptics? haptics,
  }) => AppearanceSettings(
    theme: theme ?? this.theme,
    accent: accent ?? this.accent,
    customSeed: (accent ?? this.accent) == AppearanceAccent.custom
        ? normalizeSeed(customSeed) ?? this.customSeed
        : null,
    glass: glass ?? this.glass,
    background: background ?? this.background,
    font: font ?? this.font,
    readingFont: readingFont ?? this.readingFont,
    lineHeight: _normalized(
      lineHeight,
      this.lineHeight,
      minLineHeight,
      maxLineHeight,
    ),
    letterSpacing: _normalized(
      letterSpacing,
      this.letterSpacing,
      minLetterSpacing,
      maxLetterSpacing,
    ),
    haptics: haptics ?? this.haptics,
  );

  Map<String, Object> toJson() => {
    'theme': theme.name,
    'accent': accent.name,
    if (accent == AppearanceAccent.custom)
      if (normalizeSeed(customSeed) case final int seed) 'customSeed': seed,
    'glass': glass.name,
    'background': background.name,
    'font': font.name,
    'readingFont': readingFont.name,
    'lineHeight': lineHeight,
    'letterSpacing': letterSpacing,
    'haptics': haptics.name,
  };

  factory AppearanceSettings.fromJson(Map<String, dynamic> json) {
    T choice<T extends Enum>(String key, List<T> all, T fallback) {
      final name = json[key];
      return all.firstWhere(
        (value) => value.name == name,
        orElse: () => fallback,
      );
    }

    const fallback = AppearanceSettings();
    final savedAccent = choice(
      'accent',
      AppearanceAccent.values,
      fallback.accent,
    );
    final seed = savedAccent == AppearanceAccent.custom
        ? normalizeSeed(json['customSeed'])
        : null;
    return AppearanceSettings(
      theme: choice('theme', AppearanceTheme.values, fallback.theme),
      accent: savedAccent == AppearanceAccent.custom && seed == null
          ? fallback.accent
          : savedAccent,
      customSeed: seed,
      glass: choice('glass', AppearanceGlass.values, fallback.glass),
      background: choice(
        'background',
        AppearanceBackground.values,
        fallback.background,
      ),
      font: choice('font', AppearanceFont.values, fallback.font),
      readingFont: choice(
        'readingFont',
        AppearanceReadingFont.values,
        fallback.readingFont,
      ),
      lineHeight: _normalized(
        json['lineHeight'],
        fallback.lineHeight,
        minLineHeight,
        maxLineHeight,
      ),
      letterSpacing: _normalized(
        json['letterSpacing'],
        fallback.letterSpacing,
        minLetterSpacing,
        maxLetterSpacing,
      ),
      haptics: choice('haptics', AppearanceHaptics.values, fallback.haptics),
    );
  }

  /// Theme colors are opaque unsigned ARGB values.
  static int? normalizeSeed(Object? value) =>
      value is int && value >= 0xff000000 && value <= 0xffffffff ? value : null;

  static double _normalized(
    Object? value,
    double fallback,
    double min,
    double max,
  ) {
    if (value is! num || !value.isFinite) return fallback;
    return value.clamp(min, max).toDouble();
  }

  bool sameAs(AppearanceSettings other) =>
      theme == other.theme &&
      accent == other.accent &&
      customSeed == other.customSeed &&
      glass == other.glass &&
      background == other.background &&
      font == other.font &&
      readingFont == other.readingFont &&
      lineHeight == other.lineHeight &&
      letterSpacing == other.letterSpacing &&
      haptics == other.haptics;
}

class AppearanceStore {
  AppearanceStore({this.profile = StorageProfile.original});
  final StorageProfile profile;
  static const _key = 'glassseek_appearance_v1';

  Future<AppearanceSettings> read() async {
    final raw = (await profile.preferences()).getString(_key);
    if (raw == null) return const AppearanceSettings();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return AppearanceSettings.fromJson(decoded);
      }
    } on FormatException {
      // A malformed preference must not prevent the application from opening.
    }
    return const AppearanceSettings();
  }

  Future<void> write(AppearanceSettings settings) async {
    final preferences = await profile.preferences();
    if (!await preferences.setString(_key, jsonEncode(settings.toJson()))) {
      throw StateError('Unable to save appearance');
    }
  }
}
