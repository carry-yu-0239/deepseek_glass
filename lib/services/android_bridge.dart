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

class AndroidBridge {
  AndroidBridge._();

  static const _channel = MethodChannel('glassseek/android');
  static final _shares = StreamController<AndroidIncomingShare>.broadcast();
  static final _sessions = StreamController<String>.broadcast();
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

  static Future<void> startRecording() => _audio('startRecording');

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
