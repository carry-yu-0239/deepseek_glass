import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

class ClassroomAudioChunk {
  ClassroomAudioChunk(this.path, this.startedAt, this.endedAt);
  final String path;
  final DateTime startedAt, endedAt;
}

class ClassroomAudioBatch {
  const ClassroomAudioBatch(
    this.chunks, {
    this.ended = false,
    this.error = false,
  });
  final List<ClassroomAudioChunk> chunks;
  final bool ended, error;
}

/// Separate from dictation: one capture stream stays open while bounded WAV
/// chunks are transcribed serially; nothing is mixed into the chat draft.
class ClassroomAudio {
  ClassroomAudio({http.Client? client}) : _client = client ?? http.Client();
  static const _channel = MethodChannel('glassseek/android');
  final http.Client _client;
  Completer<void>? _pending;
  bool _disposed = false;

  Future<void> start() => _channel.invokeMethod<void>('classroomStart');

  Future<ClassroomAudioBatch> take({
    bool stop = false,
    bool flush = false,
  }) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      stop ? 'classroomStop' : (flush ? 'classroomFlush' : 'classroomTake'),
    );
    return ClassroomAudioBatch(
      [
        for (final item
            in (result?['chunks'] as List? ?? const []).whereType<Map>())
          if (item['path'] is String &&
              item['startedAt'] is int &&
              item['endedAt'] is int)
            ClassroomAudioChunk(
              item['path'] as String,
              DateTime.fromMillisecondsSinceEpoch(item['startedAt'] as int),
              DateTime.fromMillisecondsSinceEpoch(item['endedAt'] as int),
            ),
      ],
      ended: result?['ended'] == true,
      error: result?['error'] == true,
    );
  }

  static Future<String> readPdf(String path) async =>
      await _channel.invokeMethod<String>('classroomReadPdf', {'path': path}) ??
      '';

  Future<String> transcribe(ClassroomAudioChunk chunk, String key) async {
    final abort = Completer<void>();
    _pending = abort;
    final deadline = Timer(const Duration(seconds: 38), () {
      if (!abort.isCompleted) abort.complete();
    });
    final file = File(chunk.path);
    try {
      final size = await file.length();
      if (size <= 44 || size > 650000 || _disposed) return '';
      final request =
          http.AbortableMultipartRequest(
              'POST',
              Uri.parse('https://api.deepseek.com/v1/tools/asr'),
              abortTrigger: abort.future,
            )
            ..headers['Authorization'] = 'Bearer $key'
            ..files.add(
              http.MultipartFile(
                'file',
                file.openRead(),
                size,
                filename: 'classroom.wav',
                contentType: MediaType('audio', 'wav'),
              ),
            );
      final response = await http.Response.fromStream(
        await _client.send(request),
      );
      if (response.statusCode != 200) {
        throw StateError('语音识别失败（${response.statusCode}）');
      }
      final value = jsonDecode(utf8.decode(response.bodyBytes));
      if (value is! Map || value['text'] is! String) {
        throw StateError('无法读取识别结果');
      }
      return (value['text'] as String).trim();
    } finally {
      if (identical(_pending, abort)) _pending = null;
      deadline.cancel();
      await discard(chunk);
    }
  }

  Future<void> discard(ClassroomAudioChunk chunk) async {
    try {
      await File(chunk.path).delete();
    } on FileSystemException {
      // Native startup also expires orphaned audio cache.
    }
  }

  void dispose() {
    _disposed = true;
    final pending = _pending;
    if (pending != null && !pending.isCompleted) pending.complete();
    _client.close();
    unawaited(
      take(stop: true)
          .then((batch) async {
            for (final chunk in batch.chunks) {
              await discard(chunk);
            }
          })
          .catchError((Object _) {}),
    );
  }
}
