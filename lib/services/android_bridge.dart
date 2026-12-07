import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Data explicitly shared into GlassSeek. The app imports it into the draft;
/// nothing here sends the text or files to an API.
class AndroidIncomingShare {
  const AndroidIncomingShare({
    this.text = '',
    this.files = const [],
    this.fromSelection = false,
    this.rejectedFiles = 0,
  });

  final String text;
  final List<PlatformFile> files;
  final bool fromSelection;
  final int rejectedFiles;

  factory AndroidIncomingShare.fromPlatform(Map<Object?, Object?> payload) {
    final rawFiles = payload['files'];
    return AndroidIncomingShare(
      text: (payload['text'] as String? ?? '').trim(),
      fromSelection: payload['fromSelection'] == true,
      rejectedFiles: (payload['rejectedFiles'] as int? ?? 0),
      files: [
        if (rawFiles is List)
          for (final file in rawFiles)
            if (file is Map &&
                file['name'] is String &&
                file['path'] is String &&
                file['size'] is int &&
                (file['size'] as int) > 0)
              PlatformFile(
                name: file['name'] as String,
                path: file['path'] as String,
                size: file['size'] as int,
              ),
      ],
    );
  }
}

/// One local microphone measurement. This contains no reconstructible audio.
class AndroidRecordingFrame {
  const AndroidRecordingFrame({
    required this.elapsed,
    required this.level,
    required this.ended,
  });

  /// Time represented by complete PCM samples actually captured.
  final Duration elapsed;

  /// RMS energy mapped from -60...0 dBFS to 0...1.
  final double level;

  /// The microphone stopped (e.g. activity backgrounded or duration limit).
  /// A completed WAV is still local until the user chooses to finish or cancel.
  final bool ended;

  static AndroidRecordingFrame? fromPlatform(Object? payload) {
    if (payload is! Map) return null;
    final milliseconds = payload['elapsedMs'];
    final level = payload['level'];
    if (milliseconds is! int ||
        milliseconds < 0 ||
        level is! num ||
        !level.isFinite) {
      return null;
    }
    return AndroidRecordingFrame(
      elapsed: Duration(milliseconds: milliseconds),
      level: level.clamp(0.0, 1.0).toDouble(),
      ended: payload['ended'] == true,
    );
  }
}

class AndroidBridge {
  AndroidBridge._();

  static const _channel = MethodChannel('glassseek/android');
  static final _shares = StreamController<AndroidIncomingShare>.broadcast();
  static final _sessions = StreamController<String>.broadcast();
  static final _messageLinks = StreamController<String>.broadcast();
  static final _recordingFrames =
      StreamController<AndroidRecordingFrame>.broadcast();
  static final _lastProgress = <String, DateTime>{};
  static bool _listening = false;
  static bool _reading = false;
  static bool _readAgain = false;

  static bool get available =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Stream<AndroidIncomingShare> get incoming {
    if (available) _listen();
    return _shares.stream;
  }

  static Stream<String> get openSession {
    if (available) _listen();
    return _sessions.stream;
  }

  static Stream<String> get messageLinks {
    if (available) _listen();
    return _messageLinks.stream;
  }

  static Stream<AndroidRecordingFrame> get recordingFrames {
    if (available) _listen();
    return _recordingFrames.stream;
  }

  static void _listen() {
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'sharingAvailable') {
        if (_shares.hasListener) await _dispatchIncoming();
      } else if (call.method == 'sessionAvailable') {
        if (_sessions.hasListener) {
          final session = await takeOpenSession();
          if (session != null) _sessions.add(session);
        }
      } else if (call.method == 'messageLinkAvailable' &&
          _messageLinks.hasListener) {
        final link = await takeMessageLink();
        if (link != null) _messageLinks.add(link);
      } else if (call.method == 'recordingFrame' &&
          _recordingFrames.hasListener) {
        final frame = AndroidRecordingFrame.fromPlatform(call.arguments);
        if (frame != null) _recordingFrames.add(frame);
      }
    });
  }

  static Future<void> _dispatchIncoming() async {
    if (_reading) {
      _readAgain = true;
      return;
    }
    _reading = true;
    try {
      do {
        _readAgain = false;
        final events = await takeIncoming();
        for (final event in events) {
          _shares.add(event);
        }
      } while (_readAgain);
    } finally {
      _reading = false;
    }
  }

  /// Drain pending cold-start or queued share intents after subscribing to
  /// [incoming]. A queue removes each delivered event atomically.
  static Future<List<AndroidIncomingShare>> takeIncoming() async {
    if (!available) return const [];
    _listen();
    try {
      final values = await _channel.invokeListMethod<Object?>('takeIncoming');
      return [
        for (final value in values ?? const [])
          if (value is Map<Object?, Object?>)
            AndroidIncomingShare.fromPlatform(value),
      ];
    } on MissingPluginException {
      return const [];
    }
  }

  static Future<String?> takeOpenSession() async {
    if (!available) return null;
    _listen();
    try {
      return await _channel.invokeMethod<String>('takeOpenSession');
    } on MissingPluginException {
      return null;
    }
  }

  static Future<String?> takeMessageLink() async {
    if (!available) return null;
    _listen();
    try {
      final raw = await _channel.invokeMethod<Object?>('takeMessageLink');
      return raw is String ? raw : null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<void> generationStarted(
    String id, {
    String title = 'GlassSeek',
  }) async {
    _lastProgress.remove(id);
    await _generation('generationStarted', {'id': id});
  }

  static Future<void> generationProgress(
    String id, {
    int? characters,
    String? stage,
  }) async {
    if (!available) return;
    final now = DateTime.now();
    final last = _lastProgress[id];
    if (last != null && now.difference(last).inMilliseconds < 900) return;
    _lastProgress[id] = now;
    await _generation('generationProgress', {
      'id': id,
      if (characters != null && characters >= 0) 'characters': characters,
      if (stage != null) 'stage': stage,
    });
  }

  static Future<void> generationFinished(
    String id, {
    required bool succeeded,
    bool cancelled = false,
  }) async {
    _lastProgress.remove(id);
    await _generation('generationFinished', {
      'id': id,
      'succeeded': succeeded,
      'cancelled': cancelled,
    });
  }

  static Future<void> _generation(
    String method,
    Map<String, Object?> value,
  ) async {
    if (!available) return;
    try {
      await _channel.invokeMethod<void>(method, value);
    } on MissingPluginException {
      // A plain Flutter host can still run the chat without Android services.
    } on PlatformException {
      // Starting or updating foreground service notifications is optional.
      // Android can prohibit foreground-service starts in the background.
    }
  }

  /// Launch the installed Android camera; never sends the photo itself.
  /// The returned temporary file fits the same attachment flow as the picker.
  static Future<PlatformFile?> capturePhoto() async {
    if (!available) return null;
    final shot = await _channel.invokeMapMethod<String, Object?>(
      'capturePhoto',
    );
    if (shot == null) return null;
    final name = shot['name'];
    final path = shot['path'];
    final size = shot['size'];
    if (name is! String ||
        !name.toLowerCase().endsWith('.jpg') ||
        path is! String ||
        path.isEmpty ||
        size is! int ||
        size <= 0 ||
        size > 64 * 1024 * 1024) {
      throw PlatformException(code: 'CAMERA_ERROR', message: '无法使用这张照片');
    }
    return PlatformFile(name: name, path: path, size: size);
  }

  static Future<PlatformFile?> pasteClipboardImage() async {
    if (!available) return null;
    final image = await _channel.invokeMapMethod<String, Object?>(
      'pasteClipboardImage',
    );
    final name = image?['name'];
    final path = image?['path'];
    final size = image?['size'];
    if (name is! String ||
        !RegExp(
          r'\.(?:jpe?g|png|webp|gif)$',
          caseSensitive: false,
        ).hasMatch(name) ||
        path is! String ||
        path.isEmpty ||
        size is! int ||
        size <= 0 ||
        size > 32 * 1024 * 1024) {
      if (path is String) await releaseClipboardImage(path);
      return null;
    }
    return PlatformFile(name: name, path: path, size: size);
  }

  static Future<void> releaseClipboardImage(String path) async {
    if (!available) return;
    await _channel.invokeMethod<void>('releaseClipboardImage', {'path': path});
  }

  static Future<void> startRecording() {
    if (available) _listen();
    return _audio('startRecording');
  }

  static Future<String?> finishRecording() async {
    if (!available) return null;
    return _channel.invokeMethod<String>('finishRecording');
  }

  static Future<void> cancelRecording() => _audio('cancelRecording');

  static Future<void> openAudioOutput(int id) =>
      _audio('openAudioOutput', {'id': id});

  static Future<void> writeAudioOutput(int id, Uint8List bytes) =>
      _audio('writeAudioOutput', {'id': id, 'bytes': bytes});

  static Future<void> finishAudioOutput(int id) =>
      _audio('finishAudioOutput', {'id': id});

  static Future<void> stopAudioOutput(int id) =>
      _audio('stopAudioOutput', {'id': id});

  static Future<void> _audio(
    String method, [
    Map<String, Object?> value = const {},
  ]) async {
    if (!available) {
      throw UnsupportedError('语音功能仅在 Android 上可用');
    }
    await _channel.invokeMethod<void>(method, value);
  }
}
