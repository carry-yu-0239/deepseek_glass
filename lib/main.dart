import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' as material;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

import 'api/deepseek_client.dart';
import 'app.dart';
import 'l10n.dart';
import 'models/appearance_settings.dart';
import 'services/prompt_prediction.dart';
import 'services/classroom_audio.dart';
import 'services/android_speech.dart';
import 'storage/classroom_audio_job_store.dart';
import 'storage/local_store.dart';
import 'storage/draft_asset_store.dart';
import 'storage/classroom_store.dart';
import 'storage/storage_profile.dart';
import 'storage/workspace_store.dart';
import 'ui/appearance_scope.dart';
import 'ui/appearance_workspace.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  debugPrint(
    'GlassSeek shader filters supported: ${ui.ImageFilter.isShaderFilterSupported}',
  );
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  void launch(StorageProfile profile) => runApp(
    KeyedSubtree(
      key: ValueKey(profile.id),
      child: buildGlassSeekApp(
        storageProfile: profile,
        onProfileRestored: launch,
      ),
    ),
  );
  launch(await StorageProfile.readActive());
}

// PrismApp supplies the controls and routes. Markdown needs Material
// localizations and a Material theme in addition to Prism's.
Widget buildGlassSeekApp({
  prism.LiquidGlassQuality? liquidGlass = prism.LiquidGlassQuality.ultra,
  DeepSeekClient Function()? clientFactory,
  PromptPredictionController Function()? predictionFactory,
  LocalStore? store,
  DraftAssetStore? draftAssetStore,
  WorkspaceStore? workspaceStore,
  ClassroomStore? classroomStore,
  ClassroomAudio? classroomAudio,
  ClassroomAudioJobStore? classroomAudioJobs,
  DeepSeekSpeech? speech,
  AppearanceStore? appearanceStore,
  StorageProfile storageProfile = StorageProfile.original,
  ValueChanged<StorageProfile>? onProfileRestored,
}) => _GlassSeekRoot(
  liquidGlass: liquidGlass,
  appearanceStore: appearanceStore ?? AppearanceStore(profile: storageProfile),
  home: GlassSeekApp(
    clientFactory: clientFactory,
    predictionFactory: predictionFactory,
    store: store,
    draftAssetStore: draftAssetStore,
    workspaceStore: workspaceStore,
    classroomStore: classroomStore,
    classroomAudio: classroomAudio,
    classroomAudioJobs: classroomAudioJobs,
    speech: speech,
    storageProfile: storageProfile,
    onProfileRestored: onProfileRestored,
  ),
);

class _GlassSeekRoot extends StatefulWidget {
  const _GlassSeekRoot({
    required this.liquidGlass,
    required this.appearanceStore,
    required this.home,
  });

  final prism.LiquidGlassQuality? liquidGlass;
  final AppearanceStore? appearanceStore;
  final Widget home;

  @override
  State<_GlassSeekRoot> createState() => _GlassSeekRootState();
}

class _GlassSeekRootState extends State<_GlassSeekRoot>
    with WidgetsBindingObserver {
  late final GlassAppearanceController _appearance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _appearance = GlassAppearanceController(
      widget.appearanceStore ?? AppearanceStore(),
    );
    unawaited(_appearance.restore());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_appearance.refreshSystemAccent());
    }
  }

  @override
  void didChangePlatformBrightness() {
    unawaited(_appearance.refreshSystemAccent());
  }

  @override
  void didChangeTextScaleFactor() => setState(() {});

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _appearance.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GlassAppearanceScope(
    controller: _appearance,
    child: ListenableBuilder(
      listenable: _appearance,
      builder: (context, _) {
        final settings = _appearance.value;
        final quality = widget.liquidGlass == null
            ? null
            : switch (settings.glass) {
                AppearanceGlass.ultra => widget.liquidGlass,
                AppearanceGlass.standard => prism.LiquidGlassQuality.standard,
                AppearanceGlass.off => null,
              };
        final multiplier = settings.font.multiplier;
        final platformScale =
            WidgetsBinding.instance.platformDispatcher.textScaleFactor;
        return prism.PrismApp(
          title: 'GlassSeek',
          themeMode: switch (settings.theme) {
            AppearanceTheme.system => prism.ThemeMode.system,
            AppearanceTheme.light => prism.ThemeMode.light,
            AppearanceTheme.dark => prism.ThemeMode.dark,
          },
          theme: prism.ThemeData(
            colorScheme: _appearance.schemeOf(Brightness.light),
          ),
          darkTheme: prism.ThemeData(
            colorScheme: _appearance.schemeOf(Brightness.dark),
          ),
          textScale: multiplier == 1 ? null : platformScale * multiplier,
          liquidGlass: quality,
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
              isMobile: !useGlassSplitWorkspace(context),
              child: material.Theme(
                data: material.ThemeData(
                  useMaterial3: true,
                  colorScheme:
                      material.ColorScheme.fromSeed(
                        seedColor: scheme.primary,
                        brightness: scheme.brightness,
                        dynamicSchemeVariant: _appearance.usesMonochrome
                            ? material.DynamicSchemeVariant.monochrome
                            : material.DynamicSchemeVariant.tonalSpot,
                      ).copyWith(
                        primary: scheme.primary,
                        onPrimary: scheme.onPrimary,
                        surfaceTint: scheme.surfaceTint,
                        surface: scheme.surface,
                        onSurface: scheme.onSurface,
                        secondary: scheme.secondary,
                        onSecondary: scheme.onSecondary,
                        error: scheme.error,
                        onError: scheme.onError,
                        outline: scheme.outline,
                      ),
                ),
                child: child ?? const SizedBox.shrink(),
              ),
            );
          },
          home: widget.home,
        );
      },
    ),
  );
}
