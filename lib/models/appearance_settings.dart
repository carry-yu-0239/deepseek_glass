import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppearanceTheme { system, light, dark }

enum AppearanceAccent { ocean, jade, violet, amber, rose }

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

enum AppearanceHaptics { off, soft, standard, strong }

@immutable
class AppearanceSettings {
  const AppearanceSettings({
    this.theme = AppearanceTheme.system,
    this.accent = AppearanceAccent.ocean,
    this.glass = AppearanceGlass.ultra,
    this.background = AppearanceBackground.ambient,
    this.font = AppearanceFont.system,
    this.haptics = AppearanceHaptics.standard,
  });

  final AppearanceTheme theme;
  final AppearanceAccent accent;
  final AppearanceGlass glass;
  final AppearanceBackground background;
  final AppearanceFont font;
  final AppearanceHaptics haptics;

  AppearanceSettings copyWith({
    AppearanceTheme? theme,
    AppearanceAccent? accent,
    AppearanceGlass? glass,
    AppearanceBackground? background,
    AppearanceFont? font,
    AppearanceHaptics? haptics,
  }) => AppearanceSettings(
    theme: theme ?? this.theme,
    accent: accent ?? this.accent,
    glass: glass ?? this.glass,
    background: background ?? this.background,
    font: font ?? this.font,
    haptics: haptics ?? this.haptics,
  );

  Map<String, Object> toJson() => {
    'theme': theme.name,
    'accent': accent.name,
    'glass': glass.name,
    'background': background.name,
    'font': font.name,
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
    return AppearanceSettings(
      theme: choice('theme', AppearanceTheme.values, fallback.theme),
      accent: choice('accent', AppearanceAccent.values, fallback.accent),
      glass: choice('glass', AppearanceGlass.values, fallback.glass),
      background: choice(
        'background',
        AppearanceBackground.values,
        fallback.background,
      ),
      font: choice('font', AppearanceFont.values, fallback.font),
      haptics: choice('haptics', AppearanceHaptics.values, fallback.haptics),
    );
  }

  bool sameAs(AppearanceSettings other) =>
      theme == other.theme &&
      accent == other.accent &&
      glass == other.glass &&
      background == other.background &&
      font == other.font &&
      haptics == other.haptics;
}

class AppearanceStore {
  static const _key = 'glassseek_appearance_v1';

  Future<AppearanceSettings> read() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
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
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setString(_key, jsonEncode(settings.toJson()))) {
      throw StateError('Unable to save appearance');
    }
  }
}
