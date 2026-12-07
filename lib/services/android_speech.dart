import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import 'android_bridge.dart';

/// Dart implementation of the official DeepSeek speech tools. Device audio
/// only leaves the cache when the user finishes recording or requests TTS.
class DeepSeekSpeech {
  DeepSeekSpeech({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;
  Completer<void>? _speakingAbort;
  Completer<void>? _transcribingAbort;
  final _sealedTranscriptions = <Completer<void>>{};
  int _speechId = 0;
  int _recordingEpoch = 0;
  bool _disposed = false;

  static const _tools = 'https://api.deepseek.com/v1/tools';
  static const _asrTimeout = Duration(seconds: 75);
  static const _ttsTimeout = Duration(seconds: 60);
  static const _maxWavBytes = 8 * 1024 * 1024;
  static const _maxTextChunk = 1800;

  bool get available => AndroidBridge.available;

  Stream<AndroidRecordingFrame> get recordingFrames =>
      AndroidBridge.recordingFrames;

  Future<void> startRecording() {
    if (_disposed) throw StateError('录音不可用');
    ++_recordingEpoch;
    _abortTranscription();
    return AndroidBridge.startRecording();
  }

  Future<void> cancelRecording() async {
    ++_recordingEpoch;
    _abortTranscription();
    if (available) await AndroidBridge.cancelRecording();
  }

  void _abortTranscription() {
    final pending = _transcribingAbort;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  /// Releases the microphone before the resulting private file is uploaded.
  Future<SealedDictation?> sealRecording() async {
    if (_disposed) return null;
    final epoch = _recordingEpoch;
    final path = await AndroidBridge.finishRecording();
    if (path == null) return null;
    final clip = SealedDictation._(File(path));
    if (_disposed || epoch != _recordingEpoch) {
      await clip.discard();
      return null;
    }
    return clip;
  }

  /// Detached requests do not share the native microphone's lifetime. Starting
  /// or cancelling a different recording cannot cancel this sealed job.
  Future<String> transcribeSealed(
    SealedDictation clip,
    String apiKey, {
    required Future<void> cancel,
    required bool Function() authorized,
  }) async {
    final file = clip._claim();
    if (file == null) return '';
    final abort = Completer<void>();
    _sealedTranscriptions.add(abort);
    unawaited(
      cancel.then((_) {
        if (!abort.isCompleted) abort.complete();
      }),
    );
    try {
      return await _transcribe(
        file,
        apiKey,
        abort,
        () => !_disposed && !abort.isCompleted && authorized(),
      );
    } finally {
      _sealedTranscriptions.remove(abort);
    }
  }

  Future<String> stopRecordingAndTranscribe(String apiKey) async {
    if (_disposed) return '';
    final epoch = _recordingEpoch;
    bool isCurrent() => !_disposed && epoch == _recordingEpoch;
    final clip = await sealRecording();
    if (clip == null) return '';
    final file = clip._claim();
    if (file == null) return '';
    final abort = Completer<void>();
    _abortTranscription();
    _transcribingAbort = abort;
    try {
      return await _transcribe(file, apiKey, abort, isCurrent);
    } finally {
      if (identical(_transcribingAbort, abort)) _transcribingAbort = null;
    }
  }

  Future<String> _transcribe(
    File file,
    String apiKey,
    Completer<void> abort,
    bool Function() allowed,
  ) async {
    var timedOut = false;
    final timer = Timer(_asrTimeout, () {
      if (!abort.isCompleted) {
        timedOut = true;
        abort.complete();
      }
    });
    Stream<List<int>> body() async* {
      await for (final bytes in file.openRead()) {
        if (!allowed()) throw const SpeechException('录音识别已取消');
        yield bytes;
      }
    }

    try {
      if (!allowed()) return '';
      final length = await file.length();
      if (!allowed() || length <= 44 || length > _maxWavBytes) return '';
      final request = http.AbortableMultipartRequest(
        'POST',
        Uri.parse('$_tools/asr'),
        abortTrigger: abort.future,
      );
      request.headers['Authorization'] = 'Bearer $apiKey';
      request.files.add(
        http.MultipartFile(
          'file',
          body(),
          length,
          filename: 'recording.wav',
          contentType: MediaType('audio', 'wav'),
        ),
      );
      final response = await http.Response.fromStream(
        await _client.send(request),
      );
      if (timedOut) throw const SpeechException('语音识别超时，请重试');
      if (!allowed()) return '';
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw SpeechException('语音识别失败', response.statusCode);
      }
      final value = jsonDecode(utf8.decode(response.bodyBytes));
      if (value is! Map || value['text'] is! String) {
        throw const SpeechException('无法读取识别结果');
      }
      return (value['text'] as String).trim();
    } on Object {
      if (timedOut) throw const SpeechException('语音识别超时，请重试');
      if (!allowed()) return '';
      rethrow;
    } finally {
      timer.cancel();
      await _delete(file);
    }
  }

  /// Resolves once playback finishes, or once stopped by the user.
  Future<void> speak(
    String apiKey,
    String text, {
    String voice = 'stella',
  }) async {
    if (!available || _disposed) throw StateError('朗读不可用');
    if (voice != 'stella' && voice != 'tide') {
      throw ArgumentError.value(voice, 'voice');
    }
    final pieces = speechChunks(text);
    if (pieces.isEmpty) return;
    await stopSpeaking();
    if (_disposed) return;
    final abort = Completer<void>();
    final id = ++_speechId;
    _speakingAbort = abort;
    try {
      for (final part in pieces) {
        if (abort.isCompleted || id != _speechId) return;
        final request = http.AbortableRequest(
          'POST',
          Uri.parse('$_tools/tts'),
          abortTrigger: abort.future,
        );
        request.headers['Authorization'] = 'Bearer $apiKey';
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode({
          'text': part,
          'voice_id': voice,
          'format': 'pcm',
          'filter_markdown': true,
        });
        final response = await _client.send(request).timeout(_ttsTimeout);
        if (response.statusCode < 200 || response.statusCode >= 300) {
          await response.stream.drain<void>().timeout(_ttsTimeout);
          throw SpeechException('朗读失败', response.statusCode);
        }
        if (abort.isCompleted || id != _speechId) return;
        await AndroidBridge.openAudioOutput(id);

        // API PCM is little-endian Int16 mono at 24 kHz. Preserve the last
        // byte of an incomplete sample across arbitrary network boundaries.
        int? leftover;
        await for (final chunk in response.stream.timeout(_ttsTimeout)) {
          if (abort.isCompleted || id != _speechId) return;
          final joined = Uint8List(chunk.length + (leftover == null ? 0 : 1));
          final prefix = leftover == null ? 0 : 1;
          if (leftover != null) joined[0] = leftover;
          joined.setRange(prefix, joined.length, chunk);
          final end = joined.length & ~1;
          leftover = end == joined.length ? null : joined.last;
          for (var offset = 0; offset < end; offset += 8192) {
            if (abort.isCompleted || id != _speechId) return;
            final boundary = offset + 8192 < end ? offset + 8192 : end;
            await AndroidBridge.writeAudioOutput(
              id,
              Uint8List.sublistView(joined, offset, boundary),
            );
          }
        }
        await AndroidBridge.finishAudioOutput(id);
      }
    } on Object {
      if (!abort.isCompleted && id == _speechId && !_disposed) rethrow;
    } finally {
      if (!abort.isCompleted) abort.complete();
      if (id == _speechId) {
        _speakingAbort = null;
        await AndroidBridge.stopAudioOutput(id);
      }
    }
  }

  Future<void> stopSpeaking() async {
    final interrupt = _speakingAbort;
    if (interrupt != null && !interrupt.isCompleted) interrupt.complete();
    final id = _speechId;
    _speechId++;
    _speakingAbort = null;
    if (available && id > 0) await AndroidBridge.stopAudioOutput(id);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final task in _sealedTranscriptions) {
      if (!task.isCompleted) task.complete();
    }
    _client.close();
    await Future.wait([cancelRecording(), stopSpeaking()]);
  }

  // Segment on sentence boundaries where possible; fall back to Unicode
  // scalar boundaries rather than splitting a surrogate pair.
  @visibleForTesting
  static List<String> speechChunks(String markdown) {
    final text = markdown.trim();
    if (text.isEmpty) return const [];
    final scalars = text.runes.toList(growable: false);
    const separators = {0x0a, 0x3002, 0xff1f, 0xff01, 0x2e, 0x21, 0x3f};
    final pieces = <String>[];
    for (var start = 0; start < scalars.length;) {
      var end = start + _maxTextChunk;
      if (end >= scalars.length) {
        end = scalars.length;
      } else {
        for (var i = end - 1; i > start + _maxTextChunk ~/ 2; i--) {
          if (separators.contains(scalars[i])) {
            end = i + 1;
            break;
          }
        }
      }
      final piece = String.fromCharCodes(scalars.getRange(start, end)).trim();
      if (piece.isNotEmpty) pieces.add(piece);
      start = end;
    }
    return pieces;
  }

  static Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // Recording cache is cleaned periodically by the native bridge.
    }
  }
}

/// One private temporary WAV. It may be consumed once or discarded unused.
class SealedDictation {
  SealedDictation._(this._file);
  File? _file;

  File? _claim() {
    final file = _file;
    _file = null;
    return file;
  }

  Future<void> discard() async {
    final file = _claim();
    if (file != null) await DeepSeekSpeech._delete(file);
  }
}

class SpeechException implements Exception {
  const SpeechException(this.message, [this.status]);
  final String message;
  final int? status;
  @override
  String toString() => status == null ? message : '$message ($status)';
}
