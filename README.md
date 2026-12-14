# GlassSeek

Flutter DeepSeek client with Prism UI liquid-glass styling and BYOK.

## Requirements

- Flutter 3.50.1 (the version used in CI) and its bundled Dart SDK
- Android or iOS device
- Python 3.11+ for generating the bundled PDF font
- DeepSeek API key from https://platform.deepseek.com/

## Run

This source bundle contains the Flutter application layer. Generate the native Android/iOS runner once, then run it:

```bash
flutter create --no-pub --platforms android --org=com.carryyu.glassseek --project-name=deepseek_glass .
python3 platform/android/apply_overlay.py
python3 -m pip install fonttools==4.61.1
python3 tool/prepare_pdf_font.py
flutter pub get
flutter run
```

The font setup is a one-time build step on Linux. If you have the pinned Noto Sans CJK TTC, pass its path as `--ttc` to avoid downloading it (also works off Linux). The Android APK bundles the generated font and its OFL license; exporting PDFs never needs a network connection.

The overlay adds Android share targets, selected-text actions, camera capture, audio capture/playback, local PDF text extraction, and generation notifications. The notification service keeps generation active while the app is backgrounded; force-stop or process destruction ends active requests.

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
- Android share and selection entry points, DeepSeek speech, generation notifications, range-previewed Markdown/searchable PDF/PNG/JSON conversation export.
- Prism appearance settings and two-column tablet workspace. On phones, the native dock orders History, Chat, and Settings and clears the keyboard area. The composer uses a unified microphone/send control with a hold-and-release per-message mode picker. Reading typography (family, line and letter spacing) is persisted separately from font size. Anchored glass menus and reduced-motion fallbacks use Prism controls.

`prism_ui` is GPL-3.0. This app depends on it directly; if you distribute the app, the combined work may be subject to GPL-3.0 obligations, including corresponding source and legal notices. Review the package license before distribution. The DeepSeek `chat-demo` is MIT; its license does not override Prism UI's license.

## Classroom mode

Choose **进入课堂** on a new chat or use **More → Classroom**. Choose **开启课堂并加课件** to enable the mode and select a file. Add HTML (static body text only), TXT/Markdown, subtitles, DOCX/PPTX, or a text-based PDF on Android. Classroom materials are parsed locally; scanned PDFs without a text layer are not indexed. Transcripts and excerpts are stored separately per conversation and encrypted on device.

On Android, **Start transcription** keeps recording while using GlassSeek in the foreground, including when the classroom panel is closed. The explicitly enabled audio stream is split into short chunks and sent to DeepSeek speech recognition, then the app discards the corresponding cached audio. Pause from the panel, leave the classroom conversation, or background the app to stop capture. No mic permission is needed to read files or existing transcript text.

To ask about a specific passage, quote the whole transcript row or select the text range and tap **Quote selection**. Direct questions rank relevant documents and transcript snippets and retain a small recent window. Only the current evidence bundle is sent alongside the question; assistant feedback uses classroom citation IDs. Everyday chats are unchanged.

The answer action shows verified text sent with the question separately from current local results. **课后复习** next to the composer opens saved problems and the last five eligible questions. Standalone lessons use separate encrypted notes. Project classrooms keep their existing shared study map. [See the walkthrough](docs/lesson/README.md).

The appearance palette supports neutral gray, stock presets, one custom seed, or the Android 12+ system accent. Both light and dark roles are derived from the same seed.

## Knowledge library

Use **收藏** under a completed answer to select an excerpt, name it and add tags. **资料库 → 知识收藏** lets you search available entries, jump to the original reply and explicitly quote into an eligible chat. The original revision and permissions must still match; a revoked source cannot become new context. Exported JSON contains the chosen messages and allowed metadata, not encryption keys, the complete classroom store or a full device backup.

## Release validation

CI runs static analysis and all tests before publishing APKs; its artifact includes the resolved dependency lockfile, SHA-256 checksum and verified package/signing certificate report. Android release builds disable app backup. The current signing configuration is inherited from the generated Flutter runner; a persistent production signing key must be configured separately before guaranteeing in-place upgrades. Prism Ultra remains the application default. Real GPU rendering and live API requests require device/API-key validation.

## GlassSeek Web

[打开网页版](https://carry-yu-0239.github.io/deepseek_glass/)。网页和 Android 使用同一份 Flutter 与 Prism UI 代码。网页直接向 DeepSeek 发起请求，不经过 GitHub 代理。浏览器里的会话与设置和 Android 各自保存；清除站点数据会清除网页记录。聊天中可选取浏览器文件，课堂可加入文本或静态 HTML；Android 项目与资料库、系统拍照、后台通知、课堂持续录音和本地 PDF 课件文字提取暂未移植到网页。

### 本地构建与部署

用 Flutter 3.50.1，先按上面的步骤生成 PDF 字体，并在同一个 Python 环境安装 `Brotli==1.2.1`（用于读取 WOFF2 授权信息），然后运行：

```sh
bash tool/check_web.sh build/web /deepseek_glass/
```

Web 构建会镜像 Flutter 当前版本的 Noto 字体分片。网页只按需请求相同站点的分片；PDF 字体在实际导出时才会加载。

在 HTTP 服务器的 `/deepseek_glass/` 路径下访问构建产物。首次发布需要在仓库 **Settings → Pages → Build and deployment → Source** 中选择 **GitHub Actions**。以后的相关 `main` 推送会自动构建和发布；也可在 **Actions → Build GlassSeek Web and Deploy to Pages** 手动运行。PR 只构建、不部署。Web 不会替换 Android 的 APK Release。
