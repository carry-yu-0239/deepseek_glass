# GlassSeek

Native Flutter DeepSeek client with Prism UI liquid-glass styling and BYOK.

## Requirements

- Flutter 3.47+ and Dart 3.10+
- Android or iOS device
- DeepSeek API key from https://platform.deepseek.com/

## Run

This source bundle contains the Flutter application layer. Generate the native Android/iOS runner once, then run it:

```bash
flutter create --platforms android,ios .
flutter pub get
flutter run
```

For Android release builds, confirm the generated `android/app/src/main/AndroidManifest.xml` includes the `INTERNET` permission.

## Current implementation

- Prism UI (`prism_ui`) app shell and ultra-quality liquid-glass rendering.
- DeepSeek official Anthropic-compatible Messages API: `POST https://api.deepseek.com/anthropic/v1/messages`.
- `deepseek-flash`, SSE streaming, thinking toggle and web-search tool declarations.
- API key in `flutter_secure_storage`; chat transcript in local SharedPreferences.
- Markdown rendering and responsive chat composer.

## Notes

The first cut focuses on native chat and BYOK. File uploads, audio, citation cards, message branch editing, ZIP history import/export and full parity with DeepSeek's web demo are not implemented yet. The DeepSeek demo's extension protocol is documented in its source and can be ported incrementally.

`prism_ui` is GPL-3.0. This app depends on it directly; if you distribute the app, the combined work may be subject to GPL-3.0 obligations, including corresponding source and legal notices. Review the package license before distribution. The DeepSeek `chat-demo` is MIT; its license does not override Prism UI's license.
