# GlassSeek

Native Flutter DeepSeek client with Prism UI liquid-glass styling and BYOK.

## Requirements

- Flutter 3.50.1 (the version used in CI) and its bundled Dart SDK
- Android or iOS device
- DeepSeek API key from https://platform.deepseek.com/

## Run

This source bundle contains the Flutter application layer. Generate the native Android/iOS runner once, then run it:

```bash
flutter create --no-pub --platforms android --org=com.carryyu.glassseek --project-name=deepseek_glass .
python3 platform/android/apply_overlay.py
flutter pub get
flutter run
```

The overlay adds Android share targets, selected-text actions, audio capture/playback, and generation notifications. The notification service keeps generation active while the app is backgrounded; force-stop or process destruction ends active requests.

## Current implementation

- Prism UI (`prism_ui`) scaffold, native sheets and controls, elastic presses, glyphs, native loading and fade-through arrivals, and ultra-quality liquid-glass rendering.
- DeepSeek official Anthropic-compatible Messages API: `POST https://api.deepseek.com/anthropic/v1/messages`.
- DeepSeek Flash and V4 Pro with SSE streaming, cancellation, and continuation from a supported partial reply.
- A generation settings sheet for model, thinking effort, optional output-token limit, sampling, system instructions, search and link reading.
- Image and document attachments through the DeepSeek Files API, with source links and expandable thinking in the response.
- API key in `flutter_secure_storage`; AES-256-GCM encrypted conversations in local SharedPreferences; the encryption key is stored in platform secure storage. Legacy histories migrate automatically.
- Markdown and copyable code blocks, searchable/renameable/deletable chat history, and editing or re-generating into a separate conversation without replacing the original.

## Chat workspace

- Parallel generation per conversation, live generation status, automatic conversation titles, pinned/favorite/archived history, prompt templates, token usage estimates and account balance.
- Math, highlighted code, Mermaid flowcharts, image previews and upload progress.
- Android share and selection entry points, DeepSeek speech, generation notifications, Markdown/PDF/long-image export.
- Prism appearance settings and two-column tablet workspace. On phones, the native dock orders History, Chat, and Settings and clears the keyboard area. The composer uses a unified microphone/send control with a hold-and-release per-message mode picker. Reading typography (family, line and letter spacing) is persisted separately from font size. Anchored glass menus and reduced-motion fallbacks use Prism controls.

`prism_ui` is GPL-3.0. This app depends on it directly; if you distribute the app, the combined work may be subject to GPL-3.0 obligations, including corresponding source and legal notices. Review the package license before distribution. The DeepSeek `chat-demo` is MIT; its license does not override Prism UI's license.

## Release validation

CI runs static analysis and all tests before publishing APKs; its artifact includes the resolved dependency lockfile. Android release builds disable app backup. The current signing configuration is inherited from the generated Flutter runner; a persistent production signing key must be configured separately before guaranteeing in-place upgrades. Prism Ultra remains the application default. Real GPU rendering and live API requests require device/API-key validation.
