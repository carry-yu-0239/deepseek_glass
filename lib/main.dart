import 'dart:ui' as ui;
import 'package:flutter/widgets.dart';
import 'package:flutter/material.dart' as material;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'app.dart';
import 'api/deepseek_client.dart';
import 'storage/local_store.dart';
import 'l10n.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  debugPrint(
    'GlassSeek shader filters supported: ${ui.ImageFilter.isShaderFilterSupported}',
  );
  runApp(buildGlassSeekApp());
}

// PrismApp uses WidgetsApp; the Markdown renderer still needs Material localization and theme.
// All application controls and routes are supplied by Prism.
Widget buildGlassSeekApp({
  prism.LiquidGlassQuality? liquidGlass = prism.LiquidGlassQuality.ultra,
  DeepSeekClient Function()? clientFactory,
  LocalStore? store,
}) {
  return prism.PrismApp(
    title: 'GlassSeek',
    themeMode: prism.ThemeMode.system,
    theme: prism.ThemeData(
      colorScheme: prism.ColorScheme.fromSeed(
        seedColor: const Color(0xFF477DFF),
        style: prism.ColorStyle.vivid,
      ),
    ),
    darkTheme: prism.ThemeData(
      colorScheme: prism.ColorScheme.fromSeed(
        seedColor: const Color(0xFF8AA8FF),
        brightness: Brightness.dark,
        style: prism.ColorStyle.soft,
      ),
    ),
    liquidGlass: liquidGlass,
    localizationsDelegates: const [
      GlassLocalizationsDelegate(),
      ...GlobalMaterialLocalizations.delegates,
    ],
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    builder: (context, child) {
      final size = MediaQuery.sizeOf(context);
      final scheme = prism.Theme.of(context).colorScheme;
      return prism.ViewScope(
        size: size,
        isMobile: size.width < 600,
        child: material.Theme(
          data: material.ThemeData(
            useMaterial3: true,
            colorScheme: material.ColorScheme.fromSeed(
              seedColor: scheme.primary,
              brightness: scheme.brightness,
            ),
          ),
          child: child ?? const SizedBox.shrink(),
        ),
      );
    },
    home: GlassSeekApp(clientFactory: clientFactory, store: store),
  );
}
