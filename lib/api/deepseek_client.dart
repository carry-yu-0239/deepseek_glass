import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:uuid/uuid.dart';
import '../models/chat_message.dart';
import '../models/context_manifest.dart';
import '../models/generation_settings.dart';
import '../models/reply_failure.dart';
import '../models/usage.dart';
import '../models/web_reply_citation.dart';
import 'request_history.dart';
import 'context_compiler.dart';
import 'prepared_wire_request.dart';

class DeepSeekClient {
  DeepSeekClient({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;
  static const _base = 'https://api.deepseek.com/anthropic/v1';
  static const connectionTimeout = Duration(seconds: 30);
  static const idleTimeout = Duration(seconds: 90);
  static const totalTimeout = Duration(minutes: 10);

  /// Configure one client per run. Observers are captured per request.
  bool generateTitle = false;
  void Function(String title)? onTitle;
  void Function(DeepSeekUsage latest)? onUsage;
  void Function(GenerationSettings settings)? onEffectiveSettings;
  void Function(ContextManifest manifest)? onContextCompiled;
  void Function(PreparedWireRequest request)? onPreparedRequest;
  void Function(WebReplyCitation citation)? onWebCitation;

  /// Fast path for UI state. Text fragments come from [streamReply] itself.
  void Function(DeepSeekBlockUpdate update)? onBlockUpdate;

  // The high-safety / web / title extension ignores custom sampling. The
  // document path retains its existing compatibility envelope without web tools.
  static List<SamplingMode> supportedSampling({
    required GenerationSettings settings,
    required bool thinking,
    required bool hasDocument,
  }) => [
    SamplingMode.automatic,
    if (hasDocument && !thinking) SamplingMode.temperature,
    if (hasDocument &&
        ((thinking && !settings.isPro) || (!thinking && settings.isPro)))
      SamplingMode.topP,
  ];

  Future<DeepSeekBalance> fetchBalance(String key) async {
    final response = await _client
        .get(
          Uri.parse('https://api.deepseek.com/user/balance'),
          headers: {
            'Authorization': 'Bearer $key',
            'Accept': 'application/json',
          },
        )
        .timeout(connectionTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw DeepSeekFailure(switch (response.statusCode) {
        401 || 403 => 'API Key 无效',
        429 => '查询过于频繁',
        _ => '余额查询失败（${response.statusCode}）',
      });
    }
    final data = jsonDecode(utf8.decode(response.bodyBytes));
    if (data is! Map) throw const FormatException('余额响应格式有误');
    return DeepSeekBalance.fromJson(data);
  }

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
    final CompiledContext context;
    try {
      context = const ContextCompiler().compile(
        history,
        settings,
        prefix: prefix,
      );
    } on ContextLimit catch (error) {
      throw switch (error.reason) {
        ContextLimitReason.currentImage => const DeepSeekFailure(
          '图片需要使用 DeepSeek Flash',
          kind: ReplyFailureKind.attachment,
        ),
        ContextLimitReason.mandatoryOverBudget => const DeepSeekFailure(
          '本轮内容超出上限',
          kind: ReplyFailureKind.contextLimit,
        ),
      };
    }
    onContextCompiled?.call(context.manifest);
    final messages = requestHistory(
      context.history,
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
      throw const DeepSeekFailure(
        '图片需要使用 DeepSeek Flash',
        kind: ReplyFailureKind.attachment,
      );
    }
    final link =
        settings.readLinks &&
        !hasDocument &&
        RegExp(
          r'https?://[^\s]+',
          caseSensitive: false,
        ).hasMatch(history.last.content);
    final permittedSampling = supportedSampling(
      settings: settings,
      thinking: thinking,
      hasDocument: hasDocument,
    );
    final sampling = permittedSampling.contains(settings.sampling)
        ? settings.sampling
        : SamplingMode.automatic;
    // The official integrated title is free and needs no separate request.
    // Do not use it if that would disable genuinely supported document sampling.
    final wantsTitle =
        generateTitle && prefix == null && sampling == SamplingMode.automatic;
    final titleObserver = onTitle;
    final usageObserver = onUsage;
    final blockObserver = onBlockUpdate;
    final citationObserver = onWebCitation;
    var outputUnits = 0;
    final startedAt = DateTime.now().toUtc();
    var usage = DeepSeekUsageRecord(
      id: const Uuid().v4(),
      model: settings.model,
      startedAt: startedAt,
      reportedAt: startedAt,
      measured: false,
      purpose: prefix == null
          ? DeepSeekUsagePurpose.chat
          : DeepSeekUsagePurpose.continuation,
    );
    void updateUsage(Object? raw, {required bool complete}) {
      if (raw is! Map ||
          !raw.keys.any(
            const {
              'input_tokens',
              'cache_read_input_tokens',
              'cache_creation_input_tokens',
              'output_tokens',
              'server_tool_use',
            }.contains,
          )) {
        return;
      }
      usage = usage.withProvider(
        usage: raw,
        reportedAt: DateTime.now().toUtc(),
        complete: complete,
      );
      usageObserver?.call(DeepSeekUsage([usage]));
    }

    final payload = <String, dynamic>{
      'model': settings.model,
      'stream': true,
      if (settings.maxTokens != null) 'max_tokens': settings.maxTokens,
      if (settings.system.trim().isNotEmpty) 'system': settings.system.trim(),
      'messages': messages,
      'thinking': {'type': thinking ? 'enabled' : 'disabled'},
      if (thinking) 'output_config': {'effort': settings.effort},
      if (sampling == SamplingMode.temperature)
        'temperature': settings.temperature,
      if (sampling == SamplingMode.topP)
        'top_p': thinking ? settings.topP.clamp(.95, 1) : settings.topP,
      if (!hasDocument && (webSearch || link))
        'tools': [
          if (webSearch)
            {'type': 'deepseek_web_search', 'name': 'deepseek_web_search'},
          if (link) {'type': 'deepseek_read_url', 'name': 'deepseek_read_url'},
        ],
      if (!hasDocument) 'safety_check': {'level': 'high'},
      if (wantsTitle || !hasDocument) 'title': {'enabled': wantsTitle},
    };
    onEffectiveSettings?.call(
      GenerationSettings.fromJson({
        ...settings.toJson(),
        'thinking': thinking,
        'search': !hasDocument && webSearch,
        'readLinks': link,
        'sampling': sampling.name,
        if (sampling == SamplingMode.topP) 'topP': payload['top_p'],
      }),
    );
    final prepared = PreparedWireRequest.capture(payload);
    onPreparedRequest?.call(prepared);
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
          ..body = prepared.body;

    final blocks = SplayTreeMap<int, _StreamBlock>();
    List<Map<String, dynamic>> snapshot({bool includeText = true}) => [
      for (final block in blocks.values)
        block.snapshot(includeText: includeText),
    ];
    void announce(_StreamBlock block, {bool legacy = true, bool live = true}) {
      if (legacy) onProgress?.call(snapshot());
      if (live && blockObserver != null) {
        blockObserver(
          block.update ??= DeepSeekBlockUpdate._(
            block.type,
            block.toolName,
            snapshot,
          ),
        );
      }
    }

    final data = <String>[];
    String? eventName;
    String? stopReason;
    String? suggestedTitle;
    var attempted = false;
    try {
      attempted = true;
      final response = await _client.send(request).timeout(connectionTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await response.stream.bytesToString().timeout(
          connectionTimeout,
        );
        throw DeepSeekFailure(
          _decodeError(body, response.statusCode),
          statusCode: response.statusCode,
        );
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
          final category = error is Map ? error['type'] : null;
          throw DeepSeekFailure(
            '服务端异常',
            kind: switch (category) {
              'authentication_error' ||
              'permission_error' => ReplyFailureKind.authentication,
              'rate_limit_error' => ReplyFailureKind.rateLimited,
              'overloaded_error' || 'api_error' => ReplyFailureKind.service,
              _ => ReplyFailureKind.response,
            },
          );
        }
        final index = event['index'];
        switch (event['type']) {
          case 'message_start':
            final message = event['message'];
            if (message is Map) updateUsage(message['usage'], complete: false);
            break;
          case 'content_block_start':
            final value = event['content_block'];
            if (index is! int || value is! Map) {
              throw const FormatException('无效的内容块。');
            }
            final block = _StreamBlock(Map<String, dynamic>.from(value));
            blocks[index] = block;
            announce(block);
            final text = value['text'];
            if (block.type == 'text' && text is String && text.isNotEmpty) {
              outputUnits += text.length;
              yield text;
            }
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
                block.append('text', text);
                announce(block, live: false);
                if (text.isNotEmpty) {
                  outputUnits += text.length;
                  yield text;
                }
                break;
              case 'thinking_delta':
                block.append('thinking', delta['thinking']?.toString() ?? '');
                announce(block);
                break;
              case 'signature_delta':
                block.append('signature', delta['signature']?.toString() ?? '');
                break;
              case 'citations_delta':
                final citation = delta['citation'];
                if (citation is Map) {
                  block.addCitation(Map<String, dynamic>.from(citation));
                  if ((block.type == 'text'
                          ? WebReplyCitation.fromProvider(citation, outputUnits)
                          : null)
                      case final bound?) {
                    citationObserver?.call(bound);
                  }
                  announce(block, legacy: false);
                }
                break;
              case 'input_json_delta':
                block.addPartialJson(delta['partial_json']?.toString() ?? '');
                break;
            }
            break;
          case 'content_block_stop':
            final block = blocks[index];
            if (block != null) {
              block.finish();
              announce(block);
            } else {
              onProgress?.call(snapshot());
            }
            break;
          case 'message_delta':
            final delta = event['delta'];
            if (delta is Map) {
              final reason = delta['stop_reason'];
              if (reason is String) stopReason = reason;
              if (wantsTitle &&
                  (stopReason == 'end_turn' || stopReason == 'max_tokens')) {
                final title = delta['title'];
                if (title is String) {
                  final normalized = title.trim().replaceAll(
                    RegExp(r'\s+'),
                    ' ',
                  );
                  if (normalized.isNotEmpty) suggestedTitle = normalized;
                }
              }
            }
            updateUsage(event['usage'], complete: stopReason != null);
            break;
          case 'message_stop':
            if (suggestedTitle case final title?
                when stopReason == 'end_turn' || stopReason == 'max_tokens') {
              titleObserver?.call(title);
            }
            onStop?.call(stopReason);
            if (stopReason == 'refusal') throw const DeepSeekFailure('本次请求未完成');
            if (stopReason == 'tool_use')
              throw const DeepSeekFailure('无法完成此次工具调用');
            onComplete?.call(snapshot());
            return;
        }
      }
      throw const DeepSeekFailure(
        '连接在回复完成前断开，请重试。',
        kind: ReplyFailureKind.connection,
      );
    } on TimeoutException {
      throw const DeepSeekFailure(
        '网络连接或响应超时，请重试。',
        kind: ReplyFailureKind.timeout,
      );
    } on http.ClientException {
      throw const DeepSeekFailure('网络连接已断开', kind: ReplyFailureKind.connection);
    } finally {
      if (attempted && !usage.measured)
        usageObserver?.call(DeepSeekUsage([usage]));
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

/// A lightweight notification that the latest reply's block structure,
/// reasoning, or sources changed. This is a live view of the request, not a
/// frozen timestamped event. Call [snapshot] at paint/checkpoint cadence only.
class DeepSeekBlockUpdate {
  const DeepSeekBlockUpdate._(this.blockType, this.toolName, this._snapshot);

  final String? blockType;
  final String? toolName;
  final List<Map<String, dynamic>> Function({bool includeText}) _snapshot;

  /// Set [includeText] to false if the visible reply already comes from the
  /// Stream<String>. All fields are included by default for durable history.
  List<Map<String, dynamic>> snapshot({bool includeText = true}) =>
      _snapshot(includeText: includeText);
}

class _StreamBlock {
  _StreamBlock(this._base);

  final Map<String, dynamic> _base;
  final Map<String, _FragmentBuffer> _fields = {};
  List<Object?>? _citations, _cachedCitations;
  StringBuffer? _partialJson;
  DeepSeekBlockUpdate? update;

  String? get type => _base['type']?.toString();
  String? get toolName => _base['name']?.toString();

  void append(String field, String fragment) => _fields
      .putIfAbsent(field, () => _FragmentBuffer(_base[field]?.toString() ?? ''))
      .add(fragment);

  void addCitation(Map<String, dynamic> citation) {
    (_citations ??= List<Object?>.of(
      _base['citations'] as List? ?? const [],
    )).add(citation);
    _cachedCitations = null;
  }

  void addPartialJson(String fragment) =>
      (_partialJson ??= StringBuffer()).write(fragment);

  void finish() {
    final partial = _partialJson;
    if (partial != null) {
      _partialJson = null;
      _base['input'] = jsonDecode(partial.toString());
    }
  }

  Map<String, dynamic> snapshot({required bool includeText}) {
    final view = Map<String, dynamic>.of(_base)..remove('_partial_json');
    for (final entry in _fields.entries) {
      if (!includeText && entry.key == 'text') continue;
      view[entry.key] = entry.value.read();
    }
    if (!includeText) view.remove('text');
    if (_citations case final citations?) {
      view['citations'] = _cachedCitations ??= List<Object?>.of(citations);
    }
    return view;
  }
}

class _FragmentBuffer {
  _FragmentBuffer(String initial)
    : _buffer = StringBuffer(initial),
      _cached = initial;

  final StringBuffer _buffer;
  String? _cached;
  void add(String fragment) {
    if (fragment.isEmpty) return;
    _buffer.write(fragment);
    _cached = null;
  }

  String read() => _cached ??= _buffer.toString();
}

class DeepSeekFailure implements Exception {
  const DeepSeekFailure(this.message, {this.statusCode, this.kind});
  final String message;
  final int? statusCode;
  final ReplyFailureKind? kind;
  @override
  String toString() => message;
}
