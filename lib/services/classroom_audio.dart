import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import '../models/classroom_audio_job.dart';

enum ClassroomAsrFailureKind { retryable, account, invalidAudio, cancelled }

class ClassroomAsrFailure implements Exception {
  const ClassroomAsrFailure(this.kind, this.message, {this.httpStatus});
  final ClassroomAsrFailureKind kind;
  final String message;
  final int? httpStatus;
  @override
  String toString() => message;
}

class ClassroomAsrResult {
  const ClassroomAsrResult(this.text, {this.providerRequestId});
  final String text;
  final String? providerRequestId;
}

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

class DurableClassroomOffer {
  const DurableClassroomOffer(this.job, this.path);
  final AudioJob job;
  final String? path;
}

class ClassroomCaptureFence {
  const ClassroomCaptureFence(
    this.captureEpoch,
    this.sealedThrough,
    this.capturedThrough,
  );
  final String captureEpoch;
  final int sealedThrough, capturedThrough;
}

class DurableClassroomBatch {
  const DurableClassroomBatch(
    this.offers, {
    required this.ended,
    required this.error,
    this.fence,
  });
  final List<DurableClassroomOffer> offers;
  final bool ended, error;
  final ClassroomCaptureFence? fence;
}

/// Separate from dictation: one capture stream stays open while bounded WAV
/// chunks are transcribed serially; nothing is mixed into the chat draft.
class ClassroomAudio {
  ClassroomAudio({http.Client? client}) : _client = client ?? http.Client();
  static const _channel = MethodChannel('glassseek/android');
  final http.Client _client;
  final _pending = <Completer<void>>{};
  bool _disposed = false;

  Future<void> start({String? classroomId, String? captureEpoch}) =>
      _channel.invokeMethod<void>(
        'classroomStart',
        classroomId == null && captureEpoch == null
            ? null
            : {'classroomId': classroomId, 'captureEpoch': captureEpoch},
      );

  static ClassroomCaptureFence? _fence(Map<String, dynamic>? map) {
    final epoch = map?['captureEpoch'];
    final sealed = map?['sealedThrough'];
    final captured = map?['capturedThrough'];
    if (epoch is! String ||
        epoch.isEmpty ||
        sealed is! int ||
        captured is! int ||
        sealed < 0 ||
        captured < sealed)
      return null;
    return ClassroomCaptureFence(epoch, sealed, captured);
  }

  Future<ClassroomCaptureFence?> captureFence(String classroomId) async =>
      _fence(
        await _channel.invokeMapMethod<String, dynamic>('classroomFence', {
          'classroomId': classroomId,
        }),
      );

  Future<DurableClassroomBatch> takeDurable(
    String classroomId, {
    bool stop = false,
    bool flush = false,
    int authRevision = 0,
  }) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      stop ? 'classroomStop' : (flush ? 'classroomFlush' : 'classroomTake'),
      {'classroomId': classroomId},
    );
    final offers = <DurableClassroomOffer>[];
    var invalid = false;
    for (final item in (result?['chunks'] as List? ?? const [])) {
      try {
        final row = item as Map;
        final gap = row['gap'] == null
            ? null
            : AudioGapReason.values.byName(row['gap'] as String);
        final path = row['path'] as String?;
        if ((gap == null && (path == null || path.isEmpty)) ||
            (gap != null && path != null))
          throw const FormatException();
        DateTime time(String key) =>
            DateTime.fromMillisecondsSinceEpoch(row[key] as int, isUtc: true);
        offers.add(
          DurableClassroomOffer(
            AudioJob(
              classroomId: classroomId,
              captureEpoch: row['captureEpoch'] as String,
              captureSeq: row['captureSeq'] as int,
              chunkId: row['chunkId'] as String,
              sampleStart: row['sampleStart'] as int,
              sampleEnd: row['sampleEnd'] as int,
              startedAt: time('startedAt'),
              endedAt: time('endedAt'),
              byteLength: row['bytes'] as int,
              expiresAt: time('expiresAt'),
              authRevision: authRevision,
              gapReason: gap,
            ),
            path,
          ),
        );
      } on Object {
        // Do not ACK anything unrecognized, and expose this owner-specific error.
        invalid = true;
      }
    }
    return DurableClassroomBatch(
      List.unmodifiable(offers),
      ended: result?['ended'] == true,
      error: invalid || result?['error'] == true,
      fence: _fence(result),
    );
  }

  Future<void> acknowledge(String classroomId, Iterable<String> chunks) async {
    final ids = chunks.toSet().toList();
    if (ids.isEmpty) return;
    await _channel.invokeMethod<void>('classroomAck', {
      'classroomId': classroomId,
      'chunkIds': ids,
    });
  }

  Future<void> deletePending(String classroomId) => _channel.invokeMethod<void>(
    'classroomDeletePending',
    {'classroomId': classroomId},
  );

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

  static Future<List<String>> readPdfPages(String path) async =>
      await _channel.invokeListMethod<String>('classroomReadPdfPages', {
        'path': path,
      }) ??
      const [];

  /// Recognizes one already-retained audio job. The queue, not the transport,
  /// owns its source data and decides when a result or gap allows release.
  Future<ClassroomAsrResult> recognize(
    Uint8List wav,
    String key, {
    Future<void>? cancel,
    Duration timeout = const Duration(seconds: 38),
  }) => _request(
    Stream.value(wav),
    wav.length,
    key,
    cancel: cancel,
    timeout: timeout,
  );

  Future<ClassroomAsrResult> _request(
    Stream<List<int>> wav,
    int length,
    String key, {
    Future<void>? cancel,
    Duration timeout = const Duration(seconds: 38),
  }) async {
    if (_disposed) {
      throw const ClassroomAsrFailure(
        ClassroomAsrFailureKind.cancelled,
        '已取消转录',
      );
    }
    if (length <= 44 || length > AudioJob.maxWavBytes) {
      throw const ClassroomAsrFailure(
        ClassroomAsrFailureKind.invalidAudio,
        '录音分片大小无效',
      );
    }
    final abort = Completer<void>();
    _pending.add(abort);
    var cancelled = false;
    void abortRequest() {
      if (!abort.isCompleted) abort.complete();
    }

    if (cancel != null) {
      unawaited(
        cancel.then<void>(
          (_) {
            cancelled = true;
            abortRequest();
          },
          onError: (Object _, StackTrace _) {
            cancelled = true;
            abortRequest();
          },
        ),
      );
    }
    try {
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
                wav,
                length,
                filename: 'classroom.wav',
                contentType: MediaType('audio', 'wav'),
              ),
            );
      final response =
          await (() async => http.Response.fromStream(
            await _client.send(request),
          ))().timeout(
            timeout,
            onTimeout: () {
              abortRequest();
              throw const ClassroomAsrFailure(
                ClassroomAsrFailureKind.retryable,
                '转录请求超时',
              );
            },
          );
      if (_disposed || cancelled) {
        throw const ClassroomAsrFailure(
          ClassroomAsrFailureKind.cancelled,
          '已取消转录',
        );
      }
      final status = response.statusCode;
      if (status != 200) {
        final kind = switch (status) {
          401 || 402 || 403 => ClassroomAsrFailureKind.account,
          408 || 429 || >= 500 => ClassroomAsrFailureKind.retryable,
          _ => ClassroomAsrFailureKind.invalidAudio,
        };
        throw ClassroomAsrFailure(kind, '语音识别失败（$status）', httpStatus: status);
      }
      final value = jsonDecode(utf8.decode(response.bodyBytes));
      if (value is! Map || value['text'] is! String) {
        throw const ClassroomAsrFailure(
          ClassroomAsrFailureKind.retryable,
          '无法读取识别结果',
        );
      }
      final text = (value['text'] as String).trim();
      if (text.length > 24000) {
        throw const ClassroomAsrFailure(
          ClassroomAsrFailureKind.retryable,
          '识别结果超出容量',
        );
      }
      final requestId =
          response.headers['x-request-id'] ?? response.headers['request-id'];
      return ClassroomAsrResult(text, providerRequestId: requestId);
    } on ClassroomAsrFailure {
      rethrow;
    } on Object {
      if (_disposed || cancelled) {
        throw const ClassroomAsrFailure(
          ClassroomAsrFailureKind.cancelled,
          '已取消转录',
        );
      }
      throw const ClassroomAsrFailure(
        ClassroomAsrFailureKind.retryable,
        '暂时无法连接转录服务',
      );
    } finally {
      _pending.remove(abort);
    }
  }

  /// Legacy capture loop uses this until ownership is handed to the spool.
  Future<String> transcribe(ClassroomAudioChunk chunk, String key) async {
    final file = File(chunk.path);
    try {
      final size = await file.length();
      if (size <= 44 || size > AudioJob.maxWavBytes || _disposed) return '';
      return (await _request(file.openRead(), size, key)).text;
    } on ClassroomAsrFailure catch (failure) {
      throw StateError(failure.message);
    } finally {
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

  void dispose({bool stopNative = true}) {
    _disposed = true;
    for (final pending in _pending) {
      if (!pending.isCompleted) pending.complete();
    }
    _client.close();
    if (!stopNative) return;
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
