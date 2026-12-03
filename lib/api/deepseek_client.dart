import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import '../models/chat_message.dart';
import '../models/generation_settings.dart';
import 'request_history.dart';

class DeepSeekClient {
  DeepSeekClient({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;
  static const _base = 'https://api.deepseek.com/anthropic/v1';
  static const connectionTimeout = Duration(seconds: 30);
  static const idleTimeout = Duration(seconds: 90);
  static const totalTimeout = Duration(minutes: 10);

  Future<void> verifyKey(String key) async {
    final response = await _client
        .get(
          Uri.parse('https://api.deepseek.com/models'),
          headers: {'Authorization': 'Bearer $key'},
        )
        .timeout(connectionTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(_decodeError(response.body, response.statusCode));
    }
  }

  Stream<String> streamReply({
    required String apiKey,
    required List<ChatMessage> history,
    required bool thinking,
    required bool webSearch,
    GenerationSettings settings = const GenerationSettings(),
    ChatMessage? prefix,
    Future<void>? abortTrigger,
    void Function(List<Map<String, dynamic>> blocks)? onComplete,
    void Function(List<Map<String, dynamic>> blocks)? onProgress,
    void Function(String? reason)? onStop,
  }) async* {
    final messages = requestHistory(
      history,
      prefix: prefix,
      thinking: thinking,
    );
    bool hasBlock(String type) => messages.any((message) {
      final content = message['content'];
      return content is List &&
          content.whereType<Map>().any((b) => b['type'] == type);
    });
    final hasDocument = hasBlock('document');
    final hasImage = hasBlock('image');
    if (hasImage && settings.isPro) {
      throw const DeepSeekFailure('图片需要使用 DeepSeek Flash');
    }
    final link =
        settings.readLinks &&
        !hasDocument &&
        RegExp(
          r'https?://[^\s]+',
          caseSensitive: false,
        ).hasMatch(history.last.content);
    final payload = <String, dynamic>{
      'model': settings.model,
      'stream': true,
      if (settings.maxTokens != null) 'max_tokens': settings.maxTokens,
      if (settings.system.trim().isNotEmpty) 'system': settings.system.trim(),
      'messages': messages,
      'thinking': {'type': thinking ? 'enabled' : 'disabled'},
      if (thinking) 'output_config': {'effort': settings.effort},
      if (!thinking && settings.sampling == SamplingMode.temperature)
        'temperature': settings.temperature,
      if (settings.sampling == SamplingMode.topP &&
          ((thinking && !settings.isPro) || (!thinking && settings.isPro)))
        'top_p': thinking ? settings.topP.clamp(.95, 1) : settings.topP,
      if (!hasDocument && (webSearch || link))
        'tools': [
          if (webSearch)
            {'type': 'deepseek_web_search', 'name': 'deepseek_web_search'},
          if (link) {'type': 'deepseek_read_url', 'name': 'deepseek_read_url'},
        ],
      if (!hasDocument) 'safety_check': {'level': 'high'},
      if (!hasDocument) 'title': {'enabled': false},
    };
    final deadline = Completer<void>();
    final timer = Timer(totalTimeout, () => deadline.complete());
    final request =
        http.AbortableRequest(
            'POST',
            Uri.parse('$_base/messages'),
            abortTrigger: abortTrigger == null
                ? deadline.future
                : Future.any<void>([abortTrigger, deadline.future]),
          )
          ..headers.addAll({
            'x-api-key': apiKey,
            if (hasImage || hasDocument)
              'anthropic-beta': 'files-api-2025-04-14',
            'Content-Type': 'application/json',
            'Accept': 'text/event-stream',
          })
          ..body = jsonEncode(payload);

    final blocks = <int, Map<String, dynamic>>{};
    List<Map<String, dynamic>> snapshot() {
      final indices = blocks.keys.toList()..sort();
      return [
        for (final i in indices)
          Map<String, dynamic>.of(blocks[i]!)..remove('_partial_json'),
      ];
    }

    final data = <String>[];
    String? eventName;
    String? stopReason;
    try {
      final response = await _client.send(request).timeout(connectionTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await response.stream.bytesToString().timeout(
          connectionTimeout,
        );
        throw Exception(_decodeError(body, response.statusCode));
      }
      if (!(response.headers['content-type'] ?? '').toLowerCase().contains(
        'text/event-stream',
      )) {
        throw const FormatException('服务端没有返回 SSE 流。');
      }
      final lines = response.stream
          .timeout(idleTimeout)
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      await for (final line in lines) {
        if (line.isNotEmpty) {
          if (line.startsWith('event:')) eventName = line.substring(6).trim();
          if (line.startsWith('data:')) {
            final value = line.substring(5);
            data.add(value.startsWith(' ') ? value.substring(1) : value);
          }
          continue;
        }
        if (data.isEmpty) {
          eventName = null;
          continue;
        }
        final raw = data.join('\n');
        data.clear();
        final event = jsonDecode(raw);
        final type = eventName;
        eventName = null;
        if (event is! Map<String, dynamic>) {
          throw const FormatException('无效的 SSE 事件。');
        }
        if (type == 'error' ||
            event['type'] == 'error' ||
            event.containsKey('error')) {
          final error = event['error'];
          throw Exception(error is Map ? error['message'] ?? '服务端异常' : '服务端异常');
        }
        final index = event['index'];
        switch (event['type']) {
          case 'content_block_start':
            final value = event['content_block'];
            if (index is! int || value is! Map) {
              throw const FormatException('无效的内容块。');
            }
            final block = Map<String, dynamic>.from(value);
            blocks[index] = block;
            onProgress?.call(snapshot());
            final text = block['text'] as String? ?? '';
            if (block['type'] == 'text' && text.isNotEmpty) yield text;
            break;
          case 'content_block_delta':
            final delta = event['delta'];
            final block = blocks[index];
            if (block == null || delta is! Map) {
              throw const FormatException('内容块增量缺少对应的起始事件。');
            }
            switch (delta['type']) {
              case 'text_delta':
                final text = delta['text']?.toString() ?? '';
                block['text'] = (block['text']?.toString() ?? '') + text;
                onProgress?.call(snapshot());
                if (text.isNotEmpty) yield text;
                break;
              case 'thinking_delta':
                block['thinking'] =
                    (block['thinking']?.toString() ?? '') +
                    (delta['thinking']?.toString() ?? '');
                onProgress?.call(snapshot());
                break;
              case 'signature_delta':
                block['signature'] =
                    (block['signature']?.toString() ?? '') +
                    (delta['signature']?.toString() ?? '');
                break;
              case 'citations_delta':
                final citation = delta['citation'];
                if (citation is Map) {
                  block['citations'] = [
                    ...?(block['citations'] as List?),
                    Map<String, dynamic>.from(citation),
                  ];
                }
                break;
              case 'input_json_delta':
                block['_partial_json'] =
                    (block['_partial_json']?.toString() ?? '') +
                    (delta['partial_json']?.toString() ?? '');
                break;
            }
            break;
          case 'content_block_stop':
            final block = blocks[index];
            final partial = block?.remove('_partial_json');
            if (block != null && partial is String)
              block['input'] = jsonDecode(partial);
            onProgress?.call(snapshot());
            break;
          case 'message_delta':
            final delta = event['delta'];
            if (delta is Map)
              stopReason = delta['stop_reason'] as String? ?? stopReason;
            break;
          case 'message_stop':
            onStop?.call(stopReason);
            if (stopReason == 'refusal') throw const DeepSeekFailure('本次请求未完成');
            if (stopReason == 'tool_use')
              throw const DeepSeekFailure('无法完成此次工具调用');
            onComplete?.call(snapshot());
            return;
        }
      }
      throw const FormatException('连接在回复完成前断开，请重试。');
    } on TimeoutException {
      throw Exception('网络连接或响应超时，请重试。');
    } finally {
      timer.cancel();
      if (!deadline.isCompleted) deadline.complete();
    }
  }

  Future<Map<String, dynamic>> uploadFile({
    required String key,
    required String name,
    required Stream<List<int>> bytes,
    required int length,
    required bool image,
    Future<void>? abortTrigger,
  }) async {
    final deadline = Completer<void>();
    final timer = Timer(const Duration(minutes: 2), deadline.complete);
    final request =
        http.AbortableMultipartRequest(
            'POST',
            Uri.parse('$_base/files'),
            abortTrigger: abortTrigger == null
                ? deadline.future
                : Future.any([abortTrigger, deadline.future]),
          )
          ..headers.addAll({
            'x-api-key': key,
            'anthropic-beta': 'files-api-2025-04-14',
          });
    final extension = name.split('.').last.toLowerCase();
    if (!image) {
      request.fields['purpose'] =
          const {'pdf', 'doc', 'docx', 'ppt', 'pptx'}.contains(extension)
          ? 'rich_layout_recognition'
          : 'user_data';
    }
    final mime =
        const {
          'png': 'image/png',
          'jpg': 'image/jpeg',
          'jpeg': 'image/jpeg',
          'gif': 'image/gif',
          'webp': 'image/webp',
          'pdf': 'application/pdf',
          'txt': 'text/plain',
          'md': 'text/markdown',
          'csv': 'text/csv',
        }[extension] ??
        'application/octet-stream';
    request.files.add(
      http.MultipartFile(
        'file',
        bytes,
        length,
        filename: name,
        contentType: MediaType.parse(mime),
      ),
    );
    try {
      final response = await _client.send(request).timeout(connectionTimeout);
      final body = await response.stream.bytesToString().timeout(idleTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw DeepSeekFailure(_decodeError(body, response.statusCode));
      }
      final id = (jsonDecode(body) as Map)['id'];
      if (id is! String || id.isEmpty) throw const DeepSeekFailure('附件上传失败');
      return {
        'type': image ? 'image' : 'document',
        'source': {'type': 'file', 'file_id': id},
      };
    } finally {
      timer.cancel();
    }
  }

  String _decodeError(String body, int status) {
    try {
      final decoded = jsonDecode(body);
      final message = decoded['error']?['message'];
      if (message is String) return 'HTTP $status: $message';
    } catch (_) {}
    return 'HTTP $status: 请求失败';
  }

  void close() => _client.close();
}

class DeepSeekFailure implements Exception {
  const DeepSeekFailure(this.message);
  final String message;
  @override
  String toString() => message;
}
