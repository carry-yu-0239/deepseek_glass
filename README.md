# GlassSeek

Native Flutter DeepSeek client with Prism UI liquid-glass styling and BYOK.

## Requirements

- Flutter 3.47+ and Dart 3.10+
- Android or iOS device
- DeepSeek API key from https://platform.deepseek.com/

## Run

This source bundle contains the Flutter application layer. Generate the native Android/iOS runner once, then run it:

```bash
python3 scripts/prepare_fonts.py
flutter create --no-pub --platforms android,ios .
flutter pub get
flutter run
```

The font preparation script downloads the unmodified Alibaba PuHuiTi 3.0 archive from the official distribution channel. If you already downloaded that official ZIP, use `python3 scripts/prepare_fonts.py --archive /path/to/AlibabaPuHuiTi-3.zip` instead. The generated font directory is ignored by Git; builds bundle the Regular, Medium, SemiBold and Bold faces so all app text works offline, preserving the existing Prism typography scale. Code remains monospace and system glyph fallback remains available. Android CI checks that all four font assets and weight declarations are present in the APK.

For Android release builds, confirm the generated `android/app/src/main/AndroidManifest.xml` includes the `INTERNET` permission.

## Current implementation

- Prism UI (`prism_ui`) scaffold, native sheets and controls, elastic presses, glyphs, native loading and fade-through arrivals, and ultra-quality liquid-glass rendering.
- DeepSeek official Anthropic-compatible Messages API: `POST https://api.deepseek.com/anthropic/v1/messages`.
- `deepseek-flash`, SSE streaming with cancellation, interruption recovery, thinking toggle, web-search tools and persisted citation blocks.
- API key in `flutter_secure_storage`; AES-256-GCM encrypted conversations in local SharedPreferences; the encryption key is stored in platform secure storage. Legacy histories migrate automatically.
- Markdown rendering, multi-conversation history and a floating glass chat composer.

## Notes

The first cut focuses on native chat and BYOK. File uploads, audio, rich search-result cards, message branch editing, ZIP history import/export and full parity with DeepSeek's web demo are not implemented yet. The DeepSeek demo's extension protocol is documented in its source and can be ported incrementally.

`prism_ui` is GPL-3.0. This app depends on it directly; if you distribute the app, the combined work may be subject to GPL-3.0 obligations, including corresponding source and legal notices. Review the package license before distribution. The DeepSeek `chat-demo` is MIT; its license does not override Prism UI's license.

## Release validation

CI runs static analysis and all tests before publishing APKs; its artifact includes the resolved dependency lockfile. Android release builds disable app backup. The current signing configuration is inherited from the generated Flutter runner; a persistent production signing key must be configured separately before guaranteeing in-place upgrades. The Prism Ultra setting is retained; the settings sheet reports whether the device advertises shader-filter support. Real GPU rendering and live API requests require device/API-key validation.
