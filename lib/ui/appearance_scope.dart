import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../models/appearance_settings.dart';

class GlassAppearanceController extends ChangeNotifier {
  GlassAppearanceController(this.store);

  final AppearanceStore store;
  AppearanceSettings _state = const AppearanceSettings();
  AppearanceSettings _saved = const AppearanceSettings();
  Future<void> _pending = Future.value();
  int _revision = 0;
  bool _disposed = false;

  AppearanceSettings get value => _state;

  Future<void> restore() async {
    final revision = _revision;
    try {
      final restored = await store.read();
      if (_disposed || revision != _revision) return;
      _saved = restored;
      if (_state.sameAs(restored)) return;
      _state = restored;
      notifyListeners();
    } catch (_) {
      // Unavailable configuration storage is non-blocking at app launch.
    }
  }

  Future<void> set(AppearanceSettings next) {
    if (_disposed || _state.sameAs(next)) return Future.value();
    final revision = ++_revision;
    _state = next;
    notifyListeners();

    final result = _pending.then((_) async {
      try {
        await store.write(next);
        _saved = next;
      } catch (error, stack) {
        if (!_disposed && _revision == revision) {
          _state = _saved;
          notifyListeners();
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

extension GlassAccentColors on AppearanceAccent {
  (Color light, Color dark) get seeds => switch (this) {
    AppearanceAccent.ocean => (
      const Color(0xFF477DFF),
      const Color(0xFF8AA8FF),
    ),
    AppearanceAccent.jade => (const Color(0xFF087966), const Color(0xFF55CEB5)),
    AppearanceAccent.violet => (
      const Color(0xFF795DCE),
      const Color(0xFFBC9EFF),
    ),
    AppearanceAccent.amber => (
      const Color(0xFF966005),
      const Color(0xFFFFC271),
    ),
    AppearanceAccent.rose => (const Color(0xFFC44175), const Color(0xFFFF96BB)),
  };

  String get label => switch (this) {
    AppearanceAccent.ocean => '海蓝',
    AppearanceAccent.jade => '青绿',
    AppearanceAccent.violet => '暮紫',
    AppearanceAccent.amber => '琥珀',
    AppearanceAccent.rose => '玫瑰',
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
