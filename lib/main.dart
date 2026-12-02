import 'package:flutter/widgets.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'app.dart';
import 'l10n.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(
    prism.PrismApp(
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
      liquidGlass: prism.LiquidGlassQuality.ultra,
      localizationsDelegates: const [GlassLocalizationsDelegate()],
      supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
      builder: (context, child) {
        final size = MediaQuery.sizeOf(context);
        return prism.ViewScope(
          size: size,
          isMobile: size.width < 600,
          child: child!,
        );
      },
      home: const GlassSeekApp(),
    ),
  );
}
