import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import '../models/appearance_settings.dart';

class GlassAppearanceController extends ChangeNotifier {
  GlassAppearanceController(this.store, {Future<int?> Function()? systemAccent})
    : _readSystemAccent = systemAccent ?? _platformAccent;

  static const _appearanceChannel = MethodChannel('glassseek/appearance');

  static Future<int?> _platformAccent() async =>
      AppearanceSettings.normalizeSeed(
        await _appearanceChannel.invokeMethod<Object>('getSystemAccent'),
      );

  final AppearanceStore store;
  final Future<int?> Function() _readSystemAccent;
  int? _systemAccent;
  int _systemRequest = 0;
  int? _cachedSeed;
  prism.ColorScheme? _lightScheme;
  prism.ColorScheme? _darkScheme;
  AppearanceSettings _state = const AppearanceSettings();
  AppearanceSettings _saved = const AppearanceSettings();
  Future<void> _pending = Future.value();
  int _revision = 0;
  bool _disposed = false;

  AppearanceSettings get value => _state;
  int? get systemAccent => _systemAccent;

  int? get _seed => switch (_state.accent) {
    AppearanceAccent.gray => null,
    AppearanceAccent.system => _systemAccent,
    AppearanceAccent.custom => AppearanceSettings.normalizeSeed(
      _state.customSeed,
    ),
    final accent => accent.seed.toARGB32(),
  };

  bool get usesMonochrome => _seed == null || _isMonochrome(Color(_seed!));

  prism.ColorScheme schemeOf(Brightness brightness) {
    final seed = _seed;
    if (seed != _cachedSeed) {
      _cachedSeed = seed;
      _lightScheme = _darkScheme = null;
    }
    if (brightness == Brightness.dark) {
      return _darkScheme ??= _schemeFromSeed(seed, brightness);
    }
    return _lightScheme ??= _schemeFromSeed(seed, brightness);
  }

  Future<void> refreshSystemAccent() async {
    if (_disposed || _state.accent != AppearanceAccent.system) return;
    final request = ++_systemRequest;
    int? seed;
    try {
      seed = AppearanceSettings.normalizeSeed(await _readSystemAccent());
    } on PlatformException {
      // A missing/unavailable Android system palette falls back to gray.
    } on MissingPluginException {
      // A platform without dynamic colors falls back to gray.
    }
    if (_disposed ||
        request != _systemRequest ||
        _state.accent != AppearanceAccent.system ||
        seed == _systemAccent) {
      return;
    }
    _systemAccent = seed;
    notifyListeners();
  }

  Future<void> restore() async {
    final revision = _revision;
    try {
      final restored = await store.read();
      if (_disposed || revision != _revision) return;
      _saved = restored;
      if (_state.sameAs(restored)) return;
      _state = restored;
      notifyListeners();
      await refreshSystemAccent();
    } catch (_) {
      // Unavailable configuration storage is non-blocking at app launch.
    }
  }

  Future<void> set(AppearanceSettings next) {
    if (_disposed || _state.sameAs(next)) return Future.value();
    final revision = ++_revision;
    final paletteChanged = _state.accent != next.accent;
    _state = next;
    if (paletteChanged) ++_systemRequest;
    notifyListeners();
    if (paletteChanged) unawaited(refreshSystemAccent());

    final result = _pending.then((_) async {
      try {
        await store.write(next);
        _saved = next;
      } catch (error, stack) {
        if (!_disposed && _revision == revision) {
          _state = _saved;
          ++_systemRequest;
          notifyListeners();
          unawaited(refreshSystemAccent());
        }
        Error.throwWithStackTrace(error, stack);
      }
    });
    _pending = result.catchError((Object _) {});
    return result;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class GlassAppearanceScope
    extends InheritedNotifier<GlassAppearanceController> {
  const GlassAppearanceScope({
    super.key,
    required GlassAppearanceController controller,
    required super.child,
  }) : super(notifier: controller);

  static GlassAppearanceController? maybeControllerOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<GlassAppearanceScope>()
          ?.notifier;

  static AppearanceSettings of(BuildContext context) =>
      maybeControllerOf(context)?.value ?? const AppearanceSettings();

  static GlassAppearanceController? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<GlassAppearanceScope>()?.notifier;
}

bool _isMonochrome(Color seed) {
  final argb = seed.toARGB32();
  final red = (argb >> 16) & 0xff;
  final green = (argb >> 8) & 0xff;
  final blue = argb & 0xff;
  return red == green && green == blue;
}

prism.ColorScheme _schemeFromSeed(int? seed, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  if (seed == null) {
    final primary = dark ? const Color(0xFFC4C4C4) : const Color(0xFF595959);
    return prism.ColorScheme.fromSeed(
      seedColor: const Color(0xFF595959),
      brightness: brightness,
      style: prism.ColorStyle.monochrome,
    ).copyWith(
      primary: primary,
      surfaceTint: primary,
      inversePrimary: dark ? const Color(0xFF595959) : const Color(0xFFC4C4C4),
      onPrimary: dark ? const Color(0xFF171717) : const Color(0xFFFFFFFF),
    );
  }
  final color = Color(seed);
  return prism.ColorScheme.fromSeed(
    seedColor: color,
    brightness: brightness,
    style: _isMonochrome(color)
        ? prism.ColorStyle.monochrome
        : prism.ColorStyle.soft,
  );
}

extension GlassAccentColors on AppearanceAccent {
  prism.ColorScheme schemeOf(Brightness brightness) =>
      _schemeFromSeed(switch (this) {
        AppearanceAccent.gray ||
        AppearanceAccent.system ||
        AppearanceAccent.custom => null,
        _ => seed.toARGB32(),
      }, brightness);

  Color get seed => switch (this) {
    AppearanceAccent.gray ||
    AppearanceAccent.system ||
    AppearanceAccent.custom => const Color(0xFF595959),
    AppearanceAccent.ocean => const Color(0xFF477DFF),
    AppearanceAccent.jade => const Color(0xFF087966),
    AppearanceAccent.violet => const Color(0xFF795DCE),
    AppearanceAccent.amber => const Color(0xFF966005),
    AppearanceAccent.rose => const Color(0xFFC44175),
  };

  String get label => switch (this) {
    AppearanceAccent.gray => '灰色',
    AppearanceAccent.ocean => '海蓝',
    AppearanceAccent.jade => '青绿',
    AppearanceAccent.violet => '暮紫',
    AppearanceAccent.amber => '琥珀',
    AppearanceAccent.rose => '玫瑰',
    AppearanceAccent.system => '系统取色',
    AppearanceAccent.custom => '自定义颜色',
  };
}

void playGlassFeedback(BuildContext context, {bool primary = false}) {
  final haptics =
      GlassAppearanceScope.read(context)?.value.haptics ??
      const AppearanceSettings().haptics;
  unawaited(playGlassFeedbackLevel(haptics, primary: primary));
}

Future<void> playGlassFeedbackLevel(
  AppearanceHaptics haptics, {
  bool primary = false,
}) async {
  try {
    await switch (haptics) {
      AppearanceHaptics.off => Future<void>.value(),
      AppearanceHaptics.soft => HapticFeedback.selectionClick(),
      AppearanceHaptics.standard =>
        primary ? HapticFeedback.mediumImpact() : HapticFeedback.lightImpact(),
      AppearanceHaptics.strong =>
        primary ? HapticFeedback.heavyImpact() : HapticFeedback.mediumImpact(),
    };
  } on PlatformException {
    // The platform may lack a vibrator or disable haptics.
  } on MissingPluginException {
    // Some desktop and test hosts do not implement feedback.
  }
}
