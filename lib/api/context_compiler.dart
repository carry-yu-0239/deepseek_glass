import 'dart:math' as math;

import '../models/chat_message.dart';
import '../models/context_manifest.dart';
import '../models/generation_settings.dart';
import 'request_history.dart';

enum ContextLimitReason { currentImage, mandatoryOverBudget }

class ContextLimit implements Exception {
  const ContextLimit(this.reason);
  final ContextLimitReason reason;
}

class CompiledContext {
  CompiledContext(Iterable<ChatMessage> history, this.manifest)
    : history = List.unmodifiable(history);
  final List<ChatMessage> history;
  final ContextManifest manifest;
}

/// Compiles already-authorized history. Authorization is a separate gate,
/// before this stage and again immediately before network dispatch.
class ContextCompiler {
  const ContextCompiler({
    this.contextWindow = 1000000,
    this.inputCap = 48000,
    this.outputReserve = 8192,
  });

  final int contextWindow, inputCap, outputReserve;
  static const _wireOverhead = 320;
  static const _recentTurns = 6;
  static const _recalledTurns = 8;

  static final _previousDocument = RegExp(
    r'(?:之前|先前|刚才|上(?:一|次)|先前)(?:.{0,16})(?:文档|pdf|文件|讲义)|'
    r'(?:文档|pdf|文件|讲义)(?:.{0,12})(?:原文|逐段|全文)|'
    r'\b(?:previous|earlier|last|above|uploaded)\s+(?:pdf|document|file)\b',
    caseSensitive: false,
  );
  static final _previousImage = RegExp(
    r'(?:之前|先前|刚才|上(?:一|次)|那张)(?:.{0,12})(?:图片|照片|图像|截图|图)|'
    r'\b(?:previous|earlier|last|above|uploaded)\s+(?:image|photo|screenshot)\b',
    caseSensitive: false,
  );

  CompiledContext compile(
    List<ChatMessage> history,
    GenerationSettings settings, {
    ChatMessage? prefix,
    Map<ContextPart, int> evidenceParts = const {},
  }) {
    if (history.isEmpty || !history.last.isUser) throw ArgumentError('缺少本轮提问');
    final question = history.last;
    if (settings.isPro && _has(question, 'image')) {
      throw const ContextLimit(ContextLimitReason.currentImage);
    }
    final limit = math
        .min(
          inputCap,
          contextWindow -
              (settings.maxTokens ?? outputReserve) -
              math.max(256, (inputCap * .12).ceil()),
        )
        .toInt();
    final systemCost = estimate(settings.system);
    final prefixCost = prefix == null
        ? 0
        : estimate(
            assistantParam(prefix, prefix: true, thinking: settings.thinking),
          );
    final questionCost = estimate(question.toApiJson());
    final attachmentCost = question.blocks
        .where((block) => const {'image', 'document'}.contains(block['type']))
        .fold(0, (int sum, block) => sum + estimate(block));
    final mandatory = _wireOverhead + systemCost + questionCost + prefixCost;
    if (mandatory > limit) {
      throw const ContextLimit(ContextLimitReason.mandatoryOverBudget);
    }

    final pairs = <({ChatMessage user, ChatMessage reply})>[];
    for (var i = 0; i + 1 < history.length - 1; i++) {
      final ask = history[i], reply = history[i + 1];
      if (!ask.isUser ||
          !ask.hasRequestInput ||
          reply.isUser ||
          reply.content.trim().isEmpty ||
          (reply.status != MessageStatus.completed && !reply.canContinue)) {
        continue;
      }
      pairs.add((user: ask, reply: reply));
      i++;
    }
    final query = question.content.toLowerCase();
    int? documentIndex, imageIndex;
    for (var i = pairs.length - 1; i >= 0; i--) {
      final old = pairs[i].user;
      final nameMatches = old.attachments.any(
        (name) => name.length >= 5 && query.contains(name.toLowerCase()),
      );
      if (documentIndex == null &&
          _has(old, 'document') &&
          (nameMatches || _previousDocument.hasMatch(query))) {
        documentIndex = i;
      }
      if (!settings.isPro &&
          imageIndex == null &&
          _has(old, 'image') &&
          (nameMatches || _previousImage.hasMatch(query))) {
        imageIndex = i;
      }
    }

    final compiled = <({ChatMessage user, ChatMessage reply, int cost})>[];
    var archivesOfImages = 0, archivesOfDocuments = 0;
    for (final (i, pair) in pairs.indexed) {
      final archived = _archive(
        pair.user,
        keepImages: i == imageIndex,
        keepDocuments: i == documentIndex,
      );
      archivesOfImages += archived.images;
      archivesOfDocuments += archived.documents;
      final cost =
          estimate(archived.message.toApiJson()) +
          estimate(assistantParam(pair.reply));
      compiled.add((user: archived.message, reply: pair.reply, cost: cost));
    }

    final selected = <int>{};
    var used = mandatory;
    bool include(int index) {
      if (selected.contains(index)) return true;
      final cost = compiled[index].cost;
      if (used + cost > limit) return false;
      used += cost;
      selected.add(index);
      return true;
    }

    for (final i in {
      if (documentIndex != null) documentIndex,
      if (imageIndex != null) imageIndex,
    }) {
      if (!include(i))
        throw const ContextLimit(ContextLimitReason.mandatoryOverBudget);
    }

    // Reserve some room for retrieval, then refill with nearby dialogue.
    // The wire stays chronological even though selection is not.
    final terms = _terms(question.content);
    final recentBase = math.max(0, compiled.length - _recentTurns);
    final recencyCeiling = terms.isEmpty || recentBase == 0
        ? limit
        : used + ((limit - used) * .72).floor();
    for (var i = compiled.length - 1; i >= recentBase; i--) {
      if (i == compiled.length - 1 ||
          used + compiled[i].cost <= recencyCeiling) {
        include(i);
      }
    }
    if (terms.isNotEmpty) {
      final older = <({int index, int score})>[];
      for (var i = 0; i < compiled.length - _recentTurns; i++) {
        final pair = compiled[i];
        final scores = _terms(
          '${pair.user.content}\n${pair.reply.content}',
        ).where(terms.contains).length;
        if (scores > 0) older.add((index: i, score: scores));
      }
      older.sort(
        (a, b) => a.score == b.score
            ? b.index.compareTo(a.index)
            : b.score.compareTo(a.score),
      );
      for (final item in older.take(_recalledTurns)) {
        include(item.index);
      }
    }

    for (var i = compiled.length - 1; i >= recentBase; i--) {
      include(i);
    }

    var unattributed = _wireOverhead + questionCost - attachmentCost;
    final shownEvidence = <ContextPart, int>{};
    for (final part in const [
      ContextPart.project,
      ContextPart.transcript,
      ContextPart.classroomFiles,
      ContextPart.quote,
    ]) {
      final cost = (evidenceParts[part] ?? 0).clamp(0, unattributed);
      if (cost > 0) shownEvidence[part] = cost;
      unattributed -= cost;
    }
    return CompiledContext(
      [
        for (final i in selected.toList()..sort()) ...[
          compiled[i].user,
          compiled[i].reply,
        ],
        question,
      ],
      ContextManifest(
        inputLimit: limit,
        estimatedInput: used,
        mandatoryInput: mandatory,
        historyOmitted: compiled.length - selected.length,
        imagesArchived: archivesOfImages,
        documentsArchived: archivesOfDocuments,
        parts: Map.unmodifiable({
          if (used > mandatory) ContextPart.history: used - mandatory,
          ...shownEvidence,
          if (attachmentCost > 0) ContextPart.attachments: attachmentCost,
          ContextPart.system: systemCost,
          ContextPart.turn: unattributed,
          if (prefixCost > 0) ContextPart.continuation: prefixCost,
        }),
      ),
    );
  }

  static bool _has(ChatMessage message, String kind) =>
      message.blocks.any((block) => block['type'] == kind);

  static ({ChatMessage message, int images, int documents}) _archive(
    ChatMessage message, {
    required bool keepImages,
    required bool keepDocuments,
  }) {
    var images = 0, documents = 0;
    final blocks = <Map<String, dynamic>>[];
    for (final block in message.blocks) {
      if (block['type'] == 'image' && !keepImages) {
        images++;
      } else if (block['type'] == 'document' && !keepDocuments) {
        documents++;
      } else {
        blocks.add(block);
      }
    }
    if (images + documents == 0)
      return (message: message, images: 0, documents: 0);
    if (!blocks.any((block) => block['type'] == 'text') &&
        message.content.isNotEmpty) {
      blocks.add({'type': 'text', 'text': message.content});
    }
    blocks.add({
      'type': 'text',
      'text': [
        if (images > 0) '历史图片 $images 张，本轮未发送原图。',
        if (documents > 0) '历史文档 $documents 份，本轮未发送原件。',
      ].join(' '),
    });
    final copy = ChatMessage.fromJson({
      ...message.toJson(includeVersions: false),
      'blocks': blocks,
    });
    return (message: copy, images: images, documents: documents);
  }

  // Estimate by script and structure rather than one character-to-token ratio.
  // Opaque provider files reserve a conservative slot; server usage may differ.
  static int estimate(Object? object) {
    if (object is String) {
      var asciiWord = 0, weight = 0;
      for (final cp in object.runes) {
        if (cp >= 48 && cp <= 57 ||
            cp >= 65 && cp <= 90 ||
            cp >= 97 && cp <= 122) {
          asciiWord++;
        } else if (cp > 127) {
          weight += 2;
        } else if (cp != 32) {
          weight++;
        }
      }
      return (asciiWord + 2) ~/ 3 + weight + 2;
    }
    if (object is Map) {
      final reserve = switch (object['type']) {
        'image' => 2048,
        'document' => 8192,
        _ => 0,
      };
      return reserve +
          4 +
          object.entries.fold<int>(
            0,
            (n, item) => n + estimate(item.key) + estimate(item.value) + 2,
          );
    }
    if (object is Iterable)
      return 2 + object.fold<int>(0, (n, item) => n + estimate(item) + 1);
    return 2;
  }

  static final _words = RegExp(r'[a-z0-9_]{3,}|[\u3400-\u9fff]+');

  static Set<String> _terms(String text) {
    final bounded = text.length > 3600 ? text.substring(0, 3600) : text;
    final words = <String>{};
    for (final match in _words.allMatches(bounded.toLowerCase())) {
      final term = match.group(0)!;
      if (term.codeUnitAt(0) >= 0x3400 && term.length > 1) {
        for (var i = 0; i + 1 < term.length && words.length < 256; i++) {
          words.add(term.substring(i, i + 2));
        }
      } else {
        words.add(term);
      }
      if (words.length >= 256) break;
    }
    return words;
  }
}
